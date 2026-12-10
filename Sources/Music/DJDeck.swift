import AVFoundation
import SwiftUI

// DJ Deck: play two songs at once and blend them with a crossfader. Each deck has its own tempo
// (pitch stays put), Sync matches one deck's tempo to the other using the BPM Vela already
// detected and lines their beats up, and Auto-Fade glides across over 16 beats.
// Runs on its own audio engine; the normal player pauses while the deck is open.

final class DJDeck: ObservableObject {
    @Published private(set) var track: Track?
    @Published private(set) var isPlaying = false
    /// Playback rate (tempo); 1 = original.
    @Published private(set) var rate: Double = 1
    @Published private(set) var duration: Double = 0

    let node = AVAudioPlayerNode()
    let timePitch = AVAudioUnitTimePitch()
    /// The deck's own fader (the crossfader sets its volume).
    let output = AVAudioMixerNode()
    private var file: AVAudioFile?
    private var sampleRate: Double = 44_100
    /// Where the current segment started, in source frames.
    private var startFrame: AVAudioFramePosition = 0
    private var pausedAt: Double = 0
    /// Bumped on every reschedule so stale "finished" callbacks are ignored.
    private var generation = 0
    private weak var engine: AVAudioEngine?

    var bpm: Double? { track?.analysis?.bpm }
    var effectiveBPM: Double? { bpm.map { $0 * rate } }
    var beatOffset: Double { track?.analysis?.beatOffset ?? 0 }

    func attach(to engine: AVAudioEngine, mixer: AVAudioMixerNode, bus: AVAudioNodeBus) {
        self.engine = engine
        engine.attach(node)
        engine.attach(timePitch)
        engine.attach(output)
        engine.connect(timePitch, to: output, fromBus: 0, toBus: 0, format: nil)
        engine.connect(output, to: mixer, fromBus: 0, toBus: bus, format: nil)
    }

    func load(_ track: Track, url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        stopNode()
        self.file = file
        self.track = track
        sampleRate = file.processingFormat.sampleRate
        duration = Double(file.length) / sampleRate
        if let engine {
            // Each song can have its own sample rate: rewire this deck for it (the deck mixer converts).
            engine.disconnectNodeOutput(node)
            engine.disconnectNodeOutput(timePitch)
            engine.connect(node, to: timePitch, fromBus: 0, toBus: 0, format: file.processingFormat)
            engine.connect(timePitch, to: output, fromBus: 0, toBus: 0, format: file.processingFormat)
        }
        pausedAt = 0
        setRate(1)
    }

    /// Seconds into the song.
    var position: Double {
        guard isPlaying, let nodeTime = node.lastRenderTime, let playerTime = node.playerTime(forNodeTime: nodeTime) else { return pausedAt }
        return min(duration, Double(startFrame + playerTime.sampleTime) / sampleRate)
    }

    func play() {
        guard file != nil, engine?.isRunning == true else { return }
        if !isPlaying {
            schedule(from: pausedAt)
            node.play()
            isPlaying = true
        }
    }

    func pause() {
        guard isPlaying else { return }
        pausedAt = position
        stopNode()
    }

    func seek(to seconds: Double) {
        let target = max(0, min(duration - 0.05, seconds))
        let wasPlaying = isPlaying
        stopNode()
        pausedAt = target
        if wasPlaying { play() }
    }

    func setRate(_ value: Double) {
        rate = max(0.5, min(2, value))
        timePitch.rate = Float(rate)
    }

    func unload() {
        stopNode()
        file = nil
        track = nil
        duration = 0
        pausedAt = 0
    }

    private func stopNode() {
        generation += 1
        node.stop()
        isPlaying = false
    }

    private func schedule(from seconds: Double) {
        guard let file else { return }
        let start = AVAudioFramePosition(seconds * sampleRate)
        guard start < file.length else { return }
        startFrame = start
        generation += 1
        let token = generation
        node.scheduleSegment(file, startingFrame: start, frameCount: AVAudioFrameCount(file.length - start), at: nil,
                             completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                self.isPlaying = false
                self.pausedAt = 0
            }
        }
    }
}

final class DJMixer: ObservableObject {
    let a = DJDeck()
    let b = DJDeck()
    /// 0 = only deck A, 1 = only deck B.
    @Published var crossfade: Double = 0 { didSet { applyVolumes() } }
    @Published private(set) var fading = false
    @Published var problem: String?

    private let engine = AVAudioEngine()
    private let mixer = AVAudioMixerNode()
    private var fadeTask: Task<Void, Never>?
    private var configObserver: NSObjectProtocol?

