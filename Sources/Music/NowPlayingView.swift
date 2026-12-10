import SwiftUI

/// Full-screen player: artwork (or the queue), scrubber, transport, shuffle/repeat, AirPlay.
struct NowPlayingView: View {
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    @AppStorage("artMode") private var artMode: ArtMode = .visualizer
    @AppStorage("visualizerStyle") private var visualizerStyle: VisualizerStyle = .sphere
    @State private var showQueue = false
    @State private var showLyrics = false
    @State private var addTarget: TrackSelection?
    @State private var editTarget: TrackSelection?
    @State private var artistTarget: ArtistRef?
    @State private var infoTarget: Track?
    @State private var showEqualizer = false
    @State private var showShuffleSettings = false
    @State private var tagTarget: TrackSelection?
    @State private var showSpeed = false
    /// Swipeable pages (cover, lyrics, sound, up next); off brings back the single-screen layout.
    @AppStorage("nowPlayingPages") private var pagesOn = true
    @State private var page: NowPlayingPage = .cover
    @AppStorage("beatHaptics") private var beatHaptics = false
    @AppStorage("orbEnabled") private var orbEnabled = true
    @AppStorage("orbNowPlaying") private var orbNowPlaying = true
    private var showNowPlayingOrb: Bool { orbEnabled && orbNowPlaying }

    /// The header badge: the speed with R / B for reverb and bass, or just "Reverb" / "Bass" at normal speed.
    static func soundBadge(speed: Double, reverb: Double, bass: Int) -> String {
        var parts: [String] = []
        if abs(speed - 1) >= 0.001 { parts.append(String(format: "%.2f\u{00D7}", speed)) }
        let extras = [reverb > 0.005 ? "Reverb" : nil, bass > 0 ? "Bass" : nil].compactMap { $0 }
        if parts.isEmpty { return extras.joined(separator: " + ") }
        return (parts + extras.map { String($0.prefix(1)) }).joined(separator: " \u{2022} ")
    }

