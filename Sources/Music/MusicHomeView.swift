import SwiftUI
import UniformTypeIdentifiers

/// Screen-level state shared by the Listen tabs (sheets and dialogs live once, here).
final class MusicUIState: ObservableObject {
    @Published var showNowPlaying = false
    @Published var addToPlaylist: TrackSelection?
    @Published var editTracks: TrackSelection?
    @Published var confirmDelete: TrackSelection?
    /// True while a list is in Select mode; the mini player steps aside so the selection bar isn't covered.
    @Published var isSelecting = false
    @Published var songInfo: Track?
    @Published var tagTracks: TrackSelection?
    /// Top edge of the mini player on screen (so full-screen views like Sky can keep clear of it).
    @Published var miniBarTop: CGFloat?
    /// Opens Watch on YouTube search results for a query.
    var searchYouTube: ((String) -> Void)?
}

/// Listen mode: Songs / Albums / Playlists tabs with a mini player.
struct MusicHomeView: View {
    let onExit: () -> Void
    let onSearchYouTube: (String) -> Void
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: PlayerController
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var ui = MusicUIState()
    @ObservedObject private var mood = MoodLive.shared
    @AppStorage("moodTheme") private var moodOn = false
    @State private var tab: ListenTab = .songs

    enum ListenTab: Hashable { case vela, songs, albums, playlists, stats }

    var body: some View {
        TabView(selection: $tab) {
            // Bottom-left "Vela" item: goes back to the Watch / Listen launcher (like Watch's toolbar).
            Color.black
                .tabItem { Label("Vela", systemImage: "square.grid.2x2") }
                .tag(ListenTab.vela)
            MusicTab(title: "Songs") { SongsView() }
                .tabItem { Label("Songs", systemImage: "music.note") }
                .tag(ListenTab.songs)
            MusicTab(title: "Browse") { BrowseView() }
                .tabItem { Label("Browse", systemImage: "square.stack.fill") }
                .tag(ListenTab.albums)
            MusicTab(title: "Playlists") { PlaylistsView() }
                .tabItem { Label("Playlists", systemImage: "music.note.list") }
                .tag(ListenTab.playlists)
            // Stats draws its own title (with the Recap play button beside it).
            MusicTab(title: "") { StatsView() }
                .tabItem { Label("Stats", systemImage: "chart.bar.xaxis") }
                .tag(ListenTab.stats)
        }
        .onChange(of: tab) { newTab in
            guard newTab == .vela else { return }
            Haptics.tap()
            tab = .songs
            onExit()
        }
        .tint(.listenAccent)
        .onAppear {
            ui.searchYouTube = onSearchYouTube
            if NotificationRouter.shared.openMonthlyRecap { tab = .stats }
        }
        .onReceive(NotificationRouter.shared.$openMonthlyRecap) { open in
            if open { tab = .stats }
        }
        .task { await library.refresh() }
        .onChange(of: scenePhase) { phase in
            // Pick up files dropped in via the Files app while we were in the background.
            if phase == .active { Task { await library.refresh() } }
        }
        .sheet(isPresented: $ui.showNowPlaying) {
            NowPlayingView()
        }
        .sheet(item: $ui.addToPlaylist) { selection in
            AddToPlaylistSheet(selection: selection)
        }
        .sheet(item: $ui.editTracks) { selection in
            EditTracksSheet(tracks: selection.tracks)
        }
        .sheet(item: $ui.songInfo) { track in
            SongInfoSheet(track: track)
        }
        .sheet(item: $ui.tagTracks) { selection in
            TagSongsSheet(tracks: selection.tracks)
        }
        .confirmationDialog(
            deleteTitle,
            isPresented: Binding(get: { ui.confirmDelete != nil }, set: { if !$0 { ui.confirmDelete = nil } }),
            titleVisibility: .visible,
            presenting: ui.confirmDelete
        ) { selection in
            Button("Delete from Phone", role: .destructive) {
                let ids = Set(selection.tracks.map(\.id))
                player.remove(trackIDs: ids)
                library.delete(ids)
            }
        } message: { _ in
            Text("The audio files are removed from this iPhone. This can't be undone.")
        }
        .environmentObject(ui)
    }

    private var deleteTitle: String {
        guard let tracks = ui.confirmDelete?.tracks else { return "" }
        return tracks.count == 1 ? "Delete \u{201C}\(tracks[0].title)\u{201D}?" : "Delete \(tracks.count) songs?"
    }
}

/// One tab: its own navigation stack, the display menu, and the mini player.
struct MusicTab<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        DisplayMenu()
                    }
                }
        }
        .safeAreaInset(edge: .bottom) { MiniPlayerBar() }
    }
}

/// Top-left gear: opens Listen's settings.
struct DisplayMenu: View {
    @State private var showSettings = false

    var body: some View {
        Button { showSettings = true } label: {
            Image(systemName: "gearshape")
        }
        .accessibilityLabel("Settings")
        .sheet(isPresented: $showSettings) {
            ListenSettingsSheet()
        }
    }
}