    init() {
        engine.attach(mixer)
        engine.connect(mixer, to: engine.mainMixerNode, format: nil)
        a.attach(to: engine, mixer: mixer, bus: 0)
        b.attach(to: engine, mixer: mixer, bus: 1)
        applyVolumes()
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            // Headphones in or out: the engine stops; start it again (decks stay paused).
            self?.a.pause()
            self?.b.pause()
            try? self?.engine.start()
        }
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        engine.stop()
    }

    func start() {
        guard !engine.isRunning else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            engine.prepare()
            try engine.start()
        } catch {
            problem = "Couldn't start the audio: \(error.localizedDescription)"
        }
    }

    func stop() {
        fadeTask?.cancel()
        a.unload()
        b.unload()
        engine.stop()
    }

    /// Equal-power curve, so the middle isn't quieter than either end.
    private func applyVolumes() {
        a.output.outputVolume = Float(cos(crossfade * .pi / 2))
        b.output.outputVolume = Float(sin(crossfade * .pi / 2))
    }

    func deck(_ side: DeckSide) -> DJDeck { side == .a ? a : b }

    // MARK: Sync

    /// Sets `side`'s tempo to match the other deck (choosing half or double time when that's
    /// closer), then lines its beats up with the other deck's.
    func sync(_ side: DeckSide) {
        let me = deck(side), other = deck(side.other)
        guard let mine = me.bpm, let target = other.effectiveBPM else { return }
        let ratios = [1.0, 2.0, 0.5].map { target * $0 / mine }
        let best = ratios.min { abs($0 - 1) < abs($1 - 1) } ?? 1
        me.setRate(best)
        alignBeats(side)
    }

    /// Moves `side` to the nearest spot where its beat falls with the other deck's beat.
    func alignBeats(_ side: DeckSide) {
        let me = deck(side), other = deck(side.other)
        guard let myBPM = me.bpm, let otherBPM = other.bpm, other.isPlaying else { return }
        let otherPeriod = 60 / otherBPM
        let myPeriod = 60 / myBPM
        let otherBeats = (other.position - other.beatOffset) / otherPeriod
        let phase = otherBeats - floor(otherBeats)
        let myBeats = (me.position - me.beatOffset) / myPeriod
        var target = me.beatOffset + (floor(myBeats) + phase) * myPeriod
        if target < me.position - myPeriod / 2 { target += myPeriod }
        // A little lead for the time it takes to start the deck again.
        me.seek(to: target + 0.02 * me.rate)
    }

    /// Glides the crossfader to the other side over 16 beats (or 8 seconds without a tempo).
    func autoFade() {
        fadeTask?.cancel()
        let from = crossfade
        let to: Double = crossfade < 0.5 ? 1 : 0
        let incoming = to == 1 ? b : a
        incoming.play()
        let bpm = (to == 1 ? a : b).effectiveBPM ?? incoming.effectiveBPM
        let seconds = bpm.map { 16 * 60 / $0 } ?? 8
        fading = true
        fadeTask = Task { @MainActor in
            let steps = max(1, Int(seconds * 30))
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: UInt64(seconds / Double(steps) * 1_000_000_000))
                if Task.isCancelled { break }
                let t = Double(step) / Double(steps)
                crossfade = from + (to - from) * t
            }
            if !Task.isCancelled {
                // The deck that faded out stops, ready for the next song.
                (to == 1 ? a : b).pause()
            }
            fading = false
        }
    }

    func cancelFade() {
        fadeTask?.cancel()
        fading = false
    }
}

enum DeckSide: Identifiable {
    case a, b
    var id: Self { self }
    var other: DeckSide { self == .a ? .b : .a }
    var letter: String { self == .a ? "A" : "B" }
    var colour: Color { self == .a ? .cyan : .pink }
}

// MARK: - Screen

