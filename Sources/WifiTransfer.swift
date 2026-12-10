import Network
import SwiftUI

// Wi-Fi transfer: while this screen is open, Vela runs a tiny web server on the phone. Open the
// address it shows in a browser on a computer on the same Wi-Fi and drop songs in (or download
// them back). A random code in the address keeps other people on the network out.

final class TransferServer: ObservableObject {
    struct Received: Identifiable {
        let id = UUID()
        let name: String
        let size: Int64
    }

    @Published private(set) var address: String?
    @Published private(set) var status = "Starting\u{2026}"
    @Published private(set) var received: [Received] = []
    /// The upload in progress: file name and 0–1.
    @Published private(set) var uploading: (name: String, progress: Double)?

    let token: String
    fileprivate let library: MusicLibrary
    private var listener: NWListener?
    private var port: UInt16 = 8080
    fileprivate let queue = DispatchQueue(label: "vela.transfer")
    /// Open connections, kept alive until they finish (touched only on `queue`).
    fileprivate var connections: [ObjectIdentifier: TransferConnection] = [:]
    private var refreshWork: DispatchWorkItem?

    init(library: MusicLibrary) {
        self.library = library
        let letters = Array("abcdefghjkmnpqrstuvwxyz23456789")
        token = String((0..<5).map { _ in letters.randomElement()! })
    }

    func start() {
        guard listener == nil else { return }
        open(port: 8080)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        queue.async { [weak self] in
            self?.connections.values.forEach { $0.close() }
            self?.connections.removeAll()
        }
        address = nil
        status = "Stopped"
    }

    private func open(port: UInt16) {
        self.port = port
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            guard let endpointPort = NWEndpoint.Port(rawValue: port) else { return }
            let listener = try NWListener(using: parameters, on: endpointPort)
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.stateUpdateHandler = { [weak self] state in
                DispatchQueue.main.async { self?.update(state) }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            status = "Couldn't start: \(error.localizedDescription)"
            Diagnostics.log("Wi-Fi transfer couldn't start: \(error.localizedDescription)", area: "Transfer")
        }
    }

    private func update(_ state: NWListener.State) {
        switch state {
        case .ready:
            if let ip = Self.wifiAddress() {
                address = "http://\(ip):\(port)/\(token)"
                status = "Ready"
            } else {
                address = nil
                status = "Connect the phone to Wi-Fi to use this."
            }
        case .failed(let error):
            listener?.cancel()
            listener = nil
            // Port taken (by an earlier copy, say): try the next one.
            if port < 8090 {
                open(port: port + 1)
            } else {
                status = "Couldn't start: \(error.localizedDescription)"
            }
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        let handler = TransferConnection(connection: connection, server: self)
        connections[ObjectIdentifier(handler)] = handler
        handler.start()
    }

    fileprivate func finished(_ handler: TransferConnection) {
        connections[ObjectIdentifier(handler)] = nil
    }

    fileprivate func progress(name: String, fraction: Double?) {
        DispatchQueue.main.async {
            self.uploading = fraction.map { (name, $0) }
        }
    }

    fileprivate func didReceive(name: String, size: Int64) {
        DispatchQueue.main.async {
            self.uploading = nil
            self.received.insert(Received(name: name, size: size), at: 0)
            // One library scan after a batch of uploads, not one per file.
            self.refreshWork?.cancel()
            let work = DispatchWorkItem { [library = self.library] in Task { await library.refresh() } }
            self.refreshWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
        }
    }

    /// The phone's address on Wi-Fi (IPv4 on en0).
    static func wifiAddress() -> String? {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return nil }
        defer { freeifaddrs(pointer) }
        var result: String?
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = entry.pointee
            guard let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: interface.ifa_name)
            guard name == "en0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                result = String(cString: host)
            }
        }
        return result
    }

    /// Only songs Vela can play are accepted.
    fileprivate static func accepts(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return MusicLibrary.audioExtensions.contains(ext)
    }
}

