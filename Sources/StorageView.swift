import SwiftUI
import WebKit

// Settings › Library & Data › Storage: what Vela is using on the phone, as one coloured bar and a
// list, with a clear button for everything that can safely go.

struct StorageView: View {
    @EnvironmentObject private var library: MusicLibrary

    private enum Kind: String, CaseIterable, Identifiable {
        case songs, downloads, backups, artwork, thumbnails, lyrics, streams, webCache, siteData, temp, data
        var id: String { rawValue }

        var title: String {
            switch self {
            case .songs: return "Songs and your files"
            case .downloads: return "Browse downloads"
            case .backups: return "Backups"
            case .artwork: return "Cover art"
            case .thumbnails: return "List cover cache"
            case .lyrics: return "Lyrics"
            case .streams: return "Streamed songs cache"
            case .webCache: return "Website caches"
            case .siteData: return "Website data and sign-ins"
            case .temp: return "Temporary files"
            case .data: return "Library, history and settings"
            }
        }

        var colour: Color {
            switch self {
            case .songs: return .listenAccent
            case .downloads: return .orange
            case .backups: return .teal
            case .artwork: return .pink
            case .thumbnails: return .pink.opacity(0.55)
            case .lyrics: return .yellow
            case .streams: return .red
            case .webCache: return .blue
            case .siteData: return .indigo
            case .temp: return .gray
            case .data: return .green
            }
        }

        /// What the clear button does, or nil when there's nothing safe to clear.
        var action: String? {
            switch self {
            case .songs, .data: return nil
            case .downloads, .backups: return "Delete"
            case .artwork: return "Tidy"
            default: return "Clear"
            }
        }

        var confirmTitle: String {
            switch self {
            case .downloads: return "Delete all Browse downloads?"
            case .backups: return "Delete all backups on this iPhone?"
            case .artwork: return "Remove unused cover art?"
            case .thumbnails: return "Clear the list cover cache?"
            case .lyrics: return "Clear saved lyrics?"
            case .streams: return "Clear the streamed songs cache?"
            case .webCache: return "Clear website caches?"
            case .siteData: return "Clear Browse's website data?"
            case .temp: return "Clear temporary files?"
            default: return ""
            }
        }

        var confirmMessage: String {
            switch self {
            case .downloads: return "Removes everything in Files \u{203A} On My iPhone \u{203A} Vela \u{203A} Downloads. Songs you moved into Music aren't touched."
            case .backups: return "Removes the backup files in Vela \u{203A} Backups. Copies you saved elsewhere aren't touched."
            case .artwork: return "Removes cover pictures that no song uses any more."
            case .thumbnails: return "Small covers for lists are made again as you scroll."
            case .lyrics: return "Lyrics are downloaded again the next time you open them."
            case .streams: return "Songs streamed from YouTube are fetched again the next time they play."
            case .webCache: return "Cached pages and pictures for Browse and Watch are removed. You stay signed in everywhere."
            case .siteData: return "Signs you out of websites in Browse and removes their cookies. YouTube (Watch) stays signed in."
            case .temp: return "Leftovers from imports, zips and transfers. Nothing you'd miss."
            default: return ""
            }
        }
    }

    private struct BigFile: Identifiable {
        let url: URL
        let size: Int64
        var id: URL { url }
    }

    @State private var sizes: [Kind: Int64] = [:]
    @State private var freeSpace: Int64?
    @State private var biggest: [BigFile] = []
    @State private var confirm: Kind?
    @State private var working: Kind?
    @State private var note: String?

    private var total: Int64 { sizes.values.reduce(0, +) }