struct DJDeckView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: PlayerController
    @Environment(\.dismiss) private var dismiss
    @StateObject private var mixer = DJMixer()
    /// Loaded into deck A when the screen opens (the song that was playing).
    var startWith: Track?
    var startAt: Double = 0

    @State private var picking: DeckSide?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    DeckCard(deck: mixer.a, side: .a, mixer: mixer, pick: { picking = .a })
                    crossfader
                    DeckCard(deck: mixer.b, side: .b, mixer: mixer, pick: { picking = .b })
                    if let problem = mixer.problem {
                        Text(problem).font(.footnote).foregroundStyle(.red)
                    }
                    Text("Sync matches a deck's tempo to the other one (pitch stays the same) and lines up the beats. Tempo comes from Vela's song analysis, so songs not analysed yet can't sync.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                }
                .padding(16)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("DJ Deck")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { mixer.stop(); dismiss() }
                }
            }
            .sheet(item: $picking) { side in
                DeckSongPicker(other: mixer.deck(side.other).track) { track in
                    load(track, into: side)
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(.listenAccent)
        .onAppear {
            player.pause()
            mixer.start()
            if let startWith, mixer.a.track == nil {
                load(startWith, into: .a)
                mixer.a.seek(to: startAt)
            }
        }
        .onDisappear { mixer.stop() }
    }

    private func load(_ track: Track, into side: DeckSide) {
        do {
            try mixer.deck(side).load(track, url: library.fileURL(for: track))
            mixer.problem = nil
        } catch {
            mixer.problem = "Couldn't open \u{201C}\(track.title)\u{201D}: \(error.localizedDescription)"
        }
    }

    private var crossfader: some View {
        VStack(spacing: 10) {
            HStack {
                Text("A").font(.headline).foregroundStyle(DeckSide.a.colour)
                Slider(value: Binding(get: { mixer.crossfade }, set: { value in
                    mixer.cancelFade()
                    // A click as it passes the middle.
                    if (mixer.crossfade - 0.5) * (value - 0.5) < 0 { Haptics.tap() }
                    mixer.crossfade = value
                }), in: 0...1)
                Text("B").font(.headline).foregroundStyle(DeckSide.b.colour)
            }
            HStack {
                Button {
                    mixer.crossfade = 0.5
                    Haptics.tap()
                } label: {
                    Label("Centre", systemImage: "arrow.left.and.right")
                }
                .buttonStyle(.bordered)
                Spacer()
                Button {
                    Haptics.tap()
                    mixer.fading ? mixer.cancelFade() : mixer.autoFade()
                } label: {
                    Label(mixer.fading ? "Stop Fade" : "Auto-Fade to \(mixer.crossfade < 0.5 ? "B" : "A")",
                          systemImage: mixer.fading ? "stop.fill" : "wand.and.stars")
                }
                .buttonStyle(.borderedProminent)
                .disabled(mixer.a.track == nil || mixer.b.track == nil)
            }
            if let a = mixer.a.track?.analysis, let b = mixer.b.track?.analysis {
                HStack(spacing: 14) {
                    Label(MusicalKey.compatible(a.key, b.key) ? "Keys blend well" : "Keys may clash",
                          systemImage: MusicalKey.compatible(a.key, b.key) ? "checkmark.seal.fill" : "exclamationmark.triangle")
                        .foregroundStyle(MusicalKey.compatible(a.key, b.key) ? Color.green : Color.orange)
                    Label(MusicalKey.tempoCompatible(a.bpm, b.bpm) ? "Tempos close" : "Tempos far apart",
                          systemImage: "metronome")
                        .foregroundStyle(.secondary)
                }
                .font(.caption.weight(.semibold))
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.06)))
    }
}