/// One browser request: the page, the song list, a download, or an upload.
fileprivate final class TransferConnection {
    private let connection: NWConnection
    private weak var server: TransferServer?
    private var buffer = Data()
    private var closed = false

    // Upload state.
    private var uploadHandle: FileHandle?
    private var uploadTemp: URL?
    private var uploadName = ""
    private var expected: Int64 = 0
    private var receivedBytes: Int64 = 0
    private var lastReport = Date.distantPast

    init(connection: NWConnection, server: TransferServer) {
        self.connection = connection
        self.server = server
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.cleanUp()
            default: break
            }
        }
        connection.start(queue: server?.queue ?? .global())
        readHeader()
    }

    func close() {
        connection.cancel()
    }

    private func cleanUp() {
        guard !closed else { return }
        closed = true
        try? uploadHandle?.close()
        if let uploadTemp { try? FileManager.default.removeItem(at: uploadTemp) }
        if uploadHandle != nil { server?.progress(name: uploadName, fraction: nil) }
        uploadHandle = nil
        server?.finished(self)
    }

    // MARK: Reading

    private func readHeader() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data { self.buffer.append(data) }
            if let end = self.buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: self.buffer[..<end.lowerBound], as: UTF8.self)
                let rest = self.buffer[end.upperBound...]
                self.buffer = Data()
                self.handle(head: head, body: Data(rest))
            } else if done || error != nil || self.buffer.count > 64 * 1024 {
                self.close()
            } else {
                self.readHeader()
            }
        }
    }

    private func handle(head: String, body: Data) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2, let server else { return close() }
        let method = String(parts[0])
        let target = String(parts[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let components = URLComponents(string: target)
        let path = components?.path ?? target
        let query = Dictionary((components?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        let pieces = path.split(separator: "/").map(String.init)

        guard pieces.first == server.token else {
            return respond(403, type: "text/html; charset=utf-8",
                           body: Data("<h2 style='font-family:sans-serif'>Open the exact address shown in Vela (Listen \u{203A} + \u{203A} Wi-Fi Transfer).</h2>".utf8))
        }
        let action = pieces.count > 1 ? pieces[1] : ""

        switch (method, action) {
        case ("GET", ""):
            if !path.hasSuffix("/") {
                return respond(301, type: "text/plain", body: Data(), extra: ["Location": "/\(server.token)/"])
            }
            respond(200, type: "text/html; charset=utf-8", body: Data(TransferPage.html.utf8))
        case ("GET", "files"):
            respond(200, type: "application/json", body: listJSON(server.library))
        case ("GET", "download"):
            download(query["path"] ?? "", library: server.library)
        case ("PUT", "upload"), ("POST", "upload"):
            let name = Self.cleanName(query["name"] ?? "")
            guard !name.isEmpty, TransferServer.accepts(name) else {
                return respond(415, type: "application/json", body: Data("{\"error\":\"Only audio files can be added.\"}".utf8))
            }
            guard let length = Int64(headers["content-length"] ?? ""), length > 0 else {
                return respond(411, type: "application/json", body: Data("{\"error\":\"Missing length.\"}".utf8))
            }
            beginUpload(name: name, length: length, first: body)
        default:
            respond(404, type: "text/plain", body: Data("Not found".utf8))
        }
    }

    // MARK: Uploads

    private func beginUpload(name: String, length: Int64, first: Data) {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: temp.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: temp) else {
            return respond(500, type: "application/json", body: Data("{\"error\":\"Couldn't save.\"}".utf8))
        }
        uploadHandle = handle
        uploadTemp = temp
        uploadName = name
        expected = length
        receivedBytes = 0
        write(first)
    }

    private func write(_ data: Data) {
        guard let handle = uploadHandle else { return }
        if !data.isEmpty {
            handle.write(data)
            receivedBytes += Int64(data.count)
        }
        if Date().timeIntervalSince(lastReport) > 0.2 {
            lastReport = Date()
            server?.progress(name: uploadName, fraction: Double(receivedBytes) / Double(max(1, expected)))
        }
        if receivedBytes >= expected {
            finishUpload()
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.write(data) }
            else if done || error != nil { self.close() }
            else { self.write(Data()) }
        }
    }

    private func finishUpload() {
        try? uploadHandle?.close()
        uploadHandle = nil
        guard let temp = uploadTemp, let server else { return close() }
        uploadTemp = nil
        let destination = Self.uniqueURL(in: server.library.musicFolder, name: uploadName)
        do {
            try FileManager.default.moveItem(at: temp, to: destination)
            server.didReceive(name: destination.lastPathComponent, size: receivedBytes)
            respond(200, type: "application/json", body: Data("{\"ok\":true}".utf8))
        } catch {
            try? FileManager.default.removeItem(at: temp)
            server.progress(name: uploadName, fraction: nil)
            Diagnostics.log("Wi-Fi transfer couldn't save \(uploadName): \(error.localizedDescription)", area: "Transfer")
            respond(500, type: "application/json", body: Data("{\"error\":\"Couldn't save.\"}".utf8))
        }
    }

    // MARK: Song list and downloads

    private func listJSON(_ library: MusicLibrary) -> Data {
        // Read on the main thread's copy, which is only ever replaced (not mutated in place).
        let tracks = DispatchQueue.main.sync { library.tracks.filter { !$0.isStream } }
        let items: [[String: Any]] = tracks
            .sorted { ($0.artist.lowercased(), $0.title.lowercased()) < ($1.artist.lowercased(), $1.title.lowercased()) }
            .map { ["title": $0.title, "artist": $0.artist, "album": $0.album, "path": $0.fileName] }
        return (try? JSONSerialization.data(withJSONObject: items)) ?? Data("[]".utf8)
    }

    private func download(_ relative: String, library: MusicLibrary) {
        let base = library.documents.standardizedFileURL
        let url = base.appendingPathComponent(relative).standardizedFileURL
        // Never anything outside Vela's own folder.
        guard url.path.hasPrefix(base.path + "/"), !relative.contains(".."),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return respond(404, type: "text/plain", body: Data("Not found".utf8))
        }
        let filename = url.lastPathComponent.replacingOccurrences(of: "\"", with: "")
        let encoded = filename.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "song"
        respond(200, type: "application/octet-stream", body: data,
                extra: ["Content-Disposition": "attachment; filename*=UTF-8''\(encoded)"])
    }

    // MARK: Responses

    private func respond(_ code: Int, type: String, body: Data, extra: [String: String] = [:]) {
        let reason: String
        switch code {
        case 200: reason = "OK"
        case 301: reason = "Moved Permanently"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 411: reason = "Length Required"
        case 415: reason = "Unsupported Media Type"
        default: reason = "Error"
        }
        var head = "HTTP/1.1 \(code) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n"
        for (key, value) in extra { head += "\(key): \(value)\r\n" }
        head += "\r\n"
        var packet = Data(head.utf8)
        packet.append(body)
        connection.send(content: packet, completion: .contentProcessed { [weak self] _ in self?.close() })
    }

    private static func cleanName(_ raw: String) -> String {
        let last = (raw as NSString).lastPathComponent
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        return last.components(separatedBy: bad).joined().trimmingCharacters(in: .whitespaces)
    }

    private static func uniqueURL(in folder: URL, name: String) -> URL {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var url = folder.appendingPathComponent(name)
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(stem) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
            n += 1
        }
        return url
    }
}

