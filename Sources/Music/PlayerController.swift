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
    /// Phone taps in time with the bass (toggle in Now Playing).
    let beatHaptics = BeatHaptics()

    func setBeatHaptics(_ on: Bool) {
        setHapticMode(on ? .beat : .off)
    }

    /// Off, taps on the beat, or the haptic visualizer (the whole song).
    func setHapticMode(_ mode: HapticMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: HapticMode.key)
        UserDefaults.standard.set(mode != .off, forKey: "beatHaptics")
        beatHaptics.setMode(mode, player: self)
    }

    var current: Track? {
        guard let i = index, queue.indices.contains(i) else { return nil }
        // Prefer the library's copy so renames and likes show up immediately.
        return library.track(queue[i].id) ?? queue[i]
    }

    var upNext: [Track] {
        guard let i = index, i + 1 < queue.count else { return [] }
        return Array(queue[(i + 1)...])
    }

    /// Playback speed, 0.75–1.25 (1 = normal). Kept between launches.
    @Published private(set) var speed: Double = min(1.25, max(0.75, UserDefaults.standard.object(forKey: "playbackSpeed") as? Double ?? 1))
    /// Keep the original pitch when the speed changes (off: slowed / nightcore sound).
    @Published private(set) var keepPitch: Bool = UserDefaults.standard.bool(forKey: "speedKeepsPitch")
    /// Reverb, 0 (off) to 1 (a big hall). Kept between launches.
    @Published private(set) var reverb: Double = min(1, max(0, UserDefaults.standard.double(forKey: "playbackReverb")))
    /// Bass boost level: 0 off, 1 light, 2 medium, 3 heavy. Kept between launches.
    @Published private(set) var bassBoost: Int = min(3, max(0, UserDefaults.standard.integer(forKey: "bassBoost")))

    private let library: MusicLibrary
    /// The player for the current song. Swapped for a fresh one at each crossfade.
    private var player = AVPlayer()
    /// The previous song's player while it fades out during a crossfade.
    private var fadingOut: AVPlayer?
    private var crossfading = false
    /// Next song's item, prepared a few seconds early so it starts without a gap.
    private var preloaded: (index: Int, trackID: UUID, item: AVPlayerItem)?
    /// Each item's audio tap (equalizer state and levelling gain).
    private var tapHandles: [ObjectIdentifier: AudioTapHandle] = [:]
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

    /// Songs heard this session, newest first (the queue's History section).
    @Published private(set) var recentlyPlayed: [Track] = []

    private func beginSession(_ track: Track) {
        if let previous = session, previous.track.id != track.id, previous.seconds >= 5 {
            recentlyPlayed.removeAll { $0.id == previous.track.id }
            recentlyPlayed.insert(previous.track, at: 0)
            if recentlyPlayed.count > 50 { recentlyPlayed.removeLast(recentlyPlayed.count - 50) }
        }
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
        applyEqualizer()
        player.defaultRate = Float(speed)
        // Just after the first frame, so opening Vela isn't held up preparing the last song.
        DispatchQueue.main.async { [weak self] in self?.restoreSession() }
        beatHaptics.setMode(HapticMode.saved, player: self)
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        for token in notificationTokens { NotificationCenter.default.removeObserver(token) }
    }

    // MARK: - Starting playback

    /// Plays `tracks` from `start`. `shuffled`: true = shuffle, false = in order, nil = keep the current shuffle setting.
    func play(_ tracks: [Track], startAt start: Int = 0, shuffled: Bool? = nil) {
        guard !tracks.isEmpty else { return }
        finishFadeOut()
        unshuffled = tracks
        if let shuffled { shuffleOn = shuffled }

        if shuffleOn {
            // "Shuffle" button: Smart Shuffle picks the first song too. Tapping a song with shuffle on: that song first.
            let tapped: Track? = shuffled == true ? nil : tracks[min(max(start, 0), tracks.count - 1)]
            queue = SmartShuffle.order(tracks, history: history, first: tapped)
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

    // MARK: - Sleep timer

    enum SleepTimer: Equatable {
        case off
        case minutes(Int)
        case endOfSong
    }

    @Published private(set) var sleepTimer: SleepTimer = .off
    @Published private(set) var sleepEnd: Date?

    func setSleepTimer(_ timer: SleepTimer) {
        sleepTimer = timer
        if case .minutes(let minutes) = timer {
            sleepEnd = Date().addingTimeInterval(Double(minutes) * 60)
        } else {
            sleepEnd = nil
        }
    }

    /// Checked twice a second while playing.
    private func checkSleepTimer() {
        guard let end = sleepEnd, Date() >= end else { return }
        setSleepTimer(.off)
        fadeOutAndPause()
    }

    /// Lowers the volume over a few seconds, then pauses (and restores the volume for next time).
    private func fadeOutAndPause(seconds: Double = 4) {
        let target = player
        Task { @MainActor in
            let steps = 20
            let start = target.volume
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: UInt64(seconds / Double(steps) * 1_000_000_000))
                target.volume = start * Float(steps - step) / Float(steps)
            }
            self.pause()
            target.volume = start
        }
    }

    // MARK: - Transport

    // MARK: - Speed

    func setSpeed(_ value: Double) {
        let clamped = min(1.25, max(0.75, (value * 100).rounded() / 100))
        guard clamped != speed else { return }
        speed = clamped
        UserDefaults.standard.set(clamped, forKey: "playbackSpeed")
        applySpeed()
    }

    func setKeepPitch(_ on: Bool) {
        keepPitch = on
        UserDefaults.standard.set(on, forKey: "speedKeepsPitch")
        applySpeed()
    }

    func setReverb(_ value: Double) {
        let clamped = min(1, max(0, (value * 100).rounded() / 100))
        guard clamped != reverb else { return }
        reverb = clamped
        UserDefaults.standard.set(clamped, forKey: "playbackReverb")
        spectrum.setReverb(Float(clamped))
    }

    func setBassBoost(_ level: Int) {
        let clamped = min(3, max(0, level))
        guard clamped != bassBoost else { return }
        bassBoost = clamped
        UserDefaults.standard.set(clamped, forKey: "bassBoost")
        spectrum.setBassBoost(clamped)
    }

    /// Slowed / nightcore: the pitch follows the speed, like a record. Otherwise it stays put.
    private func preparePitch(_ item: AVPlayerItem) {
        item.audioTimePitchAlgorithm = keepPitch ? .spectral : .varispeed
    }

    private func applySpeed() {
        player.defaultRate = Float(speed)
        if let item = player.currentItem { preparePitch(item) }
        if let item = preloaded?.item { preparePitch(item) }
        if isPlaying { player.rate = Float(speed) }
        updateNowPlaying()
        WidgetBridge.shared.update(player: self, library: library)
    }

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
        finishFadeOut()
        saveSession()
    }

    func next() {
        finishFadeOut()
        advance(automatic: false)
    }

    func previous() {
        guard let i = index else { return }
        finishFadeOut()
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

    /// Plays a song from History again, right now, then carries on with the queue.
    func replay(_ track: Track) {
        guard let i = index else { play([track]); return }
        playNext([track])
        jump(to: i + 1)
    }

    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        finishFadeOut()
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
            // Keep the current song playing; Smart Shuffle orders the rest after it.
            var others = queue
            others.remove(at: i)
            queue = [cur] + SmartShuffle.order(others, history: history)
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
        finishFadeOut()
        preloaded = nil
        MoodTheme.hue = nil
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
        // Mood colours follow the song's visualizer colour.
        MoodTheme.hue = VisualizerPalette(seed: ArtSeed.of(track.id)).hue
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
                        Diagnostics.log("Couldn't stream \u{201C}\(track.title)\u{201D}: \(error.localizedDescription)", area: "Listen")
                    }
                }
            }
            return
        }

        if let ready = preloaded, ready.index == i, ready.trackID == track.id {
            preloaded = nil
            start(ready.item, autoplay: autoplay, tap: false)
        } else {
            preloaded = nil
            start(AVPlayerItem(url: library.fileURL(for: track)), autoplay: autoplay, tap: true)
        }
    }

    /// `cachedVideoID`: set when playing a cached stream file, so a broken file is thrown away.
    private func start(_ item: AVPlayerItem, autoplay: Bool, tap: Bool, cachedVideoID: String? = nil) {
        preparePitch(item)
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
                Diagnostics.log("Couldn't play: \(message)", area: "Listen")
            }
        }
        player.replaceCurrentItem(with: item)
        if let track = current {
            if tap {
                attachSpectrumTap(to: item, track: track, makeCurrent: true)
            } else if let handle = tapHandles[ObjectIdentifier(item)] {
                spectrum.makePrimary(handle)
            }
            ensureLevelMeasured(track, item: item)
            library.analyseSoon(track.id)
        }
        pruneTapHandles()
        if autoplay {
            try? AVAudioSession.sharedInstance().setActive(true)
            player.play()
        }
        updateNowPlaying()
    }

    /// Routes the item's audio through the tap: equalizer, volume levelling, and the visualizer feed.
    /// If it fails, the song still plays (without those).
    private func attachSpectrumTap(to item: AVPlayerItem, track: Track, makeCurrent: Bool) {
        let spectrum = self.spectrum
        let gain = levelGain(for: track)
        Task {
            guard let audioTrack = try? await item.asset.loadTracks(withMediaType: .audio).first,
                  let made = spectrum.makeAudioMix(for: audioTrack, gain: gain) else { return }
            await MainActor.run {
                item.audioMix = made.mix
                self.tapHandles[ObjectIdentifier(item)] = made.handle
                if makeCurrent || self.player.currentItem === item { spectrum.makePrimary(made.handle) }
            }
        }
    }

    private func pruneTapHandles() {
        var keep = Set<ObjectIdentifier>()
        if let item = player.currentItem { keep.insert(ObjectIdentifier(item)) }
        if let item = fadingOut?.currentItem { keep.insert(ObjectIdentifier(item)) }
        if let item = preloaded?.item { keep.insert(ObjectIdentifier(item)) }
        tapHandles = tapHandles.filter { keep.contains($0.key) }
    }

    // MARK: - Volume levelling and equalizer

    static var levelingEnabled: Bool { UserDefaults.standard.object(forKey: "volumeLeveling") as? Bool ?? true }

    private func levelGain(for track: Track) -> Float {
        guard Self.levelingEnabled, let db = (library.track(track.id) ?? track).levelGainDB else { return 1 }
        return Float(pow(10, db / 20))
    }

    /// Measures a song's loudness the first time it plays, then applies the gain.
    private func ensureLevelMeasured(_ track: Track, item: AVPlayerItem) {
        let latest = library.track(track.id) ?? track
        guard Self.levelingEnabled, latest.levelGainDB == nil, !latest.isStream else { return }
        let url = library.fileURL(for: latest)
        Task.detached(priority: .utility) { [weak self] in
            guard let db = await Loudness.measureGainDB(url) else { return }
            await MainActor.run {
                guard let self else { return }
                self.library.setLevelGain(db, for: latest.id)
                self.tapHandles[ObjectIdentifier(item)]?.gain = Float(pow(10, db / 20))
            }
        }
    }

    /// Call after the levelling switch changes.
    func applyLevelingSetting() {
        for (key, handle) in tapHandles {
            let item = [player.currentItem, fadingOut?.currentItem, preloaded?.item].compactMap { $0 }.first { ObjectIdentifier($0) == key }
            guard item != nil else { continue }
            if let track = current, item === player.currentItem {
                handle.gain = levelGain(for: track)
            } else if !Self.levelingEnabled {
                handle.gain = 1
            }
        }
    }

    /// Reads the saved equalizer settings and applies them.
    func applyEqualizer() {
        let defaults = UserDefaults.standard
        let gains = (defaults.string(forKey: "eqGains") ?? "0,0,0,0,0")
            .split(separator: ",").map { Float($0) ?? 0 }
        spectrum.setEqualizer(enabled: defaults.bool(forKey: "eqEnabled"), gains: gains)
    }

    // MARK: - Crossfade and gapless

    static var crossfadeSeconds: Double { Double(UserDefaults.standard.integer(forKey: "crossfadeSeconds")) }

    /// The song that would play next on its own, if any.
    private var naturalNextIndex: Int? {
        guard let i = index, repeatMode != .one, sleepTimer != .endOfSong else { return nil }
        if i + 1 < queue.count { return i + 1 }
        return repeatMode == .all && !queue.isEmpty ? 0 : nil
    }

    /// Called twice a second while playing: pre-load the next song, or start the crossfade into it.
    private func checkTransition() {
        guard isPlaying, !crossfading, duration > 0, let next = naturalNextIndex, queue.indices.contains(next) else { return }
        let nextTrack = queue[next]
        guard !nextTrack.isStream else { return }   // streams need fetching first
        let remaining = duration - currentTime
        let fade = Self.crossfadeSeconds

        if fade > 0 {
            if remaining <= fade && remaining > 0.3 { startCrossfade(to: next, seconds: min(fade, remaining)) }
        } else if remaining <= 8, preloaded?.index != next {
            let item = AVPlayerItem(url: library.fileURL(for: nextTrack))
            item.preferredForwardBufferDuration = 2
            preparePitch(item)
            preloaded = (next, nextTrack.id, item)
            attachSpectrumTap(to: item, track: nextTrack, makeCurrent: false)
        }
    }

    /// The next song starts on a fresh player while the current one fades out.
    private func startCrossfade(to next: Int, seconds: Double) {
        crossfading = true
        let outgoing = player
        let incoming = AVPlayer()
        incoming.volume = 0
        incoming.defaultRate = Float(speed)

        detachObservers(from: outgoing)
        player = incoming
        attachObservers(to: incoming)
        fadingOut = outgoing

        endedNaturally = true
        load(next, autoplay: true)

        Task { @MainActor [weak self] in
            let steps = max(10, Int(seconds * 20))
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: UInt64(seconds / Double(steps) * 1_000_000_000))
                let progress = Float(step) / Float(steps)
                incoming.volume = progress
                if self?.fadingOut === outgoing { outgoing.volume = 1 - progress }
            }
            guard let self else { return }
            if self.fadingOut === outgoing { self.finishFadeOut() }
            self.crossfading = false
        }
    }

    /// Stops the fading-out player right away (end of a crossfade, or the user paused / skipped).
    private func finishFadeOut() {
        guard let outgoing = fadingOut else { return }
        fadingOut = nil
        outgoing.pause()
        outgoing.replaceCurrentItem(with: nil)
        player.volume = 1
        pruneTapHandles()
    }

    private func advance(automatic: Bool) {
        guard let i = index else { return }
        // A song that reached its end was listened to, not skipped.
        if automatic { endedNaturally = true }
        // Sleep timer set to "end of this song": stop here.
        if automatic && sleepTimer == .endOfSong {
            setSleepTimer(.off)
            if let track = current { beginSession(track) }
            player.pause()
            seek(to: 0)
            return
        }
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
        attachObservers(to: player)
        observeNotifications()
    }

    private func detachObservers(from target: AVPlayer) {
        if let timeObserver { target.removeTimeObserver(timeObserver) }
        timeObserver = nil
        statusObservation = nil
    }

    private func attachObservers(to target: AVPlayer) {
        timeObserver = target.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            guard let self else { return }
            self.tickSession()
            if self.isPlaying {
                self.checkSleepTimer()
                self.checkTransition()
            }
            if !self.isScrubbing {
                self.currentTime = time.seconds.isFinite ? time.seconds : 0
            }
            // Trust the decoder's duration over the tag once it's known.
            if let real = self.player.currentItem?.duration.seconds, real.isFinite, real > 0, abs(real - self.duration) > 0.5 {
                self.duration = real
                self.updateNowPlaying()
            }
        }

        statusObservation = target.observe(\.timeControlStatus, options: [.new]) { [weak self] observed, _ in
            let playing = observed.timeControlStatus != .paused
            DispatchQueue.main.async {
                guard let self, self.player === observed, self.isPlaying != playing else { return }
                self.isPlaying = playing
                self.updateNowPlaying()
            }
        }
    }

    private func observeNotifications() {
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
        WidgetBridge.shared.update(player: self, library: library)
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
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? speed : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: speed,
        ]
        if let image = library.artwork(for: track) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
