import Foundation

/// One stretch of listening to one song.
struct PlayEvent: Codable, Identifiable {
    let id: UUID
    let trackID: UUID
    let start: Date
    /// Seconds actually listened (pauses don't count).
    let seconds: Double
    /// Length of the song at the time, so "did this count as a play" can be judged later.
    let trackDuration: Double
    /// The user moved on before it counted as a play.
    let skipped: Bool
    // Snapshot, so stats still make sense if the song is later renamed or deleted.
    let title: String
    let artist: String
    let album: String
    let fromYouTube: Bool

    /// Counts as a play: 30 seconds, or half the song if it's shorter than a minute.
    var countsAsPlay: Bool {
        seconds >= min(30, max(trackDuration, 1) * 0.5)
    }
}

/// Everything listened to, kept on the phone for the Stats tab.
final class ListeningHistory: ObservableObject {
    @Published private(set) var events: [PlayEvent] = []
    private let file: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vela", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        file = support.appendingPathComponent("history.json")
        // Read off the main thread so the launcher appears straight away; Stats and Wisp fill in a moment later.
        let source = self.file
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let saved = (try? Data(contentsOf: source)).flatMap { try? JSONDecoder().decode([PlayEvent].self, from: $0) } ?? []
            DispatchQueue.main.async { self?.finishLoading(saved) }
        }
    }

    /// False until the saved history is in; nothing is written before then, so it can't be overwritten.
    private(set) var isLoaded = false
    /// History was cleared or restored from a backup before loading finished: the old copy is dropped.
    private var discardLoad = false

    private func finishLoading(_ saved: [PlayEvent]) {
        isLoaded = true
        if discardLoad {
            save()
            return
        }
        let fresh = events
        events = saved + fresh
        if !fresh.isEmpty { save() }
    }

    func record(track: Track, start: Date, seconds: Double, skipped: Bool) {
        guard seconds >= 5 else { return }   // ignore accidental taps
        let event = PlayEvent(
            id: UUID(), trackID: track.id, start: start, seconds: seconds,
            trackDuration: track.duration, skipped: skipped,
            title: track.title, artist: track.artist, album: track.album,
            fromYouTube: track.isFromYouTube
        )
        events.append(event)
        save()
    }

    /// Moves play history from removed duplicate songs onto the copy that was kept.
    func reassign(from ids: Set<UUID>, to keptID: UUID) {
        var changed = false
        events = events.map { event in
            guard ids.contains(event.trackID) else { return event }
            changed = true
            return PlayEvent(id: event.id, trackID: keptID, start: event.start, seconds: event.seconds,
                             trackDuration: event.trackDuration, skipped: event.skipped, title: event.title,
                             artist: event.artist, album: event.album, fromYouTube: event.fromYouTube)
        }
        if changed { save() }
    }

    func clearAll() {
        if !isLoaded { discardLoad = true }
        events = []
        save()
    }

    /// Replaces the history with a backup's.
    func restore(_ restored: [PlayEvent]) {
        if !isLoaded { discardLoad = true }
        events = restored.sorted { $0.start < $1.start }
        save()
    }

    private static let saveQueue = DispatchQueue(label: "vela.history.save", qos: .utility)

    /// Encodes and writes off the main thread (years of listening is a big file).
    private func save() {
        guard isLoaded else { return }
        let snapshot = events
        let source = self.file
        Self.saveQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: file, options: .atomic)
            }
        }
    }
}

extension Track {
    /// Saved with the "Save to Vela" shortcut, or streamed from YouTube.
    var isFromYouTube: Bool {
        if isStream { return true }
        let stem = (fileName as NSString).lastPathComponent
        return MusicLibrary.parseShortcutName((stem as NSString).deletingPathExtension) != nil
    }
}
