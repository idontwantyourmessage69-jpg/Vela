import SwiftUI
import UniformTypeIdentifiers

/// Everything Vela knows that isn't the music files themselves: songs' details, likes and analysis,
/// playlists, listening history, settings and cover art. One JSON file.
struct VelaBackup: Codable {
    var format = 1
    var created: Date
    var appVersion: String
    var tracks: [Track]
    var playlists: [Playlist]
    var history: [PlayEvent]
    var settings: [String: SettingValue]
    /// Cover art by song id (JPEG).
    var artwork: [String: Data]

    enum SettingValue: Codable {
        case bool(Bool)
        case int(Int)
        case double(Double)
        case string(String)
    }
}

enum BackupManager {
    /// Files › On My iPhone › Vela › Backups.
    static let folder: URL = {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private static let systemPrefixes = ["Apple", "NS", "AK", "PK", "com.", "WebKit", "IN", "MSV", "CK", "MF", "UI"]

    /// Vela's own settings (system keys left out).
    static func currentSettings() -> [String: VelaBackup.SettingValue] {
        var result: [String: VelaBackup.SettingValue] = [:]
        for (key, value) in UserDefaults.standard.dictionaryRepresentation() {
            guard !systemPrefixes.contains(where: { key.hasPrefix($0) }), !key.contains(".") else { continue }
            if let text = value as? String {
                result[key] = .string(text)
            } else if let number = value as? NSNumber {
                if CFGetTypeID(number) == CFBooleanGetTypeID() {
                    result[key] = .bool(number.boolValue)
                } else if CFNumberIsFloatType(number as CFNumber) {
                    result[key] = .double(number.doubleValue)
                } else {
                    result[key] = .int(number.intValue)
                }
            }
        }
        return result
    }

    /// Writes a backup into the Backups folder and returns it.
    @MainActor
    static func makeBackup(library: MusicLibrary, history: ListeningHistory) async throws -> URL {
        library.flush()
        let snapshot = library.snapshot
        var artwork: [String: Data] = [:]
        for track in snapshot.tracks where track.hasArtwork {
            if let data = library.artworkData(track.id) { artwork[track.id.uuidString] = data }
        }
        let backup = VelaBackup(
            created: Date(),
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?",
            tracks: snapshot.tracks,
            playlists: snapshot.playlists,
            history: history.events,
            settings: currentSettings(),
            artwork: artwork
        )
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        let url = folder.appendingPathComponent("Vela Backup \(formatter.string(from: backup.created)).json")
        try await Task.detached(priority: .userInitiated) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(backup).write(to: url, options: .atomic)
        }.value
        return url
    }

    static func read(_ url: URL) async throws -> VelaBackup {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        return try await Task.detached(priority: .userInitiated) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(VelaBackup.self, from: data)
        }.value
    }

    @MainActor
    static func restore(_ backup: VelaBackup, library: MusicLibrary, history: ListeningHistory, player: PlayerController) async {
        player.stop()
        let defaults = UserDefaults.standard
        for (key, value) in backup.settings {
            switch value {
            case .bool(let v): defaults.set(v, forKey: key)
            case .int(let v): defaults.set(v, forKey: key)
            case .double(let v): defaults.set(v, forKey: key)
            case .string(let v): defaults.set(v, forKey: key)
            }
        }
        var artwork: [UUID: Data] = [:]
        for (key, data) in backup.artwork {
            if let id = UUID(uuidString: key) { artwork[id] = data }
        }
        history.restore(backup.history)
        await library.restore(tracks: backup.tracks, playlists: backup.playlists, artwork: artwork)
        player.applyEqualizer()
    }
}

/// Settings › Backup: export everything to a file (save it to iCloud Drive or anywhere in Files), or restore one.
struct BackupView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var player: PlayerController
    @State private var working = false
    @State private var latest: URL?
    @State private var message: String?
    @State private var importing = false
    @State private var pending: VelaBackup?
    @State private var existing: [URL] = []

    var body: some View {
        Form {
            Section {
                Button {
                    Task { await export() }
                } label: {
                    HStack {
                        Label("Back Up Now", systemImage: "externaldrive.badge.plus")
                        Spacer()
                        if working { ProgressView() }
                    }
                }
                .disabled(working)
                if let latest {
                    ShareLink(item: latest) {
                        Label("Save or Send \u{201C}\(latest.lastPathComponent)\u{201D}…", systemImage: "square.and.arrow.up")
                    }
                }
            } header: {
                Text("Back up")
            } footer: {
                Text("Saves your song details, likes, tempo and key, playlists, listening history, settings and cover art "
                     + "to Files › On My iPhone › Vela › Backups. Use Save or Send to put a copy in iCloud Drive. "
                     + "Your music files aren't included: they're already in Files.")
            }

            Section {
                Button {
                    importing = true
                } label: {
                    Label("Restore from a Backup…", systemImage: "arrow.counterclockwise")
                }
                .disabled(working)
            } header: {
                Text("Restore")
            } footer: {
                Text("Replaces Vela's library details, playlists, history and settings with the backup's. "
                     + "Put the music files back in Files › On My iPhone › Vela first: songs whose files are missing are left out.")
            }

            if !existing.isEmpty {
                Section("Backups on this iPhone") {
                    ForEach(existing, id: \.self) { url in
                        ShareLink(item: url) {
                            HStack {
                                Text(url.deletingPathExtension().lastPathComponent)
                                Spacer()
                                Text(StorageUsage.text(StorageUsage.size(of: url)))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in
                        for i in offsets { try? FileManager.default.removeItem(at: existing[i]) }
                        listBackups()
                    }
                }
            }

            if let message {
                Section { Text(message).font(.subheadline) }
            }
        }
        .navigationTitle("Backup")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: listBackups)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            Task {
                do {
                    pending = try await BackupManager.read(url)
                } catch {
                    message = "That file isn't a Vela backup (\(error.localizedDescription))."
                    Diagnostics.log("Restore failed: \(error.localizedDescription)", area: "Backup")
                }
            }
        }
        .confirmationDialog("Restore this backup?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { backup in
            Button("Replace Everything", role: .destructive) {
                Task {
                    working = true
                    await BackupManager.restore(backup, library: library, history: history, player: player)
                    working = false
                    message = "Restored \(library.tracks.count) songs, \(backup.playlists.count) playlists and \(backup.history.count) listens."
                }
            }
        } message: { backup in
            Text("Made \(backup.created.formatted(date: .abbreviated, time: .shortened)): \(backup.tracks.count) songs, "
                 + "\(backup.playlists.count) playlists, \(backup.history.count) listens. What's in Vela now is replaced.")
        }
    }

    private func export() async {
        working = true
        defer { working = false }
        do {
            latest = try await BackupManager.makeBackup(library: library, history: history)
            message = nil
            listBackups()
        } catch {
            message = "Couldn't back up: \(error.localizedDescription)"
            Diagnostics.log("Backup failed: \(error.localizedDescription)", area: "Backup")
        }
    }

    private func listBackups() {
        let files = (try? FileManager.default.contentsOfDirectory(at: BackupManager.folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        existing = files.filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}