    var body: some View {
        List {
            Section {
                if sizes.isEmpty {
                    HStack { Spacer(); ProgressView(); Spacer() }.padding(.vertical, 20)
                } else {
                    summary
                }
            }

            Section {
                ForEach(Kind.allCases) { kind in row(kind) }
            } footer: {
                Text("Clearing caches never touches your songs, playlists, likes or history. Website caches cover both Browse and Watch, which share one store.")
            }

            if !biggest.isEmpty {
                Section {
                    ForEach(biggest) { file in
                        HStack {
                            Image(systemName: MusicLibrary.audioExtensions.contains(file.url.pathExtension.lowercased()) ? "music.note" : "doc")
                                .foregroundStyle(.secondary)
                                .frame(width: 22)
                            Text(file.url.lastPathComponent).lineLimit(1)
                            Spacer()
                            Text(StorageUsage.text(file.size))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    NavigationLink {
                        VelaFilesView(inSheet: false)
                    } label: {
                        Label("Open Vela Files", systemImage: "folder")
                    }
                } header: {
                    Text("Biggest files")
                } footer: {
                    Text("Rename, move or delete files in Vela Files.")
                }
            }

            if let note {
                Section { Text(note).font(.subheadline) }
            }
        }
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .task { await measure() }
        .refreshable { await measure() }
        .confirmationDialog(confirm?.confirmTitle ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            titleVisibility: .visible, presenting: confirm) { kind in
            Button(kind.action ?? "Clear", role: .destructive) { Task { await clear(kind) } }
        } message: { kind in
            Text(kind.confirmMessage)
        }
    }

    // MARK: Pieces

    private var summary: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(StorageUsage.text(total))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                Text("used by Vela").foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                HStack(spacing: 1.5) {
                    ForEach(Kind.allCases.filter { (sizes[$0] ?? 0) > 0 }) { kind in
                        Rectangle()
                            .fill(kind.colour)
                            .frame(width: max(2, geo.size.width * CGFloat(sizes[kind] ?? 0) / CGFloat(max(total, 1))))
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 14)
            .clipShape(Capsule())
            .background(Capsule().fill(Color.white.opacity(0.08)))
            if let freeSpace {
                Text("\(StorageUsage.text(freeSpace)) free on this iPhone")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }

    private func row(_ kind: Kind) -> some View {
        HStack(spacing: 10) {
            Circle().fill(kind.colour).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 1) {
                Text(kind.title)
                Text(sizes[kind].map(StorageUsage.text) ?? "\u{2026}")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if working == kind {
                ProgressView()
            } else if let action = kind.action, (sizes[kind] ?? 0) > 0 {
                Button(action) { confirm = kind }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(kind == .downloads || kind == .backups || kind == .siteData ? Color.red : Color.listenAccent)
            }
        }
    }

    // MARK: Measuring

    private static var caches: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0] }
    private static var libraryDir: URL { FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0] }
    private static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Vela", isDirectory: true)
    }

    private func measure() async {
        let documents = library.documents
        let artwork = library.artworkFolder
        let thumbs = library.thumbnailFolder
        let downloads = Self.documentsFolder("Downloads")
        let backups = BackupManager.folder
        let caches = Self.caches
        let webKit = Self.libraryDir.appendingPathComponent("WebKit", isDirectory: true)
        let support = Self.support
        let temp = FileManager.default.temporaryDirectory

        let result: ([Kind: Int64], [BigFile]) = await Task.detached(priority: .utility) {
            var s: [Kind: Int64] = [:]
            s[.songs] = StorageUsage.size(of: documents, excluding: [backups, downloads])
            s[.downloads] = StorageUsage.size(of: downloads)
            s[.backups] = StorageUsage.size(of: backups)
            s[.artwork] = StorageUsage.size(of: artwork)
            s[.thumbnails] = StorageUsage.size(of: thumbs)
            s[.lyrics] = StorageUsage.size(of: LyricsService.folder)
            s[.streams] = StorageUsage.size(of: StreamCache.folder)
            s[.webCache] = StorageUsage.size(of: caches, excluding: [StreamCache.folder, thumbs, LyricsService.folder])
            s[.siteData] = StorageUsage.size(of: webKit)
            s[.temp] = StorageUsage.size(of: temp)
            s[.data] = StorageUsage.size(of: support, excluding: [artwork, LyricsService.folder, StreamCache.folder])
            return (s, Self.biggestFiles(in: documents, excluding: backups))
        }.value
        sizes = result.0
        biggest = result.1
        let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        freeSpace = values?.volumeAvailableCapacityForImportantUsage
    }

    private static func documentsFolder(_ name: String) -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(name, isDirectory: true)
    }

    private static func biggestFiles(in folder: URL, excluding excluded: URL) -> [BigFile] {
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isDirectoryKey],
                                                              options: [.skipsHiddenFiles]) else { return [] }
        let skip = excluded.standardizedFileURL.path
        var files: [BigFile] = []
        while let url = enumerator.nextObject() as? URL {
            if url.standardizedFileURL.path == skip { enumerator.skipDescendants(); continue }
            let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isDirectoryKey])
            if values?.isDirectory == true { continue }
            files.append(BigFile(url: url, size: Int64(values?.totalFileAllocatedSize ?? 0)))
        }
        return Array(files.sorted { $0.size > $1.size }.prefix(8))
    }

    // MARK: Clearing

    private func clear(_ kind: Kind) async {
        working = kind
        defer { working = nil }
        let before = sizes[kind] ?? 0
        let fm = FileManager.default
        func empty(_ folder: URL) {
            for file in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                try? fm.removeItem(at: file)
            }
        }
        switch kind {
        case .downloads: empty(Self.documentsFolder("Downloads"))
        case .backups: empty(BackupManager.folder)
        case .artwork: _ = library.removeUnusedArtwork()
        case .thumbnails: library.clearThumbnails()
        case .lyrics: empty(LyricsService.folder)
        case .streams: StreamCache.clear()
        case .webCache:
            let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache,
                                      WKWebsiteDataTypeOfflineWebApplicationCache]
            await WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast)
            URLCache.shared.removeAllCachedResponses()
        case .siteData:
            let store = WKWebsiteDataStore.default()
            let all = WKWebsiteDataStore.allWebsiteDataTypes()
            let records = await store.dataRecords(ofTypes: all)
            let keepers = ["youtube", "google", "ytimg", "ggpht"]
            let goners = records.filter { record in !keepers.contains { record.displayName.lowercased().contains($0) } }
            await store.removeData(ofTypes: all, for: goners)
        case .temp: empty(fm.temporaryDirectory)
        case .songs, .data: break
        }
        await measure()
        let freed = max(0, before - (sizes[kind] ?? 0))
        note = freed > 0 ? "Freed \(StorageUsage.text(freed))." : "Nothing more to clear there."
        Haptics.tap()
    }
}
