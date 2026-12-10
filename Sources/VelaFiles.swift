import Compression
import SwiftUI
import UniformTypeIdentifiers

// Vela's own file manager: browse the Vela folder (what Files shows as On My iPhone › Vela),
// make folders, rename, share, delete, zip and unzip, without leaving the app.

// MARK: - Zip

enum ZipArchive {
    enum ZipError: LocalizedError {
        case notZip, unsupported(String), damaged
        var errorDescription: String? {
            switch self {
            case .notZip: return "This isn't a zip file."
            case .unsupported(let what): return "This zip uses \(what), which Vela can't unpack."
            case .damaged: return "This zip looks damaged."
            }
        }
    }

    /// Zips files and folders into `destination` (using the system's own zipper).
    static func zip(_ items: [URL], to destination: URL) throws {
        let fm = FileManager.default
        // The system zips one folder at a time, so gather everything into one first.
        let staging = fm.temporaryDirectory.appendingPathComponent("zip-\(UUID().uuidString)", isDirectory: true)
        let folder = staging.appendingPathComponent(destination.deletingPathExtension().lastPathComponent, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        for item in items {
            try fm.copyItem(at: item, to: folder.appendingPathComponent(item.lastPathComponent))
        }
        var coordinatorError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinatorError) { zipped in
            do {
                if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
                try fm.copyItem(at: zipped, to: destination)
            } catch {
                copyError = error
            }
        }
        if let coordinatorError { throw coordinatorError }
        if let copyError { throw copyError }
    }

    /// Unpacks a zip into `folder`. Returns how many files came out.
    @discardableResult
    static func unzip(_ zip: URL, into folder: URL) throws -> Int {
        let data = try Data(contentsOf: zip, options: .mappedIfSafe)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        func u16(_ at: Int) throws -> Int {
            guard at >= 0, at + 2 <= data.count else { throw ZipError.damaged }
            return Int(data[data.startIndex + at]) | Int(data[data.startIndex + at + 1]) << 8
        }
        func u32(_ at: Int) throws -> Int {
            guard at >= 0, at + 4 <= data.count else { throw ZipError.damaged }
            let low = try u16(at)
            let high = try u16(at + 2)
            return low | high << 16
        }

        // The end-of-directory record is in the last 64 KB.
        var end = -1
        var i = data.count - 22
        let stop = max(0, data.count - 65_557)
        while i >= stop {
            if try u32(i) == 0x0605_4B50 { end = i; break }
            i -= 1
        }
        guard end >= 0 else { throw ZipError.notZip }
        let count = try u16(end + 10)
        var entry = try u32(end + 16)
        if count == 0xFFFF || entry == 0xFFFF_FFFF { throw ZipError.unsupported("the Zip64 format") }

        let base = folder.standardizedFileURL.path
        var written = 0
        for _ in 0..<count {
            guard try u32(entry) == 0x0201_4B50 else { throw ZipError.damaged }
            let flags = try u16(entry + 8)
            let method = try u16(entry + 10)
            let compressed = try u32(entry + 20)
            let size = try u32(entry + 24)
            let nameLength = try u16(entry + 28)
            let extraLength = try u16(entry + 30)
            let commentLength = try u16(entry + 32)
            let local = try u32(entry + 42)
            guard entry + 46 + nameLength <= data.count else { throw ZipError.damaged }
            let nameBytes = data.subdata(in: (data.startIndex + entry + 46)..<(data.startIndex + entry + 46 + nameLength))
            let name = (flags & 0x800 != 0 ? String(data: nameBytes, encoding: .utf8) : nil)
                ?? String(data: nameBytes, encoding: .utf8)
                ?? String(decoding: nameBytes, as: UTF8.self)
            entry += 46 + nameLength + extraLength + commentLength

            // Skip Mac clutter and anything trying to escape the folder.
            if name.hasPrefix("__MACOSX/") || name.split(separator: "/").contains("..") || (name as NSString).lastPathComponent == ".DS_Store" { continue }
            if flags & 0x1 != 0 { throw ZipError.unsupported("a password") }
            let target = folder.appendingPathComponent(name).standardizedFileURL
            guard target.path.hasPrefix(base + "/") || target.path == base else { continue }
            if name.hasSuffix("/") {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            if compressed == 0xFFFF_FFFF || size == 0xFFFF_FFFF { throw ZipError.unsupported("the Zip64 format") }

            guard try u32(local) == 0x0403_4B50 else { throw ZipError.damaged }
            let localNameLength = try u16(local + 26)
            let localExtraLength = try u16(local + 28)
            let start = local + 30 + localNameLength + localExtraLength
            guard start + compressed <= data.count else { throw ZipError.damaged }
            let packed = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + compressed))

            let output: Data
            switch method {
            case 0:
                output = packed
            case 8:
                if size == 0 {
                    output = Data()
                } else {
                    var buffer = Data(count: size)
                    let produced = buffer.withUnsafeMutableBytes { dst in
                        packed.withUnsafeBytes { src in
                            compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                                      src.bindMemory(to: UInt8.self).baseAddress!, compressed,
                                                      nil, COMPRESSION_ZLIB)
                        }
                    }
                    guard produced == size else { throw ZipError.damaged }
                    output = buffer
                }
            default:
                throw ZipError.unsupported("compression method \(method)")
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            var destination = target
            var n = 2
            while fm.fileExists(atPath: destination.path) {
                let stem = target.deletingPathExtension().lastPathComponent
                let ext = target.pathExtension
                destination = target.deletingLastPathComponent().appendingPathComponent("\(stem) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
                n += 1
            }
            try output.write(to: destination)
            written += 1
        }
        return written
    }
}