// MARK: - The page the computer sees

private enum TransferPage {
    static let html = """
    <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>Vela \u{00B7} Wi-Fi Transfer</title>
    <style>
    body{margin:0;font-family:-apple-system,Segoe UI,Roboto,sans-serif;background:#0d0b16;color:#eee}
    main{max-width:760px;margin:0 auto;padding:32px 20px}
    h1{font-size:34px;margin:0 0 4px}p{color:#aaa}
    #drop{margin:24px 0;border:2px dashed #7d6cf0;border-radius:20px;padding:48px 20px;text-align:center;cursor:pointer;transition:.2s;background:#17132a}
    #drop.over{background:#2a2350;border-color:#b3a8ff}
    #drop b{font-size:20px}
    .row{display:flex;gap:12px;align-items:center;padding:8px 0;border-bottom:1px solid #222}
    .row span{flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
    .bar{height:6px;background:#2a2350;border-radius:3px;flex:0 0 160px;overflow:hidden}
    .bar i{display:block;height:100%;width:0;background:#9d8cff}
    a{color:#b3a8ff;text-decoration:none}
    input[type=search]{width:100%;padding:10px 12px;border-radius:10px;border:1px solid #333;background:#17132a;color:#eee;font-size:15px;margin:8px 0}
    small{color:#777}
    </style></head><body><main>
    <h1>Vela</h1><p>Drop songs here and they go straight into Listen. Keep Vela open on your phone while this runs.</p>
    <div id="drop"><b>Drop songs here</b><br><small>or click to choose (mp3, m4a, aac, wav, aiff, flac, alac)</small>
    <input id="pick" type="file" multiple accept="audio/*,.flac,.alac,.m4b" style="display:none"></div>
    <div id="queue"></div>
    <h2>On your phone</h2><input id="filter" type="search" placeholder="Filter songs"><div id="list"><small>Loading\u{2026}</small></div>
    </main><script>
    const base = location.pathname.replace(/\\/$/, '');
    const drop = document.getElementById('drop'), pick = document.getElementById('pick'), queue = document.getElementById('queue');
    let songs = [];
    drop.onclick = () => pick.click();
    pick.onchange = () => send([...pick.files]);
    ['dragenter','dragover'].forEach(e => drop.addEventListener(e, ev => { ev.preventDefault(); drop.classList.add('over'); }));
    ['dragleave','drop'].forEach(e => drop.addEventListener(e, ev => { ev.preventDefault(); drop.classList.remove('over'); }));
    drop.addEventListener('drop', ev => send([...ev.dataTransfer.files]));
    async function send(files) {
      for (const f of files) {
        const row = document.createElement('div'); row.className = 'row';
        row.innerHTML = '<span></span><div class="bar"><i></i></div><small>waiting</small>';
        row.querySelector('span').textContent = f.name; queue.prepend(row);
        await new Promise(done => {
          const x = new XMLHttpRequest();
          x.open('PUT', base + '/upload?name=' + encodeURIComponent(f.name));
          x.upload.onprogress = e => { if (e.lengthComputable) row.querySelector('i').style.width = (100 * e.loaded / e.total) + '%'; row.querySelector('small').textContent = 'sending'; };
          x.onload = () => { let ok = x.status == 200; let msg = 'added'; try { msg = ok ? 'added' : JSON.parse(x.responseText).error } catch(e) { msg = 'failed' }
            row.querySelector('small').textContent = msg; if (ok) row.querySelector('i').style.width = '100%'; done(); };
          x.onerror = () => { row.querySelector('small').textContent = 'failed (is Vela still open?)'; done(); };
          x.send(f);
        });
      }
      setTimeout(load, 2000);
    }
    async function load() {
      try { songs = await (await fetch(base + '/files')).json(); } catch(e) { songs = []; }
      render();
    }
    function render() {
      const q = document.getElementById('filter').value.toLowerCase();
      const list = document.getElementById('list'); list.innerHTML = '';
      const shown = songs.filter(s => (s.title + ' ' + s.artist + ' ' + s.album).toLowerCase().includes(q));
      if (!shown.length) { list.innerHTML = '<small>No songs</small>'; return; }
      for (const s of shown.slice(0, 500)) {
        const row = document.createElement('div'); row.className = 'row';
        const span = document.createElement('span'); span.textContent = s.title + ' \u{2014} ' + s.artist;
        const a = document.createElement('a'); a.textContent = 'Download'; a.href = base + '/download?path=' + encodeURIComponent(s.path);
        row.append(span, a); list.append(row);
      }
    }
    document.getElementById('filter').oninput = render;
    load();
    </script></body></html>
    """
}