    var body: some View {
        Group {
            if let track = player.current {
                content(for: track)
            } else {
                VStack(spacing: 12) {
                    Text("Nothing playing").font(.title3.bold())
                    Button("Close") { dismiss() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background { background.ignoresSafeArea() }
        .presentationDragIndicator(.visible)
        .tint(.listenAccent)
        .sheet(item: $addTarget) { selection in
            AddToPlaylistSheet(selection: selection)
        }
        .sheet(item: $editTarget) { selection in
            EditTracksSheet(tracks: selection.tracks)
        }
        .sheet(item: $tagTarget) { selection in
            TagSongsSheet(tracks: selection.tracks)
        }
        .sheet(item: $artistTarget) { ref in
            NavigationStack {
                ArtistDetailView(artist: ref.name)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { artistTarget = nil }
                        }
                    }
            }
            .tint(.listenAccent)
        }
        .sheet(item: $infoTarget) { track in
            SongInfoSheet(track: track)
        }
        .sheet(isPresented: $showShuffleSettings) {
            NavigationStack {
                ShuffleSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showShuffleSettings = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showEqualizer) {
            NavigationStack {
                EqualizerView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showEqualizer = false }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func content(for track: Track) -> some View {
        VStack(spacing: 0) {
            header(for: track)

            if pagesOn {
                pages(for: track)
            } else {
                classicArea(for: track)
            }

            titleRow(for: track)

            scrubber
                .padding(.top, 18)

            transport
                .padding(.top, 14)

            bottomRow
        }
        .padding(.horizontal, 24)
    }

    // MARK: Pages

    private func pages(for track: Track) -> some View {
        VStack(spacing: 6) {
            TabView(selection: $page) {
                // Only the page on screen (and its neighbour) draws a live visualizer.
                Group {
                    if page == .cover || page == .lyrics {
                        coverArea(for: track)
                    } else {
                        Color.clear
                    }
                }
                    .overlay(alignment: .bottomLeading) {
                        if showNowPlayingOrb { NowPlayingOrb(track: track) }
                    }
                    .tag(NowPlayingPage.cover)
                ZStack {
                    if artMode == .visualizer && page == .lyrics {
                        LiveVisualizer(style: visualizerStyle, seed: ArtSeed.of(track.id))
                            .opacity(0.28)
                            .allowsHitTesting(false)
                    }
                    LyricsView(track: track)
                }
                .tag(NowPlayingPage.lyrics)
                ScrollView(showsIndicators: false) {
                    SpeedSheet(embedded: true)
                    Button {
                        Haptics.tap()
                        showEqualizer = true
                    } label: {
                        Label("Equalizer", systemImage: "slider.vertical.3")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
                }
                .tag(NowPlayingPage.sound)
                QueueList()
                    .tag(NowPlayingPage.queue)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(maxHeight: .infinity)

            pagePicker
        }
        .frame(maxHeight: .infinity)
    }

    private var pagePicker: some View {
        HStack(spacing: 4) {
            ForEach(NowPlayingPage.allCases) { item in
                let on = page == item
                Button {
                    Haptics.tap()
                    withAnimation(.easeInOut(duration: 0.25)) { page = item }
                } label: {
                    Text(item.title)
                        .font(.caption.weight(on ? .bold : .medium))
                        .foregroundStyle(on ? Color.black : Color.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(on ? Color.listenAccent : Color.clear))
                }
                .buttonStyle(.plain)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: page)
    }

    @ViewBuilder
    private func coverArea(for track: Track) -> some View {
        if artMode == .visualizer {
            // Tap to switch between the ring and the sphere.
            LiveVisualizer(style: visualizerStyle, seed: ArtSeed.of(track.id))
                .contentShape(Rectangle())
                .onTapGesture {
                    visualizerStyle = visualizerStyle == .ring ? .sphere : .ring
                }
                .padding(.vertical, 8)
        } else {
            ArtworkView(track: track, corner: 14)
                .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
                .scaleEffect(player.isPlaying ? 1 : 0.86)
                .animation(.spring(response: 0.45, dampingFraction: 0.75), value: player.isPlaying)
                .padding(.vertical, 16)
        }
    }

    // MARK: Classic layout

    private func classicArea(for track: Track) -> some View {
            Group {
                if showQueue {
                    QueueList()
                } else if showLyrics {
                    ZStack {
                        if artMode == .visualizer {
                            LiveVisualizer(style: visualizerStyle, seed: ArtSeed.of(track.id))
                                .opacity(0.28)
                                .allowsHitTesting(false)
                        }
                        LyricsView(track: track)
                    }
                } else if artMode == .visualizer {
                    // Tap to switch between the ring and the sphere.
                    LiveVisualizer(style: visualizerStyle, seed: ArtSeed.of(track.id))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            visualizerStyle = visualizerStyle == .ring ? .sphere : .ring
                        }
                        .padding(.vertical, 8)
                } else {
                    ArtworkView(track: track, corner: 14)
                        .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
                        .scaleEffect(player.isPlaying ? 1 : 0.86)
                        .animation(.spring(response: 0.45, dampingFraction: 0.75), value: player.isPlaying)
                        .padding(.vertical, 16)
                }
            }
            .frame(maxHeight: .infinity)
            .overlay(alignment: .bottomLeading) {
                if showNowPlayingOrb && !showQueue && !showLyrics {
                    NowPlayingOrb(track: track)
                        .transition(.scale.combined(with: .opacity))
                }
            }
    }

    private func titleRow(for track: Track) -> some View {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title)
                        .font(.title2.bold())
                        .lineLimit(1)
                    if let status = player.status {
                        Text(status)
                            .font(.subheadline)
                            .foregroundStyle(Color.watchAccent)
                            .lineLimit(2)
                    } else {
                        // Tap the artist to open their page.
                        Button { artistTarget = ArtistRef(name: track.artist) } label: {
                            Text(track.artist)
                                .font(.title3)
                                .foregroundStyle(Color.secondary)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 8)
                Button {
                    Haptics.tap()
                    library.toggleLike([track.id])
                } label: {
                    Image(systemName: track.isLiked ? "heart.fill" : "heart")
                        .font(.title2)
                        .foregroundStyle(track.isLiked ? Color.watchAccent : Color.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 8)
    }

    private var bottomRow: some View {
            HStack {
                AirPlayButton()
                    .frame(width: 44, height: 44)
                sleepButton
                if BeatHaptics.isSupported {
                    Button {
                        beatHaptics.toggle()
                        player.setBeatHaptics(beatHaptics)
                        Haptics.tap()
                    } label: {
                        Image(systemName: beatHaptics ? "iphone.radiowaves.left.and.right" : "iphone")
                            .font(.title3)
                            .foregroundStyle(beatHaptics ? Color.listenAccent : Color.secondary)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(beatHaptics ? "Turn off beat haptics" : "Turn on beat haptics")
                }
                Spacer()
                if !pagesOn {
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        showLyrics.toggle()
                        if showLyrics { showQueue = false }
                    }
                } label: {
                    Image(systemName: "quote.bubble")
                        .font(.title3)
                        .foregroundStyle(showLyrics ? Color.listenAccent : Color.secondary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Lyrics")
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        showQueue.toggle()
                        if showQueue { showLyrics = false }
                    }
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.title3)
                        .foregroundStyle(showQueue ? Color.listenAccent : Color.secondary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Up Next")
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 8)
    }

    private func header(for track: Track) -> some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            Spacer()
            VStack(spacing: 1) {
                Text(pagesOn ? (page == .cover ? "Now Playing" : page.title) : showQueue ? "Up Next" : showLyrics ? "Lyrics" : "Now Playing")
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                Text(track.album)
                    .font(.footnote)
                    .lineLimit(1)
                // Tempo meter: the song's BPM and key, with a dot that blinks on the beat.
                if let analysis = track.analysis {
                    HStack(spacing: 5) {
                        if analysis.hasSteadyBeat { BeatDot(analysis: analysis) }
                        Text("\(analysis.tempoText) · \(MusicalKey.shortName(analysis.key)) · \(MusicalKey.camelotName(analysis.key))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            Button {
                Haptics.tap()
                if pagesOn {
                    withAnimation(.easeInOut(duration: 0.25)) { page = .sound }
                } else {
                    showSpeed = true
                }
            } label: {
                if abs(player.speed - 1) < 0.001 && player.reverb < 0.005 && player.bassBoost == 0 {
                    Image(systemName: "speedometer")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                } else {
                    Text(Self.soundBadge(speed: player.speed, reverb: player.reverb, bass: player.bassBoost))
                        .font(.caption.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .foregroundStyle(Color.black)
                        .background(Capsule().fill(Color.listenAccent))
                }
            }
            .buttonStyle(.plain)
            .padding(.trailing, 6)
            .accessibilityLabel("Playback speed")
            .sheet(isPresented: $showSpeed) { SpeedSheet() }
            Menu {
                Button { addTarget = TrackSelection(tracks: [track]) } label: {
                    Label("Add to Playlist…", systemImage: "music.note.list")
                }
                Button { tagTarget = TrackSelection(tracks: [track]) } label: {
                    Label("Tags…", systemImage: "tag")
                }
                SongColourMenu(tracks: [track])
                Button { editTarget = TrackSelection(tracks: [track]) } label: {
                    Label("Edit Info…", systemImage: "pencil")
                }
                Button { infoTarget = track } label: {
                    Label("Song Info", systemImage: "info.circle")
                }
                Button { artistTarget = ArtistRef(name: track.artist) } label: {
                    Label("Go to Artist", systemImage: "music.mic")
                }
                Button { showEqualizer = true } label: {
                    Label("Equalizer…", systemImage: "slider.vertical.3")
                }
                Button { showShuffleSettings = true } label: {
                    Label("Shuffle Settings…", systemImage: "shuffle")
                }
                Picker("Artwork", selection: $artMode) {
                    ForEach(ArtMode.allCases) { Text($0.label).tag($0) }
                }
                Toggle(isOn: $pagesOn) {
                    Label("Swipeable Pages", systemImage: "rectangle.split.3x1")
                }
                Button(role: .destructive) {
                    player.stop()
                    dismiss()
                } label: {
                    Label("Stop and Clear Queue", systemImage: "stop.fill")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
        }
        .foregroundStyle(.primary)
        .padding(.top, 10)
    }

    /// Moon button: sleep timer options; shows the time left while one is running.
    private var sleepButton: some View {
        Menu {
            Section("Sleep Timer") {
                ForEach([5, 10, 15, 30, 45, 60, 90], id: \.self) { minutes in
                    Button("\(minutes) minutes") { player.setSleepTimer(.minutes(minutes)) }
                }
                Button("End of This Song") { player.setSleepTimer(.endOfSong) }
                if player.sleepTimer != .off {
                    Button("Turn Off", role: .destructive) { player.setSleepTimer(.off) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: player.sleepTimer == .off ? "moon.zzz" : "moon.zzz.fill")
                    .font(.title3)
                if let end = player.sleepEnd {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(TimeFormat.clock(max(0, end.timeIntervalSince(context.date))))
                            .font(.caption.monospacedDigit())
                    }
                } else if player.sleepTimer == .endOfSong {
                    Text("End of song").font(.caption)
                }
            }
            .foregroundStyle(player.sleepTimer == .off ? Color.secondary : Color.listenAccent)
            .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Sleep timer")
    }

    private var scrubber: some View {
        let upper = max(player.duration, 0.01)
        return VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { min(player.currentTime, upper) },
                    set: { player.currentTime = $0 }
                ),
                in: 0...upper,
                onEditingChanged: { editing in
                    player.isScrubbing = editing
                    if !editing { player.seek(to: player.currentTime) }
                }
            )
            HStack {
                Text(TimeFormat.clock(player.currentTime))
                Spacer()
                Text("-" + TimeFormat.clock(max(0, player.duration - player.currentTime)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private var transport: some View {
        HStack {
            Button { Haptics.tap(); player.toggleShuffle() } label: {
                Image(systemName: "shuffle")
                    .font(.title3)
                    .foregroundStyle(player.shuffleOn ? Color.listenAccent : Color.secondary)
                    .frame(width: 44, height: 44)
            }
            .contextMenu {
                Button { showShuffleSettings = true } label: {
                    Label("Shuffle Settings…", systemImage: "slider.horizontal.3")
                }
            }
            Spacer()
            Button { Haptics.tap(); player.previous() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 30))
                    .frame(width: 60, height: 60)
            }
            Spacer()
            Button { Haptics.tap(); player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 76))
                    .symbolRenderingMode(.hierarchical)
            }
            Spacer()
            Button { Haptics.tap(); player.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 30))
                    .frame(width: 60, height: 60)
            }
            Spacer()
            Button { Haptics.tap(); player.cycleRepeat() } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.title3)
                    .foregroundStyle(player.repeatMode == .off ? Color.secondary : Color.listenAccent)
                    .frame(width: 44, height: 44)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    /// Visualizer mode: black with a faint glow in the song's colour.
    /// Cover mode: blurred cover art, darkened so text stays readable.
    private var background: some View {
        Color.black
            .overlay {
                if artMode == .visualizer {
                    let palette = VisualizerPalette(seed: player.current.map { ArtSeed.of($0.id) } ?? 0,
                                                    life: player.isPlaying ? 1 : 0)
                    RadialGradient(
                        colors: [palette.color(0, brightness: 0.6, opacity: 0.35), .black],
                        center: UnitPoint(x: 0.5, y: 0.35), startRadius: 10, endRadius: 520
                    )
                } else if let track = player.current, let image = library.artwork(for: track) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .blur(radius: 70)
                        .opacity(0.75)
                } else {
                    LinearGradient(
                        colors: [Color.listenAccent.opacity(0.45), .black],
                        startPoint: .top, endPoint: .bottom
                    )
                }
            }
            .overlay(Color.black.opacity(0.35))
            .clipped()
    }
}

/// A small dot that flashes on each beat of the song playing.
struct BeatDot: View {
    @EnvironmentObject private var player: PlayerController
    let analysis: SongAnalysis

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !player.isPlaying)) { _ in
            let flash: Double = {
                guard player.isPlaying else { return 0 }
                var phase = (player.preciseTime - analysis.beatOffset) / analysis.beatPeriod
                phase -= floor(phase)
                return exp(-phase * 7)
            }()
            Circle()
                .fill(Color.listenAccent.opacity(0.25 + 0.75 * flash))
                .frame(width: 6, height: 6)
                .scaleEffect(1 + 0.5 * flash)
        }
        .frame(width: 9, height: 9)
    }
}

/// The queue, shown in place of the artwork: what you've heard (tap to hear again), what's playing,
/// and what's next (swipe to remove, drag to reorder).
struct QueueList: View {
    @EnvironmentObject private var player: PlayerController

    var body: some View {
        ScrollViewReader { proxy in
            list
                .onAppear { proxy.scrollTo("nowPlaying", anchor: .top) }
        }
    }

    private var list: some View {
        List {
            if !player.recentlyPlayed.isEmpty {
                Section("History") {
                    // Oldest at the top, so the list reads down into Now Playing.
                    ForEach(Array(player.recentlyPlayed.prefix(25).reversed().enumerated()), id: \.offset) { _, track in
                        Button {
                            Haptics.tap()
                            player.replay(track)
                        } label: {
                            TrackRow(track: track)
                                .opacity(0.7)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                    }
                }
            }
            if let current = player.current {
                Section("Now Playing") {
                    TrackRow(track: current)
                        .listRowBackground(Color.clear)
                        .id("nowPlaying")
                }
            }
            Section("Up Next") {
                if player.upNext.isEmpty {
                    Text("Nothing queued")
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
                ForEach(Array(player.upNext.enumerated()), id: \.offset) { offset, track in
                    Button {
                        player.jump(to: (player.index ?? 0) + 1 + offset)
                    } label: {
                        TrackRow(track: track)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                }
                .onDelete { player.removeUpcoming(at: $0) }
                .onMove { player.moveUpcoming(from: $0, to: $1) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }
}

/// The swipeable pages of Now Playing.
enum NowPlayingPage: Int, CaseIterable, Identifiable {
    case cover, lyrics, sound, queue
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .cover: return "Cover"
        case .lyrics: return "Lyrics"
        case .sound: return "Sound"
        case .queue: return "Up Next"
        }
    }
}