import AVFoundation
import MediaPlayer
import SwiftUI

/// Plays the queue, keeps lock-screen / Control Center info current, and
/// answers headphone and remote controls.
final class PlayerController: ObservableObject {
    enum RepeatMode: String, Codable { case off, all, one }

    @Published private(set) var queue: [Track] = []
    @Published private(set) var index: Int?
    @Published private(set) var isPlaying = false
    @Published var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var shuffleOn = false
    @Published private(set) var repeatMode: RepeatMode = .off

    /// "Loading from YouTube…" or a streaming error, shown in place of the artist.
    @Published private(set) var status: String?

    /// Set while the user drags the scrubber, so the time observer doesn't fight them.
    var isScrubbing = false
    /// Identifies the latest load, so a slow stream lookup can't start a song the user has skipped past.
    private var loadToken = UUID()
    /// Stream URLs handed over from Watch's player, by video id (valid for this app session).
    private var streamOverrides: [String: (url: URL, userAgent: String)] = [:]

    /// Remembers the stream Watch's player is using for a video, so Listen can play it without asking YouTube again.
    func useStream(_ url: URL, userAgent: String, for videoID: String) {
        streamOverrides[videoID] = (url, userAgent)
    }

    /// Live frequency bands for the visualizer.
    let spectrum = AudioSpectrum()

    var current: Track? {
        guard let i = index, queue.indices.contains(i) else { return nil }
        // Prefer the library's copy so renames and likes show up immediately.
        return library.track(queue[i].id) ?? queue[i]
    }

    var upNext: [Track] {
        guard let i = index, i + 1 < queue.count else { return [] }
        return Array(queue[(i + 1)...])
    }

    private let library: MusicLibrary
    private let player = AVPlayer()
    /// The queue in its original order, restored when shuffle is turned off.
    private var unshuffled: [Track] = []
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private var notificationTokens: [NSObjectProtocol] = []

    // MARK: Listening history

    let history: ListeningHistory
    /// The song being listened to right now, and how long it's actually been heard.
    private var session: (track: Track, start: Date, seconds: Double)?
    private var lastTick: Date?
    /// Set when a song ends on its own, so the next load doesn't count it as skipped.
    private var endedNaturally = false

    private func beginSession(_ track: Track) {
        commitSession()
        session = (track, Date(), 0)
        lastTick = nil
    }

    /// Saves the current listening session. Moving on before it counts as a play marks it skipped.
    private func commitSession() {
        guard let session else { return }
        self.session = nil
        let counted = session.seconds >= min(30, max(session.track.duration, 1) * 0.5)
        history.record(track: session.track, start: session.start, seconds: session.seconds,
                       skipped: !counted && !endedNaturally)
        endedNaturally = false
    }

    /// Called from the time observer: adds real listening time while playing.
    private func tickSession() {
        let now = Date()
        defer { lastTick = now }
        if isPlaying, now.timeIntervalSince(lastSessionSave) > 15 { saveSession() }
        guard isPlaying, session != nil, let last = lastTick else { return }
        session?.seconds += min(1, now.timeIntervalSince(last))
    }

    // MARK: Resume where you left off

    private struct SavedSession: Codable {
        var queue: [UUID]
        var unshuffled: [UUID]
        var currentID: UUID?
        var position: Double
        var shuffle: Bool
        var repeatMode: RepeatMode
    }

