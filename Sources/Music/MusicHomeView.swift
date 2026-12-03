import SwiftUI
import UniformTypeIdentifiers

/// Screen-level state shared by the Listen tabs (sheets and dialogs live once, here).
final class MusicUIState: ObservableObject {
    @Published var showNowPlaying = false
    @Published var addToPlaylist: TrackSelection?
    @Published var confirmDelete: TrackSelection?
}

/// Listen mode: Songs / Albums / Playlists tabs with a mini player.
struct MusicHomeView: View {
    let onExit: () -> Void
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: PlayerController
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var ui = MusicUIState()

    var body: some View {
        TabView {
            MusicTab(title: "Songs", onExit: onExit) { SongsView() }
                .tabItem { Label("Songs", systemImage: "music.note") }
            MusicTab(title: "Albums", onExit: onExit) { AlbumsView() }
                .tabItem { Label("Albums", systemImage: "square.stack.fill") }
            MusicTab(title: "Playlists", onExit: onExit) { PlaylistsView() }
                .tabItem { Label("Playlists", systemImage: "music.note.list") }
        }
        .tint(.listenAccent)
        .task { await library.refresh() }
        .onChange(of: scenePhase) { phase in
            // Pick up files dropped in via the Files app while we were in the background.
            if phase == .active { Task { await library.refresh() } }
        }
        .sheet(isPresented: $ui.showNowPlaying) {
            NowPlayingView()
        }
        .sheet(item: $ui.addToPlaylist) { selection in
            AddToPlaylistSheet(tracks: selection.tracks)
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
            Text("The audio file is removed from this iPhone. This can't be undone.")
        }
        .environmentObject(ui)
    }

    private var deleteTitle: String {
        guard let tracks = ui.confirmDelete?.tracks else { return "" }
        return tracks.count == 1 ? "Delete \u{201C}\(tracks[0].title)\u{201D}?" : "Delete \(tracks.count) songs?"
    }
}

/// One tab: its own navigation stack, the mode switcher, and the mini player.
struct MusicTab<Content: View>: View {
    let title: String
    let onExit: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        SwitchModeButton(action: onExit)
                    }
                }
        }
        .safeAreaInset(edge: .bottom) { MiniPlayerBar() }
    }
}

// MARK: - Songs

struct SongsView: View {
    @EnvironmentObject private var library: MusicLibrary
    @State private var search = ""
    @State private var sort: SongSort = .title
    @State private var importing = false

    enum SongSort: String, CaseIterable, Identifiable {
        case title = "Title"
        case artist = "Artist"
        case recent = "Recently Added"
        var id: String { rawValue }
    }

    var body: some View {
        Group {
            if library.tracks.isEmpty {
                EmptyLibraryView(isScanning: library.isScanning) { importing = true }
            } else {
                let tracks = shown
                List {
                    if search.isEmpty { PlayShuffleHeader(tracks: tracks) }
                    TrackRows(tracks: tracks)
                    Text("\(library.tracks.count) songs")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .listRowSeparator(.hidden)
                }
                .listStyle(.plain)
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
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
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

    private var shown: [Track] {
        let matching = library.tracks.filter {
            search.isEmpty
                || $0.title.localizedCaseInsensitiveContains(search)
                || $0.artist.localizedCaseInsensitiveContains(search)
                || $0.album.localizedCaseInsensitiveContains(search)
        }
        switch sort {
        case .title:
            return matching.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .artist:
            return matching.sorted {
                ($0.artist.lowercased(), $0.album.lowercased(), $0.trackNumber ?? 0, $0.title)
                    < ($1.artist.lowercased(), $1.album.lowercased(), $1.trackNumber ?? 0, $1.title)
            }
        case .recent:
            return matching.sorted { $0.dateAdded > $1.dateAdded }
        }
    }
}

struct EmptyLibraryView: View {
    let isScanning: Bool
    let onImport: () -> Void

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
    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 16)]

    var body: some View {
        let albums = library.albums
        ScrollView {
            if albums.isEmpty {
                Text("Albums appear here once your songs have album tags.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(.top, 120)
                    .padding(.horizontal, 32)
            }
            LazyVGrid(columns: columns, spacing: 20) {
                ForEach(albums) { album in
                    NavigationLink {
                        AlbumDetailView(albumID: album.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            ArtworkView(track: album.cover, corner: 10)
                            Text(album.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(album.artist)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
    }
}

struct AlbumDetailView: View {
    @EnvironmentObject private var library: MusicLibrary
    let albumID: String

    var body: some View {
        if let album = library.albums.first(where: { $0.id == albumID }) {
            List {
                VStack(spacing: 8) {
                    ArtworkView(track: album.cover, size: 220, corner: 14)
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
                TrackRows(tracks: album.tracks, numbered: true)
            }
            .listStyle(.plain)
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
            ForEach(library.playlists) { playlist in
                NavigationLink {
                    PlaylistDetailView(playlistID: playlist.id)
                } label: {
                    PlaylistRow(playlist: playlist)
                }
            }
            .onDelete { library.deletePlaylists(at: $0) }
        }
        .listStyle(.plain)
        .alert("New Playlist", isPresented: $creating) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { library.createPlaylist(named: newName) }
        }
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
            List {
                VStack(spacing: 4) {
                    Text(playlist.name)
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                    Text("\(tracks.count) song\(tracks.count == 1 ? "" : "s") · \(TimeFormat.clock(tracks.reduce(0) { $0 + $1.duration }))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .listRowSeparator(.hidden)

                PlayShuffleHeader(tracks: tracks)

                if tracks.isEmpty {
                    Text("Add songs from the Songs tab: long-press a song, then Add to Playlist.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                }

                TrackRows(
                    tracks: tracks,
                    onRemove: { library.removeFromPlaylist(playlistID, at: $0) },
                    onMove: { library.movePlaylistItems(playlistID, from: $0, to: $1) }
                )
            }
            .listStyle(.plain)
            .navigationTitle(playlist.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    EditButton()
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

struct AddToPlaylistSheet: View {
    @EnvironmentObject private var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    let tracks: [Track]
    @State private var creating = false
    @State private var newName = ""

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
                ForEach(library.playlists) { playlist in
                    Button {
                        library.add(tracks.map(\.id), to: playlist.id)
                        dismiss()
                    } label: {
                        PlaylistRow(playlist: playlist)
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.plain)
            .navigationTitle("Add to Playlist")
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
                    library.createPlaylist(named: newName, with: tracks.map(\.id))
                    dismiss()
                }
            }
        }
        .presentationDetents([.medium, .large])
        .tint(.listenAccent)
    }
}