/// Listen's settings: look, library details, and lyrics.
struct ListenSettingsSheet: View {
    @EnvironmentObject private var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    @AppStorage("artMode") private var artMode: ArtMode = .visualizer
    @AppStorage("visualizerStyle") private var visualizerStyle: VisualizerStyle = .sphere
    @AppStorage("autoDetails") private var autoDetails = true
    @AppStorage("analyzeSongs") private var analyzeSongs = true
    @AppStorage("visualizerSaver") private var visualizerSaver: VisualizerSaver = .auto
    @AppStorage("beatPulse") private var beatPulse = true
    @AppStorage("widgetArt") private var widgetArt: WidgetPicture = .icon
    @AppStorage("orbEnabled") private var orbEnabled = true
    @AppStorage("orbNowPlaying") private var orbNowPlaying = true
    @AppStorage("liveActivity") private var liveActivity = true
    @AppStorage("albumColumns") private var albumColumns = 2
    @AppStorage("orbFollowsSong") private var orbFollowsSong = true
    @AppStorage("cupReminder") private var cupReminder = true
    @AppStorage(WispBubble.enabledKey) private var wispBubble = true
    private static let lookFooter = """
    Pulse on the Beat locks the visualizer to the song's beat once its tempo is known. \
    The pet orb lives on your listening: it grows with your streak and sleeps when you're away. \
    Widget Picture picks what sits in the Home Screen widget's circle: your app icon (greys out when paused), the song's visualizer, or its cover. \
    Battery Saver draws the visualizer more simply at a lower frame rate; \u{201C}When Battery Is Low\u{201D} means Low Power Mode or under 20% and not charging.
    """
    @State private var lastResult: String?