    private static let sessionFile: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vela", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("session.json")
    }()

    private var lastSessionSave = Date.distantPast
    /// Position to jump to once a restored song is ready.
    private var pendingSeek: Double?

    /// Remembers the queue, song, position, shuffle and repeat so Vela reopens where you left off.
    func saveSession() {
        lastSessionSave = Date()
        guard !queue.isEmpty else {
            try? FileManager.default.removeItem(at: Self.sessionFile)
            return
        }
        let saved = SavedSession(queue: queue.map(\.id), unshuffled: unshuffled.map(\.id), currentID: current?.id,
                                 position: currentTime, shuffle: shuffleOn, repeatMode: repeatMode)
        if let data = try? JSONEncoder().encode(saved) {
            try? data.write(to: Self.sessionFile, options: .atomic)
        }
    }

    /// Puts back the last session, paused at the same spot.
    private func restoreSession() {
        guard let data = try? Data(contentsOf: Self.sessionFile),
              let saved = try? JSONDecoder().decode(SavedSession.self, from: data) else { return }
        let restored = saved.queue.compactMap { library.track($0) }
        guard !restored.isEmpty else { return }
        queue = restored
        let original = saved.unshuffled.compactMap { library.track($0) }
        unshuffled = original.isEmpty ? restored : original
        shuffleOn = saved.shuffle
        repeatMode = saved.repeatMode
        let i = saved.currentID.flatMap { id in restored.firstIndex(where: { $0.id == id }) } ?? 0
        pendingSeek = saved.position > 1 ? saved.position : nil
        load(i, autoplay: false)
        currentTime = saved.position
        saveSession()
    }

    /// Exact playback position (for lyrics timing; `currentTime` only updates twice a second).
    var preciseTime: Double {
        let t = player.currentTime().seconds
        return t.isFinite ? t : currentTime
    }

    init(library: MusicLibrary, history: ListeningHistory) {
        self.library = library
        self.history = history
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        observePlayer()
        configureRemoteCommands()
        restoreSession()
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        for token in notificationTokens { NotificationCenter.default.removeObserver(token) }
    }

    // MARK: - Starting playback

    /// Plays `tracks` from `start`. `shuffled`: true = shuffle, false = in order, nil = keep the current shuffle setting.
    func play(_ tracks: [Track], startAt start: Int = 0, shuffled: Bool? = nil) {
        guard !tracks.isEmpty else { return }
        unshuffled = tracks
        if let shuffled { shuffleOn = shuffled }

        if shuffleOn {
            var rest = tracks
            // "Shuffle" button: random first song. Tapping a song with shuffle on: that song first.
            let firstIndex = shuffled == true ? Int.random(in: rest.indices) : min(max(start, 0), rest.count - 1)
            let first = rest.remove(at: firstIndex)
            queue = [first] + rest.shuffled()
            load(0, autoplay: true)
        } else {
            queue = tracks
            load(min(max(start, 0), tracks.count - 1), autoplay: true)
        }
    }

    func playNext(_ tracks: [Track]) {
        guard let i = index, let cur = current else { play(tracks); return }
        queue.insert(contentsOf: tracks, at: i + 1)
        let originalPosition = unshuffled.firstIndex(where: { $0.id == cur.id }) ?? (unshuffled.count - 1)
        unshuffled.insert(contentsOf: tracks, at: min(originalPosition + 1, unshuffled.count))
    }

    func addToQueue(_ tracks: [Track]) {
        guard index != nil else { play(tracks); return }
        queue.append(contentsOf: tracks)
        unshuffled.append(contentsOf: tracks)
    }

    // MARK: - Transport

    func togglePlayPause() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard let i = index else { return }
        if player.currentItem == nil {
            load(i, autoplay: true)
            return
        }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
    }

    func pause() {
        player.pause()
        saveSession()
    }

    func next() {
        advance(automatic: false)
    }

    func previous() {
        guard let i = index else { return }
        // Like every music app: first press restarts the song, second goes back.
        if currentTime > 3 {
            seek(to: 0)
        } else if i > 0 {
            load(i - 1, autoplay: true)
        } else if repeatMode == .all, !queue.isEmpty {
            load(queue.count - 1, autoplay: true)
        } else {
            seek(to: 0)
        }
    }

    func seek(to seconds: Double) {
        let target = max(0, seconds)
        currentTime = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async { self?.updateNowPlaying() }
        }
    }

    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        load(i, autoplay: true)
    }

    func toggleShuffle() {
        guard let i = index, queue.indices.contains(i) else {
            shuffleOn.toggle()
            return
        }
        let cur = queue[i]
        if shuffleOn {
            queue = unshuffled
            index = unshuffled.firstIndex(where: { $0.id == cur.id }) ?? 0
            shuffleOn = false
        } else {
            unshuffled = queue
            var rest = queue
            rest.remove(at: i)
            queue = [cur] + rest.shuffled()
            index = 0
            shuffleOn = true
        }
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
        saveSession()
    }

    // MARK: - Queue editing

    func removeUpcoming(at offsets: IndexSet) {
        guard let i = index else { return }
        let absolute = IndexSet(offsets.map { $0 + i + 1 })
        for position in absolute where queue.indices.contains(position) {
            let id = queue[position].id
            if let original = unshuffled.firstIndex(where: { $0.id == id }) { unshuffled.remove(at: original) }
        }
        queue.remove(atOffsets: absolute)
    }

    func moveUpcoming(from source: IndexSet, to destination: Int) {
        guard let i = index else { return }
        var upcoming = upNext
        upcoming.move(fromOffsets: source, toOffset: destination)
        queue = Array(queue[...i]) + upcoming
    }

    /// Called before tracks are deleted from the library.
    func remove(trackIDs ids: Set<UUID>) {
        guard !queue.isEmpty else { return }
        unshuffled.removeAll { ids.contains($0.id) }
        guard let i = index else {
            queue.removeAll { ids.contains($0.id) }
            return
        }
        let currentRemoved = current.map { ids.contains($0.id) } ?? false
        let survivorsBefore = queue[..<i].filter { !ids.contains($0.id) }.count
        let wasPlaying = isPlaying
        queue.removeAll { ids.contains($0.id) }

        if queue.isEmpty {
            stop()
        } else if currentRemoved {
            load(min(survivorsBefore, queue.count - 1), autoplay: wasPlaying)
        } else {
            index = survivorsBefore
        }
    }

    func stop() {
        commitSession()
        player.pause()
        player.replaceCurrentItem(with: nil)
        queue = []
        unshuffled = []
        index = nil
        currentTime = 0
        duration = 0
        status = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        saveSession()
    }

    // MARK: - Internals

    private func load(_ i: Int, autoplay: Bool) {
        guard queue.indices.contains(i) else { return }
        index = i
        let track = queue[i]
        beginSession(library.track(track.id) ?? track)
        let token = UUID()
        loadToken = token
        currentTime = 0
        duration = track.duration
        status = nil
        defer { saveSession() }

        if let videoID = track.remoteVideoID {
            // Already fetched and converted: play the cached file.
            if let cached = StreamCache.cached(videoID) {
                start(AVPlayerItem(url: cached), autoplay: autoplay, tap: true, cachedVideoID: videoID)
                return
            }
            // Watch handed over the stream its own player is using: play that directly.
            if let handed = streamOverrides[videoID] {
                let asset = YouTubeAudio.streamingAsset(handed.url, userAgent: handed.userAgent)
                start(AVPlayerItem(asset: asset), autoplay: autoplay, tap: false)
                return
            }
            // Otherwise look up a fresh stream (URLs expire), fetch/convert if needed, then play.
            player.replaceCurrentItem(with: nil)
            status = "Loading from YouTube…"
            updateNowPlaying()
            Task {
                do {
                    let info = try await YouTubeAudio.resolve(videoID)
                    switch info.source {
                    case .download(let url, let length):
                        let raw = try await YouTubeAudio.downloadAudio(url, length: length, userAgent: info.userAgent) { fraction in
                            DispatchQueue.main.async {
                                guard self.loadToken == token else { return }
                                self.status = "Loading from YouTube… \(Int(fraction * 100))%"
                            }
                        }
                        // YouTube's audio is fragmented MP4, which iOS won't play; rebuild it as a plain .m4a.
                        let playable = DashRemuxer.isFragmented(raw) ? try DashRemuxer.convert(raw) : raw
                        let file = try StreamCache.store(playable, for: videoID)
                        await MainActor.run {
                            guard self.loadToken == token else { return }   // user moved on meanwhile
                            self.status = nil
                            self.start(AVPlayerItem(url: file), autoplay: autoplay, tap: true, cachedVideoID: videoID)
                        }
                    case .progressive(let url), .hls(let url):
                        let isHLS: Bool
                        if case .hls = info.source { isHLS = true } else { isHLS = false }
                        await MainActor.run {
                            guard self.loadToken == token else { return }
                            self.status = nil
                            let asset = YouTubeAudio.streamingAsset(url, userAgent: info.userAgent)
                            self.start(AVPlayerItem(asset: asset), autoplay: autoplay, tap: !isHLS)
                        }
                    }
                } catch {
                    await MainActor.run {
                        guard self.loadToken == token else { return }
                        self.status = "Couldn't stream: \(error.localizedDescription)"
                    }
                }
            }
            return
        }

        start(AVPlayerItem(url: library.fileURL(for: track)), autoplay: autoplay, tap: true)
    }

    /// `cachedVideoID`: set when playing a cached stream file, so a broken file is thrown away.
    private func start(_ item: AVPlayerItem, autoplay: Bool, tap: Bool, cachedVideoID: String? = nil) {
        // Report playback failures instead of sitting silently.
        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            if item.status == .readyToPlay {
                // A restored session: jump to where it was left off.
                DispatchQueue.main.async {
                    guard let self, self.player.currentItem === item, let target = self.pendingSeek else { return }
                    self.pendingSeek = nil
                    self.seek(to: target)
                }
                return
            }
            guard item.status == .failed else { return }
            let message = item.error?.localizedDescription ?? "unknown error"
            DispatchQueue.main.async {
                guard let self, self.player.currentItem === item else { return }
                if let cachedVideoID { StreamCache.remove(cachedVideoID) }
                self.status = "Couldn't play: \(message)"
            }
        }
        player.replaceCurrentItem(with: item)
        if tap { attachSpectrumTap(to: item) }
        if autoplay {
            try? AVAudioSession.sharedInstance().setActive(true)
            player.play()
        }
        updateNowPlaying()
    }

    /// Feeds the item's audio to the visualizer. If it fails, the visualizer just idles.
    private func attachSpectrumTap(to item: AVPlayerItem) {
        let spectrum = self.spectrum
        Task {
            guard let audioTrack = try? await item.asset.loadTracks(withMediaType: .audio).first,
                  let mix = spectrum.makeAudioMix(for: audioTrack) else { return }
            await MainActor.run { item.audioMix = mix }
        }
    }

    private func advance(automatic: Bool) {
        guard let i = index else { return }
        // A song that reached its end was listened to, not skipped.
        if automatic { endedNaturally = true }
        if automatic && repeatMode == .one {
            // Each repeat counts as its own listen.
            if let track = current { beginSession(track) }
            seek(to: 0)
            player.play()
        } else if i + 1 < queue.count {
            load(i + 1, autoplay: true)
        } else if repeatMode != .off {
            load(0, autoplay: true)
        } else {
            // End of the queue: stop on the last song, rewound.
            if let track = current { beginSession(track) }
            player.pause()
            seek(to: 0)
        }
    }

    private func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            guard let self else { return }
            self.tickSession()
            if !self.isScrubbing {
                self.currentTime = time.seconds.isFinite ? time.seconds : 0
            }
            // Trust the decoder's duration over the tag once it's known.
            if let real = self.player.currentItem?.duration.seconds, real.isFinite, real > 0, abs(real - self.duration) > 0.5 {
                self.duration = real
                self.updateNowPlaying()
            }
        }

        statusObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let playing = player.timeControlStatus != .paused
            DispatchQueue.main.async {
                guard let self, self.isPlaying != playing else { return }
                self.isPlaying = playing
                self.updateNowPlaying()
            }
        }

        let center = NotificationCenter.default
        notificationTokens.append(center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            guard let self, let item = note.object as? AVPlayerItem, item === self.player.currentItem else { return }
            self.advance(automatic: true)
        })
        notificationTokens.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            // Resume after a phone call / Siri if iOS says we should.
            guard let self,
                  let info = note.userInfo,
                  let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: rawType) == .ended,
                  let rawOptions = info[AVAudioSessionInterruptionOptionKey] as? UInt,
                  AVAudioSession.InterruptionOptions(rawValue: rawOptions).contains(.shouldResume)
            else { return }
            self.play()
        })
    }

    private func configureRemoteCommands() {
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.addTarget { [weak self] _ in
            self?.play()
            return .success
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            self?.pause()
            return .success
        }
        commands.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.togglePlayPause()
            return .success
        }
        commands.nextTrackCommand.addTarget { [weak self] _ in
            self?.next()
            return .success
        }
        commands.previousTrackCommand.addTarget { [weak self] _ in
            self?.previous()
            return .success
        }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.seek(to: event.positionTime)
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let track = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let image = library.artwork(for: track) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