private struct DeckCard: View {
    @ObservedObject var deck: DJDeck
    let side: DeckSide
    @ObservedObject var mixer: DJMixer
    let pick: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text(side.letter)
                    .font(.title2.weight(.black))
                    .foregroundStyle(side.colour)
                    .frame(width: 26)
                if let track = deck.track {
                    ArtworkView(track: track, size: 54, corner: 10, allowLive: false)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).font(.headline).lineLimit(1)
                        Text(track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        Text(tempoLine).font(.caption.monospacedDigit()).foregroundStyle(side.colour)
                    }
                } else {
                    Text("No song loaded").foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(action: pick) {
                    Image(systemName: deck.track == nil ? "plus.circle.fill" : "arrow.triangle.2.circlepath")
                        .font(.title2)
                }
                .accessibilityLabel(deck.track == nil ? "Load a song" : "Change song")
            }

            if deck.track != nil {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    progress
                }

                HStack(spacing: 10) {
                    Button {
                        Haptics.tap()
                        deck.seek(to: 0)
                    } label: {
                        Image(systemName: "backward.end.fill").frame(width: 40, height: 36)
                    }
                    .buttonStyle(.bordered)
                    Button {
                        Haptics.tap()
                        deck.isPlaying ? deck.pause() : deck.play()
                    } label: {
                        Image(systemName: deck.isPlaying ? "pause.fill" : "play.fill").frame(width: 56, height: 36)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(side.colour)
                    Button {
                        Haptics.tap()
                        mixer.sync(side)
                    } label: {
                        Text("Sync").font(.subheadline.weight(.bold)).frame(height: 36)
                    }
                    .buttonStyle(.bordered)
                    .disabled(deck.bpm == nil || mixer.deck(side.other).bpm == nil)
                    Spacer()
                    Menu {
                        Button("Line Up Beats") { mixer.alignBeats(side) }
                        Button("Back 4 Beats") { nudge(-4) }
                        Button("Forward 4 Beats") { nudge(4) }
                        Button("Original Tempo") { deck.setRate(1) }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.title3)
                    }
                }

                HStack {
                    Image(systemName: "tortoise.fill").font(.caption).foregroundStyle(.secondary)
                    Slider(value: Binding(get: { deck.rate }, set: { deck.setRate($0) }), in: 0.8...1.2)
                    Image(systemName: "hare.fill").font(.caption).foregroundStyle(.secondary)
                    Text(String(format: "%+.1f%%", (deck.rate - 1) * 100))
                        .font(.caption.monospacedDigit())
                        .frame(width: 52, alignment: .trailing)
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 18)
                .fill(side.colour.opacity(volumeGlow))
                .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.05)))
        )
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(side.colour.opacity(deck.isPlaying ? 0.6 : 0.15), lineWidth: 1))
    }

    /// The deck you can hear glows brighter.
    private var volumeGlow: Double {
        let level = side == .a ? cos(mixer.crossfade * .pi / 2) : sin(mixer.crossfade * .pi / 2)
        return 0.04 + 0.12 * level
    }

    private var tempoLine: String {
        guard let analysis = deck.track?.analysis else { return "Tempo not analysed yet" }
        let key = MusicalKey.shortName(analysis.key) + " \u{00B7} " + MusicalKey.camelotName(analysis.key)
        if abs(deck.rate - 1) < 0.001 { return "\(Int(analysis.bpm.rounded())) BPM \u{00B7} \(key)" }
        return "\(Int(analysis.bpm.rounded())) \u{2192} \(Int((analysis.bpm * deck.rate).rounded())) BPM \u{00B7} \(key)"
    }

    private var progress: some View {
        let position = deck.position
        let fraction = deck.duration > 0 ? position / deck.duration : 0
        return VStack(spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(side.colour).frame(width: max(4, geo.size.width * fraction))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                    let x = max(0, min(geo.size.width, value.location.x))
                    deck.seek(to: Double(x / geo.size.width) * deck.duration)
                })
            }
            .frame(height: 8)
            HStack {
                Text(Self.time(position))
                Spacer()
                Text("-" + Self.time(max(0, deck.duration - position)))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private func nudge(_ beats: Double) {
        let period = deck.bpm.map { 60 / $0 } ?? 0.5
        deck.seek(to: deck.position + beats * period)
    }

    private static func time(_ seconds: Double) -> String {
        let s = Int(seconds)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Picks a song for a deck; songs that would mix well with the other deck come first.
private struct DeckSongPicker: View {
    @EnvironmentObject private var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    let other: Track?
    let choose: (Track) -> Void
    @State private var search = ""
    @State private var goodMatchesOnly = false

    private var candidates: [Track] {
        var list = library.tracks.filter { !$0.isStream }
        if !search.isEmpty {
            let q = search.lowercased()
            list = list.filter { $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q) }
        }
        if goodMatchesOnly, let target = other?.analysis {
            list = list.filter { track in
                guard let a = track.analysis else { return false }
                return MusicalKey.tempoCompatible(a.bpm, target.bpm)
            }
        }
        return list.sorted { score($0) > score($1) || (score($0) == score($1) && $0.title < $1.title) }
    }

    /// Matching tempo and key first, when there's another song to match.
    private func score(_ track: Track) -> Int {
        guard let target = other?.analysis, let a = track.analysis, track.id != other?.id else { return 0 }
        return (MusicalKey.tempoCompatible(a.bpm, target.bpm) ? 2 : 0) + (MusicalKey.compatible(a.key, target.key) ? 1 : 0)
    }

    var body: some View {
        NavigationStack {
            List {
                if other?.analysis != nil {
                    Toggle("Only Tempos That Mix", isOn: $goodMatchesOnly)
                }
                ForEach(candidates) { track in
                    Button {
                        choose(track)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(track: track, size: 42, allowLive: false)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title).lineLimit(1)
                                Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if let a = track.analysis {
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("\(Int(a.bpm.rounded())) BPM").font(.caption.monospacedDigit())
                                    Text(MusicalKey.camelotName(a.key)).font(.caption2).foregroundStyle(.secondary)
                                }
                                if score(track) == 3 {
                                    Image(systemName: "sparkles").foregroundStyle(.yellow)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .searchable(text: $search, prompt: "Songs or artists")
            .navigationTitle("Choose a Song")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}