    var body: some View {
        let missing = library.tracks.filter { $0.album == "Unknown Album" && $0.detailsChecked != true }
        NavigationStack {
            Form {
                Section {
                    Picker("Artwork", selection: $artMode) {
                        ForEach(ArtMode.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Visualizer Shape", selection: $visualizerStyle) {
                        ForEach(VisualizerStyle.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Pulse on the Beat", isOn: $beatPulse)
                    Toggle("Pet Orb on the Launcher", isOn: $orbEnabled)
                    if orbEnabled {
                        Toggle("Pet Orb in Now Playing", isOn: $orbNowPlaying)
                        Toggle("Pet Orb Glows in the Song's Colour", isOn: $orbFollowsSong)
                        Toggle("Floating Pet Orb in Browse & Watch", isOn: $wispBubble)
                        NavigationLink("Pet Orb Tag Moods") { OrbTagMoodsView() }
                    }
                    Toggle("Live Activity on Lock Screen", isOn: $liveActivity)
                        .onChange(of: liveActivity) { on in
                            if on {
                                WidgetBridge.shared.update(player: AppServices.player, library: AppServices.library)
                            } else {
                                LiveActivityBridge.endAll()
                            }
                        }
                    Toggle("Wisp Cup Reminder on Fridays", isOn: $cupReminder)
                        .onChange(of: cupReminder) { _ in CupReminder.refresh() }
                    Picker("Battery Saver", selection: $visualizerSaver) {
                        ForEach(VisualizerSaver.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Widget Picture", selection: $widgetArt) {
                        ForEach(WidgetPicture.allCases) { Text($0.label).tag($0) }
                    }
                    .onChange(of: widgetArt) { _ in
                        WidgetBridge.shared.update(player: AppServices.player, library: library)
                    }
                    Picker("Albums per Row", selection: $albumColumns) {
                        ForEach(1...4, id: \.self) { Text("\($0)").tag($0) }
                    }
                } header: {
                    Text("Look")
                } footer: {
                    Text(Self.lookFooter)
                }

                ThemeSection()

                PlaybackSettingsSection()

                Section {
                    NavigationLink {
                        CleanUpView()
                    } label: {
                        Label("Clean Up Library", systemImage: "sparkles.rectangle.stack")
                    }
                } footer: {
                    Text("Find duplicate songs, songs missing details, and very short files.")
                }

                Section {
                    Toggle("Fill In Details Automatically", isOn: $autoDetails)
                    Button {
                        Task {
                            let ids = library.tracks.filter { $0.album == "Unknown Album" }.map(\.id)
                            let updated = await library.fillDetails(for: ids, onlyMissing: false)
                            lastResult = "Updated \(updated) of \(ids.count) song\(ids.count == 1 ? "" : "s")."
                        }
                    } label: {
                        HStack {
                            Label("Fill In Missing Details Now", systemImage: "wand.and.stars")
                            Spacer()
                            if let progress = library.detailsProgress {
                                Text("\(progress.done)/\(progress.total)")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                ProgressView()
                            }
                        }
                    }
                    .disabled(library.detailsProgress != nil)
                } header: {
                    Text("Song Details")
                } footer: {
                    Text((lastResult.map { $0 + " " } ?? "")
                         + "Looks songs without an album up in Apple's music catalogue and fills in album, artist, track number, year and cover art. "
                         + "\(missing.count) song\(missing.count == 1 ? " hasn't" : "s haven't") been looked up yet. "
                         + "Songs that aren't found keep their details; long-press an album or use Edit Info to try again.")
                }

                Section {
                    Toggle("Work Out Tempo and Key", isOn: $analyzeSongs)
                        .onChange(of: analyzeSongs) { on in
                            if on { library.startAnalysis() } else { library.stopAnalysis() }
                        }
                    if let progress = library.analysisProgress {
                        HStack {
                            Text("Listening to songs…")
                            Spacer()
                            Text("\(progress.done)/\(progress.total)")
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.secondary)
                            ProgressView()
                        }
                    } else if analyzeSongs, !library.pendingAnalysis.isEmpty {
                        Button("Analyse \(library.pendingAnalysis.count) Songs Now") { library.startAnalysis(force: true) }
                    }
                } header: {
                    Text("Tempo and Key")
                } footer: {
                    Text("Vela listens to each song once, on the phone, to find its tempo, key and energy. "
                         + "They power tempo sorting, Harmonic Mixing, Energy Flow and the beat pulse. "
                         + "In Low Power Mode only the song playing is analysed.")
                }

                Section {
                    NavigationLink {
                        BackupView()
                    } label: {
                        Label("Backup and Restore", systemImage: "externaldrive")
                    }
                    NavigationLink {
                        DiagnosticsView()
                    } label: {
                        Label("Diagnostics and Storage", systemImage: "stethoscope")
                    }
                }

                Section {
                    LabeledContent("Lyrics", value: "LRCLIB")
                    LabeledContent("Song details", value: "Apple iTunes Search")
                } header: {
                    Text("Sources")
                } footer: {
                    Text("Lyrics and details are fetched when needed and kept on your phone.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(.listenAccent)
    }
}

// MARK: - Shared song list with multi-select

/// A song list with a "Select" mode: check off several songs, then act on them together
/// (add or move to a playlist, like, edit info, queue, reorder, remove, delete).
struct TrackListScreen<Header: View>: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var ui: MusicUIState
    let tracks: [Track]
    var numbered = false
    /// Set for playlists: enables remove, reorder and "Move to…".
    var playlistID: UUID? = nil
    var footer: String? = nil
    /// Songs tab: show these album groups / loose songs instead of a flat list.
    /// `tracks` must then be the visible songs in display order (what Select works on).
    var groups: [SongGroup]? = nil
    var expandedAlbums: Binding<Set<String>>? = nil
    @State private var selecting = false
    @State private var selection = Set<Int>()
    @State private var lastTrackIDs: [UUID] = []
    @ViewBuilder let header: Header

    var body: some View {
        List(selection: $selection) {
            if !selecting { header }
            if let groups {
                GroupedSongRows(groups: groups, visible: tracks, expanded: expandedAlbums, selecting: selecting)
            } else {
                TrackRows(
                    tracks: tracks,
                    numbered: numbered,
                    onRemove: removeAction,
                    onMove: selecting ? moveAction : nil,
                    selecting: selecting
                )
            }
            if let footer, !selecting {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .environment(\.editMode, .constant(selecting ? .active : .inactive))
        .safeAreaInset(edge: .bottom) {
            if selecting { selectionBar }
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(selecting ? "Done" : "Select") {
                    withAnimation {
                        selecting.toggle()
                        selection.removeAll()
                    }
                }
                .fontWeight(selecting ? .semibold : .regular)
                .disabled(tracks.isEmpty && !selecting)
            }
        }
        .onAppear { lastTrackIDs = tracks.map(\.id) }
        .onChange(of: tracks.map(\.id)) { newIDs in
            // Keep the same songs checked when the list changes (e.g. an album is expanded mid-selection).
            let chosen = Set(selection.compactMap { lastTrackIDs.indices.contains($0) ? lastTrackIDs[$0] : nil })
            selection = Set(newIDs.indices.filter { chosen.contains(newIDs[$0]) })
            lastTrackIDs = newIDs
        }
        .onChange(of: selecting) { isOn in
            ui.isSelecting = isOn
        }
        .onDisappear {
            // Leaving the screen mid-selection: drop out of Select mode and bring the mini player back.
            if selecting {
                selecting = false
                selection.removeAll()
                ui.isSelecting = false
            }
        }
    }

    private var removeAction: ((IndexSet) -> Void)? {
        guard let playlistID else { return nil }
        let library = self.library
        return { library.removeFromPlaylist(playlistID, at: $0) }
    }

    private var moveAction: ((IndexSet, Int) -> Void)? {
        guard let playlistID else { return nil }
        let library = self.library
        return { library.movePlaylistItems(playlistID, from: $0, to: $1) }
    }

    private var selectedTracks: [Track] {
        selection.sorted().compactMap { tracks.indices.contains($0) ? tracks[$0] : nil }
    }

    private func finish() {
        withAnimation {
            selecting = false
            selection.removeAll()
        }
    }

    private var selectionBar: some View {
        let chosen = selectedTracks
        let offsets = IndexSet(selection)
        let allLiked = !chosen.isEmpty && chosen.allSatisfy(\.isLiked)

        return VStack(spacing: 10) {
            HStack {
                Text(chosen.isEmpty ? "Tap songs to select" : "\(chosen.count) selected")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(selection.count == tracks.count ? "Select None" : "Select All") {
                    if selection.count == tracks.count {
                        selection.removeAll()
                    } else {
                        selection = Set(tracks.indices)
                    }
                }
                .font(.subheadline)
            }

            HStack(spacing: 0) {
                barButton(playlistID == nil ? "Playlist" : "Move", symbol: playlistID == nil ? "text.badge.plus" : "arrow.right.doc.on.clipboard") {
                    if let playlistID {
                        ui.addToPlaylist = TrackSelection(tracks: chosen, sourcePlaylistID: playlistID, sourceOffsets: offsets)
                    } else {
                        ui.addToPlaylist = TrackSelection(tracks: chosen)
                    }
                    finish()
                }
                barButton(allLiked ? "Unlike" : "Like", symbol: allLiked ? "heart.slash" : "heart") {
                    library.toggleLike(chosen.map(\.id))
                    finish()
                }
                barButton("Tag", symbol: "tag") {
                    ui.tagTracks = TrackSelection(tracks: chosen)
                    finish()
                }
                barButton("Edit", symbol: "pencil") {
                    ui.editTracks = TrackSelection(tracks: chosen)
                    finish()
                }
                Menu {
                    Button { player.play(chosen, startAt: 0, shuffled: false); finish() } label: {
                        Label("Play", systemImage: "play")
                    }
                    Button { player.playNext(chosen); finish() } label: {
                        Label("Play Next", systemImage: "text.insert")
                    }
                    Button { player.addToQueue(chosen); finish() } label: {
                        Label("Add to Queue", systemImage: "text.append")
                    }
                    Divider()
                    SongColourMenu(tracks: chosen)
                    Button { selection = Set(tracks.indices).subtracting(selection) } label: {
                        Label("Invert Selection", systemImage: "arrow.left.arrow.right")
                    }
                    if let playlistID {
                        Divider()
                        Button { library.moveToEdge(playlistID, offsets: offsets, top: true); finish() } label: {
                            Label("Move to Top", systemImage: "arrow.up.to.line")
                        }
                        Button { library.moveToEdge(playlistID, offsets: offsets, top: false); finish() } label: {
                            Label("Move to Bottom", systemImage: "arrow.down.to.line")
                        }
                        Button { ui.addToPlaylist = TrackSelection(tracks: chosen); finish() } label: {
                            Label("Copy to Playlist…", systemImage: "plus.square.on.square")
                        }
                        Button(role: .destructive) { library.removeFromPlaylist(playlistID, at: offsets); finish() } label: {
                            Label("Remove from Playlist", systemImage: "minus.circle")
                        }
                    }
                    Divider()
                    Button(role: .destructive) { ui.confirmDelete = TrackSelection(tracks: chosen); finish() } label: {
                        Label("Delete from Phone", systemImage: "trash")
                    }
                } label: {
                    barLabel("More", symbol: "ellipsis.circle")
                }
            }
            .disabled(chosen.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
    }

    private func barButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { barLabel(title, symbol: symbol) }
            .buttonStyle(.plain)
    }

    private func barLabel(_ title: String, symbol: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.title3)
            Text(title).font(.caption2)
        }
        .foregroundStyle(Color.listenAccent)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

// MARK: - Songs

struct SongsView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var ui: MusicUIState
    @State private var search = ""
    @State private var sort: SongSort = .title
    @State private var importing = false
    @State private var expandedAlbums = Set<String>()
    @State private var tempoRange: TempoRange = .any
    @State private var tagFilter: String?

    enum SongSort: String, CaseIterable, Identifiable {
        case title = "Title"
        case artist = "Artist"
        case recent = "Recently Added"
        case tempo = "Tempo"
        case key = "Key"
        var id: String { rawValue }
    }

    enum TempoRange: String, CaseIterable, Identifiable {
        case any = "Any Tempo"
        case slow = "Slow (under 90)"
        case medium = "Medium (90–120)"
        case fast = "Fast (120–140)"
        case veryFast = "Very Fast (140+)"
        var id: String { rawValue }

        func contains(_ track: Track) -> Bool {
            guard self != .any else { return true }
            guard let bpm = track.analysis?.bpm else { return false }
            switch self {
            case .any: return true
            case .slow: return bpm < 90
            case .medium: return bpm >= 90 && bpm < 120
            case .fast: return bpm >= 120 && bpm < 140
            case .veryFast: return bpm >= 140
            }
        }
    }

    /// Tempo / key sorting and tempo filtering list songs one by one (albums would mix tempos).
    private var flat: Bool { sort == .tempo || sort == .key || tempoRange != .any || tagFilter != nil }

    private func matchesTag(_ track: Track) -> Bool {
        guard let tagFilter else { return true }
        return track.tagList.contains(tagFilter)
    }

    var body: some View {
        Group {
            if library.tracks.isEmpty {
                EmptyLibraryView(isScanning: library.isScanning, onImport: { importing = true }, onFindOnYouTube: { ui.searchYouTube?("") })
            } else {
                let layout = makeLayout()
                TrackListScreen(tracks: layout.visible, footer: "\(library.tracks.count) songs",
                                groups: layout.groups, expandedAlbums: $expandedAlbums) {
                    let tags = library.allTags
                    if !tags.isEmpty {
                        TagFilterBar(tags: tags, selected: $tagFilter)
                    }
                    if search.isEmpty {
                        PlayShuffleHeader(tracks: allSorted)
                    } else {
                        SearchYouTubeRow(query: search)
                    }
                }
                .environment(\.showsTempo, flat)
                .searchable(text: $search, prompt: "Songs, artists, albums")
                .refreshable { await library.refresh() }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Menu {
                    Picker("Sort by", selection: $sort) {
                        ForEach(SongSort.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Tempo", selection: $tempoRange) {
                        ForEach(TempoRange.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Image(systemName: tempoRange == .any ? "arrow.up.arrow.down" : "line.3.horizontal.decrease.circle.fill")
                }
                Button { importing = true } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { await library.importFiles(urls) }
        }
    }

    /// Albums (2+ songs) become collapsible groups; everything else is listed as single songs.
    /// While searching: matching albums (as groups), then every matching song on its own.
    private func makeLayout() -> (groups: [SongGroup], visible: [Track]) {
        let albums = library.albums.filter { $0.tracks.count >= 2 }
        let albumGroups = albums.map { SongGroup(id: "album:" + $0.id, album: $0, tracks: $0.tracks) }
        var items: [SongGroup]

        if flat {
            let query = search
            items = library.tracks
                .filter { tempoRange.contains($0) && matchesTag($0) }
                .filter {
                    query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
                        || $0.artist.localizedCaseInsensitiveContains(query)
                        || $0.album.localizedCaseInsensitiveContains(query)
                }
                .map { SongGroup(id: "song:" + $0.id.uuidString, album: nil, tracks: [$0]) }
                .sorted(by: order)
        } else if search.isEmpty {
            let inAlbums = Set(albums.flatMap { $0.tracks.map(\.id) })
            let singles = library.tracks
                .filter { !inAlbums.contains($0.id) }
                .map { SongGroup(id: "song:" + $0.id.uuidString, album: nil, tracks: [$0]) }
            items = (albumGroups + singles).sorted(by: order)
        } else {
            let query = search
            let matchingAlbums = albumGroups.filter {
                $0.album!.name.localizedCaseInsensitiveContains(query) || $0.album!.artist.localizedCaseInsensitiveContains(query)
            }
            let matchingSongs = library.tracks
                .filter {
                    $0.title.localizedCaseInsensitiveContains(query)
                        || $0.artist.localizedCaseInsensitiveContains(query)
                        || $0.album.localizedCaseInsensitiveContains(query)
                }
                .map { SongGroup(id: "song:" + $0.id.uuidString, album: nil, tracks: [$0]) }
            items = matchingAlbums.sorted(by: order) + matchingSongs.sorted(by: order)
        }

        // The visible songs, in display order: what tapping plays through and what Select works on.
        var visible: [Track] = []
        for i in items.indices {
            items[i].firstOffset = visible.count
            if items[i].album == nil || expandedAlbums.contains(items[i].id) {
                visible.append(contentsOf: items[i].tracks)
            }
        }
        return (items, visible)
    }

    private func order(_ a: SongGroup, _ b: SongGroup) -> Bool {
        switch sort {
        case .title:
            return a.sortTitle.localizedCaseInsensitiveCompare(b.sortTitle) == .orderedAscending
        case .artist:
            return (a.sortArtist.lowercased(), a.sortTitle.lowercased()) < (b.sortArtist.lowercased(), b.sortTitle.lowercased())
        case .recent:
            return a.latestAdded > b.latestAdded
        case .tempo, .key:
            guard let x = a.tracks.first, let y = b.tracks.first else { return false }
            return Self.tempoOrder(x, y, byKey: sort == .key)
        }
    }

    /// Analysed songs first, by tempo (or Camelot key, then tempo); the rest by title.
    static func tempoOrder(_ x: Track, _ y: Track, byKey: Bool) -> Bool {
        switch (x.analysis, y.analysis) {
        case let (a?, b?):
            if byKey {
                let ca = MusicalKey.camelot(a.key), cb = MusicalKey.camelot(b.key)
                if ca.number != cb.number { return ca.number < cb.number }
                if ca.minor != cb.minor { return ca.minor }
            }
            return a.bpm < b.bpm
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return x.title.localizedCaseInsensitiveCompare(y.title) == .orderedAscending
        }
    }

    /// Every song in the current sort order (for the Play / Shuffle buttons at the top).
    private var allSorted: [Track] {
        let tracks = library.tracks.filter { tempoRange.contains($0) && matchesTag($0) }
        switch sort {
        case .tempo, .key:
            return tracks.sorted { Self.tempoOrder($0, $1, byKey: sort == .key) }
        case .title:
            return tracks.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .artist:
            return tracks.sorted {
                ($0.artist.lowercased(), $0.album.lowercased(), $0.trackNumber ?? 0, $0.title)
                    < ($1.artist.lowercased(), $1.album.lowercased(), $1.trackNumber ?? 0, $1.title)
            }
        case .recent:
            return tracks.sorted { $0.dateAdded > $1.dateAdded }
        }
    }
}

/// One entry on the Songs tab: an album (collapsible) or a single song.
struct SongGroup: Identifiable {
    struct Entry: Identifiable {
        let id: Int        // position among the visible songs (the multi-select id)
        let local: Int     // position within the group
        let track: Track
    }

    let id: String
    let album: Album?
    let tracks: [Track]
    var firstOffset = 0

    var entries: [Entry] {
        tracks.enumerated().map { Entry(id: firstOffset + $0.offset, local: $0.offset, track: $0.element) }
    }
    var sortTitle: String { album?.name ?? tracks.first?.title ?? "" }
    var sortArtist: String { album?.artist ?? tracks.first?.artist ?? "" }
    var latestAdded: Date { tracks.map(\.dateAdded).max() ?? .distantPast }
}

/// Renders Songs-tab groups: album rows that expand to their songs, and single songs.
struct GroupedSongRows: View {
    let groups: [SongGroup]
    /// The visible songs in display order (single songs play on through this list).
    let visible: [Track]
    let expanded: Binding<Set<String>>?
    var selecting: Bool

    var body: some View {
        ForEach(groups) { group in
            if let album = group.album {
                let open = expanded?.wrappedValue.contains(group.id) ?? false
                AlbumGroupRow(album: album, isExpanded: open, selecting: selecting) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if open { expanded?.wrappedValue.remove(group.id) } else { expanded?.wrappedValue.insert(group.id) }
                    }
                }
                if open {
                    ForEach(group.entries) { entry in
                        TrackItem(track: entry.track, playList: group.tracks, index: entry.local,
                                  number: entry.track.trackNumber ?? entry.local + 1, selecting: selecting)
                            .padding(.leading, 14)
                            .tag(entry.id)
                    }
                }
            } else if let entry = group.entries.first {
                TrackItem(track: entry.track, playList: visible, index: entry.id, selecting: selecting)
                    .tag(entry.id)
            }
        }
    }
}

/// An album on the Songs tab: tap to expand; ▶︎ plays it in order, ⤨ shuffles it.
struct AlbumGroupRow: View {
    @EnvironmentObject private var player: PlayerController
    let album: Album
    let isExpanded: Bool
    var selecting = false
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(track: album.cover, seed: ArtSeed.of(album.id), size: 46, corner: 6, albumID: album.id)
            VStack(alignment: .leading, spacing: 2) {
                Text(album.name)
                    .lineLimit(1)
                Text("\(album.artist) \u{00B7} \(album.tracks.count) songs")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
            if !selecting {
                quickButton("play.fill", label: "Play album") { Haptics.tap(); player.play(album.tracks, startAt: 0, shuffled: false) }
                quickButton("shuffle", label: "Shuffle album") { Haptics.tap(); player.play(album.tracks, shuffled: true) }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onToggle() }
        .contextMenu { AlbumMenu(album: album) }
    }

    private func quickButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.listenAccent)
                .frame(width: 34, height: 34)
                .background(Color(white: 0.16), in: Circle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
    }
}

/// Top row while searching songs: look the query up on YouTube in Watch mode.
struct SearchYouTubeRow: View {
    @EnvironmentObject private var ui: MusicUIState
    let query: String

    var body: some View {
        Button {
            ui.searchYouTube?(query.trimmingCharacters(in: .whitespaces))
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "play.rectangle.fill")
                    .font(.title3)
                    .foregroundStyle(Color.watchAccent)
                    .frame(width: 46, height: 46)
                    .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Search YouTube for \u{201C}\(query)\u{201D}")
                        .lineLimit(1)
                    Text("Opens in Watch \u{2014} then tap the save button to keep a song")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
    }
}

struct EmptyLibraryView: View {
    let isScanning: Bool
    let onImport: () -> Void
    let onFindOnYouTube: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "music.note.house")
                .font(.system(size: 56))
                .foregroundStyle(Color.listenAccent)
            Text("No music yet")
                .font(.title2.bold())
            Text("Import audio files, or copy them into\nFiles › On My iPhone › Vela.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button(action: onImport) {
                Label("Import from Files", systemImage: "folder")
                    .font(.headline)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 6)
            Button(action: onFindOnYouTube) {
                Label("Find Music on YouTube", systemImage: "play.rectangle")
                    .font(.headline)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.bordered)
            if isScanning {
                ProgressView().padding(.top, 8)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Albums

struct AlbumsView: View {
    @EnvironmentObject private var library: MusicLibrary
    @AppStorage("albumColumns") private var albumColumns = 2
    @AppStorage("orbFollowsSong") private var orbFollowsSong = true
    @AppStorage("cupReminder") private var cupReminder = true

    var body: some View {
        let albums = library.albums
        let count = min(4, max(1, albumColumns))
        let gap: CGFloat = count >= 3 ? 10 : 16
        let columns = Array(repeating: GridItem(.flexible(), spacing: gap), count: count)
        let small = count >= 3
        ScrollView {
            if albums.isEmpty {
                Text("Albums appear here once your songs have album names. Long-press a song and choose Edit Info to set one.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(.top, 120)
                    .padding(.horizontal, 32)
            }
            LazyVGrid(columns: columns, spacing: small ? 14 : 20) {
                ForEach(albums) { album in
                    NavigationLink {
                        AlbumDetailView(albumID: album.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            ArtworkView(track: album.cover, seed: ArtSeed.of(album.id), corner: 10, albumID: album.id)
                            Text(album.name)
                                .font(small ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(album.artist)
                                .font(small ? .caption2 : .caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu { AlbumMenu(album: album) }
                }
            }
            .padding(small ? 12 : 16)
            .padding(.bottom, 80)   // clear of the mini player at the bottom
        }
    }
}

struct AlbumDetailView: View {
    @EnvironmentObject private var library: MusicLibrary
    let albumID: String

    var body: some View {
        if let album = library.albums.first(where: { $0.id == albumID }) {
            TrackListScreen(tracks: album.tracks, numbered: true) {
                VStack(spacing: 8) {
                    ArtworkView(track: album.cover, seed: ArtSeed.of(album.id), size: 220, corner: 14, albumID: album.id)
                        .shadow(color: .black.opacity(0.5), radius: 16, y: 8)
                    Text(album.name)
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                    Text(album.artist)
                        .font(.title3)
                        .foregroundStyle(Color.listenAccent)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowSeparator(.hidden)

                PlayShuffleHeader(tracks: album.tracks)
            }
            .navigationBarTitleDisplayMode(.inline)
        } else {
            Text("This album is no longer in your library.")
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Playlists

struct PlaylistsView: View {
    @EnvironmentObject private var library: MusicLibrary
    @State private var creating = false
    @State private var newName = ""

    var body: some View {
        List {
            Button {
                newName = ""
                creating = true
            } label: {
                Label("New Playlist", systemImage: "plus.square.fill")
                    .font(.headline)
                    .foregroundStyle(Color.listenAccent)
            }

            NavigationLink {
                LikedSongsView()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "heart.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .frame(width: 54, height: 54)
                        .background(
                            LinearGradient(colors: [.watchAccent, .listenAccent], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Liked Songs")
                            .font(.body.weight(.semibold))
                        Text("\(library.likedTracks.count) song\(library.likedTracks.count == 1 ? "" : "s")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            NavigationLink {
                EnergyFlowView()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "chart.line.uptrend.xyaxis")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 54, height: 54)
                        .background(
                            LinearGradient(colors: [.orange, .listenAccent], startPoint: .bottomLeading, endPoint: .topTrailing),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Energy Flow").font(.body.weight(.semibold))
                        Text("Warm up, peak, cool down…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            // Smart playlists: built from your library and listening, always up to date.
            ForEach(SmartPlaylist.allCases) { kind in
                NavigationLink {
                    SmartPlaylistView(kind: kind)
                } label: {
                    SmartPlaylistRow(kind: kind)
                }
            }

            ForEach(library.playlists) { playlist in
                NavigationLink {
                    PlaylistDetailView(playlistID: playlist.id)
                } label: {
                    PlaylistRow(playlist: playlist)
                }
            }
            .onDelete { library.deletePlaylists(at: $0) }

            // Tags: your own labels, each one a mix.
            let tags = library.allTags
            Section {
                NavigationLink {
                    TagSuggestionsView()
                } label: {
                    Label("Tag Suggestions", systemImage: "wand.and.stars")
                }
                if !tags.isEmpty {
                    ForEach(tags, id: \.self) { tag in
                        NavigationLink {
                            TagMixView(tag: tag)
                        } label: {
                            TagRow(tag: tag, count: library.tracks(tagged: tag).count)
                        }
                    }
                }
            } header: {
                Text("Tags")
            }
        }
        .listStyle(.plain)
        .alert("New Playlist", isPresented: $creating) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { library.createPlaylist(named: newName) }
        }
    }
}

struct LikedSongsView: View {
    @EnvironmentObject private var library: MusicLibrary

    var body: some View {
        let tracks = library.likedTracks
        TrackListScreen(tracks: tracks) {
            VStack(spacing: 6) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Color.watchAccent)
                Text("\(tracks.count) liked song\(tracks.count == 1 ? "" : "s")")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if tracks.isEmpty {
                    Text("Tap the heart in Now Playing, or swipe right on a song.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .listRowSeparator(.hidden)

            PlayShuffleHeader(tracks: tracks)
        }
        .navigationTitle("Liked Songs")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PlaylistDetailView: View {
    @EnvironmentObject private var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    let playlistID: UUID
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmingDelete = false

    var body: some View {
        if let playlist = library.playlist(playlistID) {
            let tracks = library.tracks(in: playlist)
            TrackListScreen(tracks: tracks, playlistID: playlistID) {
                VStack(spacing: 8) {
                    ArtworkView(track: nil, seed: ArtSeed.of(playlist.id), style: .sphere, size: 180, corner: 14, allowLive: false)
                    Text(playlist.name)
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                    Text("\(tracks.count) song\(tracks.count == 1 ? "" : "s") · \(TimeFormat.clock(tracks.reduce(0) { $0 + $1.duration }))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowSeparator(.hidden)

                PlayShuffleHeader(tracks: tracks)

                if tracks.isEmpty {
                    Text("Add songs from the Songs tab: long-press a song (or use Select), then Add to Playlist.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                }
            }
            .navigationTitle(playlist.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            newName = playlist.name
                            renaming = true
                        } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        Button(role: .destructive) { confirmingDelete = true } label: {
                            Label("Delete Playlist", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .alert("Rename Playlist", isPresented: $renaming) {
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Save") { library.renamePlaylist(playlistID, to: newName) }
            }
            .confirmationDialog("Delete \u{201C}\(playlist.name)\u{201D}?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete Playlist", role: .destructive) {
                    dismiss()
                    library.deletePlaylist(playlistID)
                }
            } message: {
                Text("The songs stay in your library.")
            }
        } else {
            Text("This playlist was deleted.")
                .foregroundStyle(.secondary)
        }
    }
}

/// Add (or move, when the selection came from another playlist) songs into a playlist.
struct AddToPlaylistSheet: View {
    @EnvironmentObject private var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    let selection: TrackSelection
    @State private var creating = false
    @State private var newName = ""

    private var isMove: Bool { selection.sourcePlaylistID != nil }

    var body: some View {
        NavigationStack {
            List {
                Button {
                    newName = ""
                    creating = true
                } label: {
                    Label("New Playlist…", systemImage: "plus.square.fill")
                        .foregroundStyle(Color.listenAccent)
                }
                ForEach(library.playlists.filter { $0.id != selection.sourcePlaylistID }) { playlist in
                    Button {
                        put(into: playlist.id)
                    } label: {
                        PlaylistRow(playlist: playlist)
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.plain)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .alert("New Playlist", isPresented: $creating) {
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Create") {
                    let playlist = library.createPlaylist(named: newName)
                    put(into: playlist.id)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .tint(.listenAccent)
    }

    private var title: String {
        let count = selection.tracks.count
        let what = count == 1 ? "Song" : "\(count) Songs"
        return isMove ? "Move \(what) to…" : "Add \(what) to…"
    }

    private func put(into playlistID: UUID) {
        library.add(selection.tracks.map(\.id), to: playlistID)
        if let source = selection.sourcePlaylistID, source != playlistID {
            library.removeFromPlaylist(source, at: selection.sourceOffsets)
        }
        dismiss()
    }
}

/// Edit title / artist / album / track number. With several songs, blank fields are left as they were.
struct EditTracksSheet: View {
    @EnvironmentObject private var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    let tracks: [Track]
    @State private var title: String
    @State private var artist: String
    @State private var album: String
    @State private var number: String
    @State private var year: String
    @State private var lookingUp = false
    @State private var lookupNote: String?
    /// Cover art found by Look Up, applied on Save.
    @State private var foundArtwork: URL?

    init(tracks: [Track]) {
        self.tracks = tracks
        let single = tracks.count == 1
        let artists = Set(tracks.map(\.artist))
        let albums = Set(tracks.map(\.album))
        _title = State(initialValue: single ? tracks[0].title : "")
        _artist = State(initialValue: artists.count == 1 ? artists.first! : "")
        _album = State(initialValue: albums.count == 1 ? albums.first! : "")
        _number = State(initialValue: single ? (tracks[0].trackNumber.map { String($0) } ?? "") : "")
        let years = Set(tracks.map(\.year))
        _year = State(initialValue: years.count == 1 ? (tracks[0].year.map { String($0) } ?? "") : "")
    }

    private var single: Bool { tracks.count == 1 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if single {
                        field("Title", text: $title, placeholder: "Title")
                    }
                    field("Artist", text: $artist, placeholder: Set(tracks.map(\.artist)).count > 1 ? "Mixed" : "Artist")
                    field("Album", text: $album, placeholder: Set(tracks.map(\.album)).count > 1 ? "Mixed" : "Album")
                    if single {
                        LabeledContent("Track #") {
                            TextField("None", text: $number)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    LabeledContent("Year") {
                        TextField(Set(tracks.map(\.year)).count > 1 ? "Mixed" : "None", text: $year)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                } footer: {
                    Text(single
                         ? "Saved in Vela's library. The audio file itself isn't changed."
                         : "Fields left blank (\u{201C}Mixed\u{201D}) keep each song's own value.")
                }

                if !suggestions.isEmpty {
                    Section("Artists in your library") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(suggestions, id: \.self) { name in
                                    Button(name) { artist = name }
                                        .buttonStyle(.bordered)
                                        .font(.footnote)
                                }
                            }
                        }
                    }
                }

                if single {
                    Section {
                        Button {
                            Task { await lookUp() }
                        } label: {
                            HStack {
                                Label("Look Up Details", systemImage: "wand.and.stars")
                                Spacer()
                                if lookingUp { ProgressView() }
                            }
                        }
                        .disabled(lookingUp)
                    } footer: {
                        Text(lookupNote ?? "Finds the album, track number, year and cover art in Apple's music catalogue. Check the fields, then Save.")
                    }

                    Section("Source") {
                        Text(tracks[0].remoteVideoID.map { "Streams from YouTube (video \($0))" } ?? tracks[0].fileName)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(single ? "Edit Info" : "Edit \(tracks.count) Songs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                }
            }
        }
        .tint(.listenAccent)
    }

    /// Existing artist names that match what's typed, for quick consistent spelling.
    private var suggestions: [String] {
        let typed = artist.trimmingCharacters(in: .whitespaces)
        let names = Set(library.tracks.map(\.artist)).filter { $0 != "Unknown Artist" && $0 != typed }
        let matching = typed.isEmpty ? Array(names) : names.filter { $0.localizedCaseInsensitiveContains(typed) }
        return Array(matching.sorted().prefix(12))
    }

    private func field(_ label: String, text: Binding<String>, placeholder: String) -> some View {
        LabeledContent(label) {
            TextField(placeholder, text: text)
                .multilineTextAlignment(.trailing)
        }
    }

    private func save() {
        var edits = TrackEdits()
        edits.title = single ? title : nil
        edits.artist = artist
        edits.album = album
        if single {
            edits.setTrackNumber = true
            edits.trackNumber = Int(number.trimmingCharacters(in: .whitespaces))
        }
        let typedYear = year.trimmingCharacters(in: .whitespaces)
        if single || !typedYear.isEmpty {
            edits.setYear = true
            edits.year = Int(typedYear)
        }
        library.update(Set(tracks.map(\.id)), with: edits)
        if let foundArtwork, single {
            let id = tracks[0].id
            Task { await library.setArtwork(from: foundArtwork, for: id) }
        }
        dismiss()
    }

    private func lookUp() async {
        lookingUp = true
        defer { lookingUp = false }
        var probe = tracks[0]
        probe.title = title.isEmpty ? probe.title : title
        probe.artist = artist.isEmpty ? probe.artist : artist
        guard let match = await library.lookUpDetails(for: probe) else {
            lookupNote = "No confident match found. Try correcting the title or artist first."
            return
        }
        title = match.title
        artist = match.artist
        album = match.album
        number = match.trackNumber.map { String($0) } ?? number
        year = match.year.map { String($0) } ?? year
        foundArtwork = match.artworkURL
        lookupNote = "Found \u{201C}\(match.album)\u{201D}" + (match.artworkURL != nil ? " with cover art." : ".") + " Tap Save to keep it."
    }
}
