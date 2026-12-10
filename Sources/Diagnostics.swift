import Darwin
import SwiftUI
import WebKit

/// A short log of things that went wrong (kept on the phone, newest first) for the Diagnostics page.
enum Diagnostics {
    struct Entry: Codable, Identifiable {
        let id: UUID
        let date: Date
        let area: String
        let message: String
    }

    private static let queue = DispatchQueue(label: "vela.diagnostics", qos: .utility)
    private static var cache: [Entry]?
    private static let limit = 100

    private static let file: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vela", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("diagnostics.json")
    }()

    static func log(_ message: String, area: String) {
        let entry = Entry(id: UUID(), date: Date(), area: area, message: message)
        queue.async {
            var list = loaded()
            // The same problem over and over just bumps the newest copy.
            if let first = list.first, first.message == message, entry.date.timeIntervalSince(first.date) < 60 { return }
            list.insert(entry, at: 0)
            if list.count > limit { list.removeLast(list.count - limit) }
            cache = list
            if let data = try? JSONEncoder().encode(list) { try? data.write(to: file, options: .atomic) }
        }
    }

    static func entries() -> [Entry] {
        queue.sync { loaded() }
    }

    static func clear() {
        queue.async {
            cache = []
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func loaded() -> [Entry] {
        if let cache { return cache }
        let list = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        cache = list
        return list
    }
}

// MARK: - Crashes

/// Notices crashes and unexpected closes, and puts them in the Diagnostics log on the next launch.
///
/// A crash writes a short note (what went wrong and where) to a file as Vela goes down; a close
/// while Vela was on screen with no note (frozen and killed, or out of memory) is spotted from a
/// "running" flag that is only cleared when Vela leaves the screen normally.
enum CrashLog {
    private static let runningKey = "crashLogRunning"
    private static var fd: Int32 = -1

    private static let file: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vela", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("crash.txt")
    }()

    /// Call once at launch.
    static func start() {
        reportLastRun()
        // Opened now, because a crashing app can't safely open files.
        fd = open(file.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        NSSetUncaughtExceptionHandler { exception in
            CrashLog.write("Crash: \(exception.name.rawValue): \(exception.reason ?? "")\n"
                           + exception.callStackSymbols.prefix(14).joined(separator: "\n"))
        }
        for sig in [SIGABRT, SIGILL, SIGSEGV, SIGBUS, SIGTRAP, SIGFPE] {
            signal(sig) { number in
                CrashLog.write("Crash: \(CrashLog.signalName(number))\n"
                               + Thread.callStackSymbols.prefix(14).joined(separator: "\n"))
                signal(number, SIG_DFL)
                raise(number)
            }
        }
        setRunning(true)
    }

    /// On screen (true) or left the screen normally (false).
    static func setRunning(_ running: Bool) {
        UserDefaults.standard.set(running ? version : nil, forKey: runningKey)
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    private static func write(_ text: String) {
        guard fd >= 0 else { return }
        let line = "v\(version)\n\(text)\n"
        _ = line.withCString { Darwin.write(fd, $0, strlen($0)) }
    }

    fileprivate static func signalName(_ number: Int32) -> String {
        switch number {
        case SIGABRT: return "abort (SIGABRT)"
        case SIGILL: return "illegal instruction (SIGILL), often a Swift error such as an index out of range"
        case SIGSEGV: return "bad memory access (SIGSEGV)"
        case SIGBUS: return "bad memory access (SIGBUS)"
        case SIGTRAP: return "Swift runtime error (SIGTRAP), e.g. unwrapping nil or an index out of range"
        case SIGFPE: return "arithmetic error (SIGFPE)"
        default: return "signal \(number)"
        }
    }

    private static func reportLastRun() {
        let fm = FileManager.default
        if let text = try? String(contentsOf: file, encoding: .utf8),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Diagnostics.log(String(text.prefix(4000)).trimmingCharacters(in: .whitespacesAndNewlines), area: "Crash")
            try? fm.removeItem(at: file)
        } else if let lastVersion = UserDefaults.standard.string(forKey: runningKey) {
            Diagnostics.log("Vela closed unexpectedly while on screen (v\(lastVersion)). It may have frozen, or iOS closed it for using too much memory.", area: "Crash")
        }
    }

    /// Everything useful for a bug report, ready to paste into a message.
    static func report(library: MusicLibrary, history: ListeningHistory) -> String {
        let device = UIDevice.current
        var machine = utsname()
        uname(&machine)
        let model = withUnsafeBytes(of: &machine.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        let free = (try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? 0
        let defaults = UserDefaults.standard
        var lines = [
            "Vela \(version)",
            "\(device.systemName) \(device.systemVersion) on \(model)",
            "Free space: \(StorageUsage.text(free))",
            "Low Power: \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off"), battery \(device.batteryLevel < 0 ? "?" : "\(Int(device.batteryLevel * 100))%")",
            "Songs: \(library.tracks.count), playlists: \(library.playlists.count), plays: \(history.events.count)",
            "Speed \(defaults.object(forKey: "playbackSpeed") as? Double ?? 1), reverb \(defaults.double(forKey: "playbackReverb")), bass \(defaults.integer(forKey: "bassBoost")), crossfade \(defaults.integer(forKey: "crossfadeSeconds"))s",
            "",
            "Recent problems (newest first):",
        ]
        let entries = Diagnostics.entries()
        if entries.isEmpty { lines.append("none") }
        for entry in entries.prefix(40) {
            lines.append("[\(entry.date.formatted(date: .numeric, time: .standard))] \(entry.area): \(entry.message)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Disk space used by a folder.
enum StorageUsage {
    static func size(of url: URL, excluding excluded: [URL] = []) -> Int64 {
        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey]), values.isDirectory == false {
            return Int64(values.totalFileAllocatedSize ?? 0)
        }
        let skip = Set(excluded.map { $0.resolvingSymlinksInPath().path })
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isDirectoryKey]) else { return 0 }
        var total: Int64 = 0
        while let item = enumerator.nextObject() as? URL {
            if skip.contains(item.resolvingSymlinksInPath().path) {
                enumerator.skipDescendants()
                continue
            }
            let values = try? item.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isDirectoryKey])
            if values?.isDirectory == true { continue }
            total += Int64(values?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    static func text(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Settings › Diagnostics: online services, storage with clean-up buttons, song analysis and recent problems.
struct DiagnosticsView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory

    private struct Service: Identifiable {
        let id: String
        let url: String
        let purpose: String
    }

    private enum CheckState: Equatable {
        case checking
        case ok(milliseconds: Int)
        case failed(String)
    }

    private static let services = [
        Service(id: "YouTube", url: "https://www.youtube.com/", purpose: "Watch, and songs streamed from YouTube"),
        Service(id: "LRCLIB", url: "https://lrclib.net/api/search?q=hello", purpose: "Synced lyrics"),
        Service(id: "iTunes Search", url: "https://itunes.apple.com/search?term=hello&media=music&limit=1", purpose: "Song details and cover art"),
        Service(id: "SponsorBlock", url: "https://sponsor.ajay.app/api/skipSegments?videoID=dQw4w9WgXcQ", purpose: "Skipping sponsor segments"),
    ]

    private struct Storage {
        var music: Int64 = 0
        var artwork: Int64 = 0
        var lyrics: Int64 = 0
        var streams: Int64 = 0
        var web: Int64 = 0
        var backups: Int64 = 0
        var data: Int64 = 0
    }

    @State private var checks: [String: CheckState] = [:]
    @State private var storage: Storage?
    @State private var problems: [Diagnostics.Entry] = []
    @State private var confirm: Confirm?
    @State private var note: String?
    @State private var reportCopied = false

    private enum Confirm: String, Identifiable {
        case lyrics, streams, web, backups
        var id: String { rawValue }
    }

    var body: some View {
        Form {
            servicesSection
            storageSection
            analysisSection
            widgetSection
            problemsSection
            aboutSection
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            problems = Diagnostics.entries()
            await measureStorage()
            await runChecks()
        }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            titleVisibility: .visible, presenting: confirm) { kind in
            Button("Clear", role: .destructive) { Task { await clear(kind) } }
        } message: { kind in
            Text(confirmMessage(kind))
        }
    }

    // MARK: Services

    private var servicesSection: some View {
        Section {
            ForEach(Self.services) { service in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(service.id)
                        Text(service.purpose).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    switch checks[service.id] {
                    case .checking?, nil:
                        ProgressView()
                    case .ok(let ms)?:
                        Label("\(ms) ms", systemImage: "checkmark.circle.fill")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.green)
                    case .failed(let reason)?:
                        Label(reason, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                    }
                }
            }
            Button("Check Again") { Task { await runChecks() } }
        } header: {
            Text("Online services")
        } footer: {
            Text("Whether Vela can reach the services it uses, and how quickly they answer.")
        }
    }

    private func runChecks() async {
        for service in Self.services { checks[service.id] = .checking }
        await withTaskGroup(of: (String, CheckState).self) { group in
            for service in Self.services {
                group.addTask { (service.id, await Self.check(service.url)) }
            }
            for await (id, state) in group { checks[id] = state }
        }
    }

    private static func check(_ address: String) async -> CheckState {
        guard let url = URL(string: address) else { return .failed("Bad address") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("Vela music player (personal use)", forHTTPHeaderField: "User-Agent")
        let started = Date()
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            // 404 is a normal answer for some of these checks (e.g. no segments for that video).
            guard code > 0, code < 500, code != 429 else {
                return .failed(code == 429 ? "Too many requests" : "Error \(code)")
            }
            return .ok(milliseconds: Int(Date().timeIntervalSince(started) * 1000))
        } catch let error as URLError where error.code == .notConnectedToInternet {
            return .failed("Offline")
        } catch let error as URLError where error.code == .timedOut {
            return .failed("No answer")
        } catch {
            return .failed("Unreachable")
        }
    }

    // MARK: Storage

    private var storageSection: some View {
        Section {
            if let storage {
                storageRow("Your music files", storage.music)
                storageRow("Cover art", storage.artwork) {
                    Button("Remove Unused") {
                        let freed = library.removeUnusedArtwork()
                        note = freed > 0 ? "Freed \(StorageUsage.text(freed)) of unused cover art." : "No unused cover art."
                        Task { await measureStorage() }
                    }
                }
                storageRow("Lyrics", storage.lyrics) { Button("Clear") { confirm = .lyrics } }
                storageRow("Streamed songs cache", storage.streams) { Button("Clear") { confirm = .streams } }
                storageRow("Watch website cache", storage.web) { Button("Clear") { confirm = .web } }
                storageRow("Backups", storage.backups) {
                    if storage.backups > 0 { Button("Delete") { confirm = .backups } }
                }
                storageRow("Library and history", storage.data)
                LabeledContent("Total") {
                    Text(StorageUsage.text(storage.music + storage.artwork + storage.lyrics + storage.streams
                                           + storage.web + storage.backups + storage.data))
                        .fontWeight(.semibold)
                }
            } else {
                HStack { Text("Measuring…"); Spacer(); ProgressView() }
            }
            NavigationLink("Full Storage Breakdown") { StorageView() }
        } header: {
            Text("Storage")
        } footer: {
            Text((note.map { $0 + " " } ?? "")
                 + "Clearing caches never touches your songs, playlists or likes; lyrics and streamed songs are fetched again when needed.")
        }
    }

    private func storageRow(_ title: String, _ bytes: Int64) -> some View {
        storageRow(title, bytes) { EmptyView() }
    }

    private func storageRow<Action: View>(_ title: String, _ bytes: Int64, @ViewBuilder action: () -> Action) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(StorageUsage.text(bytes)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            action()
                .buttonStyle(.borderless)
                .font(.subheadline)
        }
    }

    private func measureStorage() async {
        let documents = library.documents
        let artwork = library.artworkFolder
        let fm = FileManager.default
        let libraryDir = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Vela", isDirectory: true)
        let backups = BackupManager.folder
        storage = await Task.detached(priority: .utility) {
            var s = Storage()
            s.music = StorageUsage.size(of: documents, excluding: [backups])
            s.artwork = StorageUsage.size(of: artwork)
            s.lyrics = StorageUsage.size(of: LyricsService.folder)
            s.streams = StorageUsage.size(of: StreamCache.folder)
            s.web = StorageUsage.size(of: caches, excluding: [StreamCache.folder])
                + StorageUsage.size(of: libraryDir.appendingPathComponent("WebKit", isDirectory: true))
            s.backups = StorageUsage.size(of: backups)
            s.data = StorageUsage.size(of: support, excluding: [artwork, LyricsService.folder])
            return s
        }.value
    }

    private var confirmTitle: String {
        switch confirm {
        case .lyrics?: return "Clear saved lyrics?"
        case .streams?: return "Clear the streamed songs cache?"
        case .web?: return "Clear Watch's website cache?"
        case .backups?: return "Delete all backups?"
        case nil: return ""
        }
    }

    private func confirmMessage(_ kind: Confirm) -> String {
        switch kind {
        case .lyrics: return "Lyrics are downloaded again the next time you open them."
        case .streams: return "Songs streamed from YouTube are fetched again the next time they play."
        case .web: return "Cached pages and pictures are removed. You stay signed in to YouTube."
        case .backups: return "Removes the backup files in Files › On My iPhone › Vela › Backups. Copies you saved elsewhere aren't touched."
        }
    }

    private func clear(_ kind: Confirm) async {
        let fm = FileManager.default
        switch kind {
        case .lyrics:
            for file in (try? fm.contentsOfDirectory(at: LyricsService.folder, includingPropertiesForKeys: nil)) ?? [] {
                try? fm.removeItem(at: file)
            }
        case .streams:
            StreamCache.clear()
        case .web:
            let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache]
            await WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast)
        case .backups:
            for file in (try? fm.contentsOfDirectory(at: BackupManager.folder, includingPropertiesForKeys: nil)) ?? [] {
                try? fm.removeItem(at: file)
            }
        }
        note = nil
        await measureStorage()
    }

    // MARK: Analysis

    private var analysisSection: some View {
        let analysed = library.tracks.filter { $0.analysis != nil }.count
        let failed = library.tracks.filter { $0.analysisFailed == true }
        let waiting = library.tracks.count - analysed - failed.count
        return Section {
            LabeledContent("Analysed", value: "\(analysed) of \(library.tracks.count)")
            if waiting > 0 { LabeledContent("Waiting", value: "\(waiting)") }
            if !failed.isEmpty {
                LabeledContent("Couldn't analyse", value: "\(failed.count)")
                Button("Try Those Again") { library.reanalyse(failed.map(\.id)) }
            }
        } header: {
            Text("Tempo and key")
        } footer: {
            Text("Streamed songs are analysed once they've played (and are cached). Songs Vela can't read are skipped.")
        }
    }

    // MARK: Widget

    private var widgetSection: some View {
        let container = WidgetShared.container
        let state = WidgetShared.read()
        let seen = WidgetShared.widgetLastSeen
        return Section {
            LabeledContent("Shared folder", value: container == nil ? "Not available" : "OK")
            LabeledContent("Group in use", value: WidgetShared.groupID)
            LabeledContent("From SideStore", value: WidgetShared.infoPlistGroups.joined(separator: ", ").nonEmptyOr("none"))
            LabeledContent("From profile", value: WidgetShared.profileGroups.joined(separator: ", ").nonEmptyOr("none"))
            LabeledContent("Last shared", value: state.map { $0.updated.formatted(date: .omitted, time: .standard) } ?? "never")
            LabeledContent("Widget last read", value: seen.map { $0.formatted(date: .abbreviated, time: .standard) } ?? "never")
            Button("Refresh Widgets") {
                WidgetBridge.shared.update(player: AppServices.player, library: library)
            }
        } header: {
            Text("Home Screen widget")
        } footer: {
            Text("The widget reads what's playing from a folder Vela shares with it (an App Group). If the shared folder isn't available, SideStore didn't keep that permission when it signed Vela.")
        }
    }

    // MARK: Problems

    private var problemsSection: some View {
        Section {
            Button {
                UIPasteboard.general.string = CrashLog.report(library: library, history: history)
                Haptics.tap()
                reportCopied = true
            } label: {
                Label(reportCopied ? "Copied: paste it into a message" : "Copy Report",
                      systemImage: reportCopied ? "checkmark" : "doc.on.doc")
            }
            if problems.isEmpty {
                Text("Nothing has gone wrong lately.").foregroundStyle(.secondary)
            } else {
                ForEach(problems.prefix(30)) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.message)
                            .font(entry.area == "Crash" ? .caption.monospaced() : .subheadline)
                            .lineLimit(entry.area == "Crash" ? 8 : nil)
                            .textSelection(.enabled)
                        Text("\(entry.area) · \(entry.date.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Button("Clear", role: .destructive) {
                    Diagnostics.clear()
                    problems = []
                }
            }
        } header: {
            Text("Recent problems")
        } footer: {
            Text("Crashes and unexpected closes are noted here the next time Vela opens. Copy Report puts your version, phone, settings and these problems on the clipboard, without your songs or browsing (a problem note may name a song that failed to play).")
        }
    }

    private var aboutSection: some View {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return Section("About") {
            LabeledContent("Version", value: "\(version) (\(build))")
            LabeledContent("Songs", value: "\(library.tracks.count)")
            LabeledContent("Playlists", value: "\(library.playlists.count)")
            LabeledContent("Listening history", value: "\(history.events.count) entries")
        }
    }
}

private extension String {
    func nonEmptyOr(_ fallback: String) -> String { isEmpty ? fallback : self }
}