// MARK: - Browser

private struct FileItem: Identifiable, Hashable {
    let url: URL
    let isFolder: Bool
    let size: Int64
    let modified: Date
    var id: URL { url }
    var name: String { url.lastPathComponent }

    var symbol: String {
        if isFolder { return "folder.fill" }
        let ext = url.pathExtension.lowercased()
        if MusicLibrary.audioExtensions.contains(ext) { return "music.note" }
        switch ext {
        case "zip": return "doc.zipper"
        case "jpg", "jpeg", "png", "heic", "gif", "webp": return "photo"
        case "mp4", "mov", "m4v": return "film"
        case "pdf": return "doc.richtext"
        case "txt", "md", "json", "lrc": return "doc.text"
        default: return "doc"
        }
    }
}

/// The Vela folder, ready to open from Listen or Settings.
struct VelaFilesView: View {
    @EnvironmentObject private var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    /// False when pushed inside another navigation stack (Settings).
    var inSheet = true

    var body: some View {
        if inSheet {
            NavigationStack {
                FolderView(folder: library.documents, isRoot: true)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    }
            }
            .tint(.listenAccent)
        } else {
            FolderView(folder: library.documents, isRoot: true)
        }
    }
}

private struct FolderView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: PlayerController
    let folder: URL
    var isRoot = false

    @State private var items: [FileItem] = []
    @State private var renaming: FileItem?
    @State private var newName = ""
    @State private var creatingFolder = false
    @State private var deleting: FileItem?
    @State private var importing = false
    @State private var message: String?
    @State private var working = false

    var body: some View {
        List {
            if items.isEmpty {
                Text("This folder is empty.").foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                row(item)
                    .contextMenu { actions(item) }
                    .swipeActions {
                        Button(role: .destructive) { deleting = item } label: { Label("Delete", systemImage: "trash") }
                        Button { startRename(item) } label: { Label("Rename", systemImage: "pencil") }
                            .tint(.orange)
                    }
            }
        }
        .listStyle(.plain)
        .overlay { if working { ProgressView().controlSize(.large) } }
        .navigationTitle(isRoot ? "Vela Files" : folder.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { newName = ""; creatingFolder = true } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                    Button { importing = true } label: { Label("Copy Files In\u{2026}", systemImage: "square.and.arrow.down") }
                    if !items.isEmpty {
                        Button { zip(items, name: folder.lastPathComponent) } label: { Label("Zip Everything Here", systemImage: "doc.zipper") }
                    }
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .refreshable { reload() }
        .onAppear { reload() }
        .safeAreaInset(edge: .bottom) {
            if let message {
                Text(message)
                    .font(.footnote)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 8)
                    .onTapGesture { self.message = nil }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Rename") { if let renaming { rename(renaming, to: newName) } }
        }
        .alert("New Folder", isPresented: $creatingFolder) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { makeFolder(newName) }
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { item in
            Button("Delete", role: .destructive) { delete(item) }
        } message: { item in
            Text(deleteMessage(item))
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            copyIn(urls)
        }
    }

    @ViewBuilder
    private func row(_ item: FileItem) -> some View {
        if item.isFolder {
            NavigationLink {
                FolderView(folder: item.url)
            } label: {
                label(item)
            }
        } else {
            Button {
                open(item)
            } label: {
                label(item)
            }
            .buttonStyle(.plain)
        }
    }

    private func label(_ item: FileItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.symbol)
                .font(.title3)
                .foregroundStyle(item.isFolder ? Color.listenAccent : Color.secondary)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(2)
                Text(item.isFolder ? item.modified.formatted(date: .abbreviated, time: .omitted)
                     : "\(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)) \u{00B7} \(item.modified.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func actions(_ item: FileItem) -> some View {
        if isAudio(item), track(for: item) != nil {
            Button { open(item) } label: { Label("Play", systemImage: "play") }
        }
        if item.url.pathExtension.lowercased() == "zip" {
            Button { unzip(item) } label: { Label("Unzip Here", systemImage: "arrow.up.bin") }
        }
        Button { zip([item], name: item.url.deletingPathExtension().lastPathComponent) } label: {
            Label("Zip", systemImage: "doc.zipper")
        }
        Button { startRename(item) } label: { Label("Rename", systemImage: "pencil") }
        ShareLink(item: item.url) { Label("Share", systemImage: "square.and.arrow.up") }
        Divider()
        Button(role: .destructive) { deleting = item } label: { Label("Delete", systemImage: "trash") }
    }

    // MARK: Actions

    private func reload() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let urls = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        items = urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return FileItem(url: url, isFolder: values?.isDirectory ?? false,
                            size: Int64(values?.fileSize ?? 0), modified: values?.contentModificationDate ?? .distantPast)
        }
        .sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    private func relative(_ url: URL) -> String? {
        let base = library.documents.resolvingSymlinksInPath().path
        let path = url.resolvingSymlinksInPath().path
        guard path.hasPrefix(base + "/") else { return nil }
        return String(path.dropFirst(base.count + 1))
    }

    private func isAudio(_ item: FileItem) -> Bool {
        MusicLibrary.audioExtensions.contains(item.url.pathExtension.lowercased())
    }

    private func track(for item: FileItem) -> Track? {
        guard let rel = relative(item.url) else { return nil }
        return library.tracks.first { $0.fileName == rel }
    }

    /// Songs play; anything else opens the share sheet (Quick Look, other apps, AirDrop).
    private func open(_ item: FileItem) {
        if let track = track(for: item) {
            Haptics.tap()
            player.play([track])
            show("Playing \u{201C}\(track.title)\u{201D}")
        } else {
            share(item.url)
        }
    }

    private func share(_ url: URL) {
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        guard let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
              var top = scene.windows.first(where: \.isKeyWindow)?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        sheet.popoverPresentationController?.sourceView = top.view
        top.present(sheet, animated: true)
    }

    private func startRename(_ item: FileItem) {
        newName = item.name
        renaming = item
    }

    private func rename(_ item: FileItem, to raw: String) {
        renaming = nil
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        guard !name.isEmpty, name != item.name else { return }
        let target = item.url.deletingLastPathComponent().appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: target.path) else { return show("Something called \u{201C}\(name)\u{201D} is already here.") }
        let oldRel = relative(item.url)
        do {
            try FileManager.default.moveItem(at: item.url, to: target)
            if let oldRel, let newRel = relative(target) { library.pathRenamed(from: oldRel, to: newRel) }
            reload()
            Task { await library.refresh() }
        } catch {
            show("Couldn't rename: \(error.localizedDescription)")
        }
    }

    private func makeFolder(_ raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        guard !name.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: false)
            reload()
        } catch {
            show("Couldn't make the folder: \(error.localizedDescription)")
        }
    }

    private var deleteTitle: String {
        deleting.map { "Delete \u{201C}\($0.name)\u{201D}?" } ?? "Delete?"
    }

    private func deleteMessage(_ item: FileItem) -> String {
        guard let rel = relative(item.url) else { return "This can't be undone." }
        let songs = library.tracks.filter { $0.fileName == rel || $0.fileName.hasPrefix(rel + "/") }.count
        if songs > 0 {
            return "This removes \(songs) song\(songs == 1 ? "" : "s") from your library and from the phone. This can't be undone."
        }
        return "This deletes it from the phone. This can't be undone."
    }

    private func delete(_ item: FileItem) {
        deleting = nil
        do {
            try FileManager.default.removeItem(at: item.url)
            reload()
            Task { await library.refresh() }
        } catch {
            show("Couldn't delete: \(error.localizedDescription)")
        }
    }

    private func copyIn(_ urls: [URL]) {
        var copied = 0
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            var target = folder.appendingPathComponent(url.lastPathComponent)
            var n = 2
            while FileManager.default.fileExists(atPath: target.path) {
                let stem = url.deletingPathExtension().lastPathComponent
                let ext = url.pathExtension
                target = folder.appendingPathComponent("\(stem) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
                n += 1
            }
            if (try? FileManager.default.copyItem(at: url, to: target)) != nil { copied += 1 }
        }
        reload()
        show("Copied \(copied) item\(copied == 1 ? "" : "s").")
        Task { await library.refresh() }
    }

    private func zip(_ chosen: [FileItem], name: String) {
        var target = folder.appendingPathComponent("\(name).zip")
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(name) \(n).zip")
            n += 1
        }
        let urls = chosen.map(\.url).filter { $0 != target }
        working = true
        let destination = target
        Task.detached(priority: .userInitiated) {
            let result: String
            do {
                try ZipArchive.zip(urls, to: destination)
                result = "Made \(destination.lastPathComponent)."
            } catch {
                result = "Couldn't zip: \(error.localizedDescription)"
            }
            await MainActor.run {
                working = false
                reload()
                show(result)
            }
        }
    }

    private func unzip(_ item: FileItem) {
        let into = folder.appendingPathComponent(item.url.deletingPathExtension().lastPathComponent, isDirectory: true)
        working = true
        let source = item.url
        Task.detached(priority: .userInitiated) {
            let result: String
            do {
                let count = try ZipArchive.unzip(source, into: into)
                result = "Unzipped \(count) file\(count == 1 ? "" : "s") into \u{201C}\(into.lastPathComponent)\u{201D}."
            } catch {
                result = "Couldn't unzip: \(error.localizedDescription)"
            }
            await MainActor.run {
                working = false
                reload()
                show(result)
                // Any songs inside join the library.
                Task { await library.refresh() }
            }
        }
    }

    private func show(_ text: String) {
        withAnimation { message = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            withAnimation { if message == text { message = nil } }
        }
    }
}
