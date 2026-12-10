import SwiftUI

/// The Browse tab: albums or artists.
struct BrowseView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case albums = "Albums"
        case artists = "Artists"
        case sky = "Sky"
        var id: String { rawValue }
    }

    @AppStorage("browseMode") private var mode: Mode = .albums

    var body: some View {
        VStack(spacing: 0) {
            Picker("Browse", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            switch mode {
            case .albums: AlbumsView()
            case .artists: ArtistsView()
            case .sky: SongSkyView()
            }
        }
    }
}

struct ArtistSummary: Identifiable {
    let id: String
    let name: String
    let tracks: [Track]
    let albumCount: Int
}

extension MusicLibrary {
    var artists: [ArtistSummary] {
        let albumsByArtist = Dictionary(grouping: albums) { $0.artist.lowercased() }
        return Dictionary(grouping: tracks) { $0.artist.lowercased() }
            .map { key, group in
                ArtistSummary(id: key, name: group[0].artist, tracks: group, albumCount: albumsByArtist[key]?.count ?? 0)
            }
            .sorted {
                // "Unknown Artist" last, everyone else alphabetically.
                if ($0.name == "Unknown Artist") != ($1.name == "Unknown Artist") { return $1.name == "Unknown Artist" }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
    }
}

struct ArtistsView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var ui: MusicUIState

    var body: some View {
        let artists = library.artists
        List {
            if artists.isEmpty {
                Text("Artists appear here once you have songs.")
                    .foregroundStyle(.secondary)
            }
            ForEach(artists) { artist in
                NavigationLink {
                    ArtistDetailView(artist: artist.name)
                } label: {
                    HStack(spacing: 12) {
                        ArtworkView(track: artist.tracks.first(where: \.hasArtwork) ?? artist.tracks.first,
                                    seed: ArtSeed.of(artist.id), style: .sphere, size: 52, corner: 26, allowLive: false)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(artist.name).font(.body.weight(.semibold)).lineLimit(1)
                            Text("\(artist.tracks.count) song\(artist.tracks.count == 1 ? "" : "s")"
                                 + (artist.albumCount > 0 ? " \u{00B7} \(artist.albumCount) album\(artist.albumCount == 1 ? "" : "s")" : ""))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .contextMenu {
                    Button { ui.tagTracks = TrackSelection(tracks: artist.tracks) } label: {
                        Label("Tag All Songs…", systemImage: "tag")
                    }
                }
            }
        }
        .listStyle(.plain)
        .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 70) }
    }
}

/// One artist: your stats for them, their albums, and every song.
struct ArtistDetailView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var ui: MusicUIState
    let artist: String

    var body: some View {
        let key = artist.lowercased()
        let tracks = library.tracks
            .filter { $0.artist.lowercased() == key }
            .sorted { ($0.album.lowercased(), $0.trackNumber ?? 0, $0.title) < ($1.album.lowercased(), $1.trackNumber ?? 0, $1.title) }
        let albums = library.albums.filter { $0.artist.lowercased() == key }
        let events = history.events.filter { StatsReport.info(for: $0, library: library).artist.lowercased() == key }
        let plays = events.filter(\.countsAsPlay).count
        let seconds = events.reduce(0) { $0 + $1.seconds }

        if tracks.isEmpty {
            Text("No songs by \(artist) in your library.")
                .foregroundStyle(.secondary)
        } else {
            TrackListScreen(tracks: tracks) {
                VStack(spacing: 8) {
                    ArtworkView(track: tracks.first(where: \.hasArtwork) ?? tracks.first, seed: ArtSeed.of(key),
                                style: .sphere, size: 150, corner: 75, allowLive: false)
                        .shadow(color: .black.opacity(0.5), radius: 16, y: 8)
                    Text(artist)
                        .font(.title.bold())
                        .multilineTextAlignment(.center)
                    Text("\(tracks.count) song\(tracks.count == 1 ? "" : "s")"
                         + (albums.isEmpty ? "" : " \u{00B7} \(albums.count) album\(albums.count == 1 ? "" : "s")"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if plays > 0 {
                        Text("You've played them \(plays) time\(plays == 1 ? "" : "s") \u{00B7} \(StatsFormat.duration(seconds))")
                            .font(.subheadline)
                            .foregroundStyle(Color.listenAccent)
                    }
                    ArtistColourStrip(tracks: tracks)
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(ArtistGlow(tracks: tracks))
                .listRowSeparator(.hidden)

                PlayShuffleHeader(tracks: tracks)

                ArtistHighlights(tracks: tracks, events: events)
                    .listRowSeparator(.hidden)

                if !albums.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Albums").font(.headline)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 14) {
                                ForEach(albums) { album in
                                    NavigationLink {
                                        AlbumDetailView(albumID: album.id)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            ArtworkView(track: album.cover, seed: ArtSeed.of(album.id), size: 120,
                                                        corner: 10, albumID: album.id)
                                            Text(album.name).font(.caption.weight(.semibold)).lineLimit(1)
                                            if let year = album.tracks.compactMap(\.year).first {
                                                Text(String(year)).font(.caption2).foregroundStyle(.secondary)
                                            }
                                        }
                                        .frame(width: 120)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .listRowSeparator(.hidden)
                }

                Text("Songs").font(.headline).listRowSeparator(.hidden)
            }
            .navigationTitle(artist)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { ui.tagTracks = TrackSelection(tracks: tracks) } label: {
                        Label("Tag All Songs", systemImage: "tag")
                    }
                }
            }
        }
    }
}