// MARK: - Screen

struct WifiTransferView: View {
    @EnvironmentObject private var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    @StateObject private var holder = ServerHolder()
    /// False when pushed inside another navigation stack (Settings), so there's one title bar.
    var inSheet = true

    /// Made once the library is available from the environment.
    final class ServerHolder: ObservableObject {
        @Published var server: TransferServer?
    }

    var body: some View {
        Group {
            if inSheet {
                NavigationStack {
                    content
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                        }
                }
            } else {
                content
            }
        }
        .tint(.listenAccent)
        .onAppear {
            if holder.server == nil { holder.server = TransferServer(library: library) }
            holder.server?.start()
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            holder.server?.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}

extension WifiTransferView {
    fileprivate var content: some View {
        Group {
            if let server = holder.server {
                TransferStatusView(server: server)
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Wi-Fi Transfer")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct TransferStatusView: View {
    @ObservedObject var server: TransferServer
    @State private var copied = false

    var body: some View {
        List {
            Section {
                VStack(spacing: 14) {
                    Image(systemName: "wifi")
                        .font(.system(size: 44, weight: .semibold))
                        .foregroundStyle(Color.listenAccent)
                    if let address = server.address {
                        Text("On a computer on the same Wi-Fi, open:")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text(address)
                            .font(.title3.monospaced().weight(.semibold))
                            .multilineTextAlignment(.center)
                            .textSelection(.enabled)
                        Button {
                            UIPasteboard.general.string = address
                            Haptics.tap()
                            copied = true
                        } label: {
                            Label(copied ? "Copied" : "Copy Address", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Text(server.status)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            } footer: {
                Text("Drop songs onto the page and they go straight into Listen; you can also download songs back to the computer. Keep this screen open while you transfer (the phone stays awake). The code at the end of the address changes each time, so only someone who can see this screen can connect.")
            }

            if let uploading = server.uploading {
                Section("Receiving") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(uploading.name).lineLimit(1)
                        ProgressView(value: uploading.progress)
                    }
                }
            }

            if !server.received.isEmpty {
                Section("Added (\(server.received.count))") {
                    ForEach(server.received) { item in
                        HStack {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            Text(item.name).lineLimit(1)
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}
