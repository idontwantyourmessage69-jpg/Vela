import AVKit
import SwiftUI

/// The square picture for a song, album or playlist.
/// In 3D Visualizer mode (the default) it's a generated still of the visualizer, unique per item;
/// in Cover Art mode it's the embedded cover, falling back to the generated art.
struct ArtworkView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: PlayerController
    @AppStorage("artMode") private var artMode: ArtMode = .visualizer
    @AppStorage("visualizerStyle") private var visualizerStyle: VisualizerStyle = .sphere
    let track: Track?
    /// Overrides the seed (albums and playlists use their own so they don't look like their first song).
    var seed: UInt64? = nil
    /// nil = follow the visualizer shape chosen in the display menu.
    var style: VisualizerStyle? = nil
    /// nil = fill the available width.
    var size: CGFloat? = nil
    var corner: CGFloat = 8
    /// Set for album artwork: it comes alive while the current song is from this album.
    var albumID: String? = nil
    /// Playlists stay powered off.
    var allowLive = true

    /// In visualizer mode: is this the current song (or its album)? Then it shows the live visualizer,
    /// which is lit while playing and powers down to white when paused.
    private var isLive: Bool {
        guard allowLive, artMode == .visualizer, let current = player.current else { return false }
        if let albumID { return current.albumKey == albumID }
        return track?.id == current.id
    }

    /// Small fixed-size covers (lists, grids) use the cached thumbnail; big ones the full image.
    private func coverImage(_ track: Track) -> UIImage? {
        if let size, size <= 100 { return library.thumbnail(for: track) }
        return library.artwork(for: track)
    }

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if artMode == .cover, let track, let image = coverImage(track) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else if isLive {
                    LiveVisualizer(
                        style: style ?? visualizerStyle,
                        seed: seed ?? track.map { ArtSeed.of($0.id) } ?? 0,
                        detailed: (size ?? 200) > 120
                    )
                    .background(Color.black)
                } else {
                    // Not playing: the plain white "powered off" sphere.
                    GeneratedArt(seed: 0, detailed: (size ?? 200) > 120, poweredOff: true)
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
            )
            .overlay(alignment: .topTrailing) {
                // This week's Wisp Cup champion wears a crown.
                if albumID == nil, seed == nil, let id = track?.id, CupStore.shared.crownedID == id {
                    let crown: CGFloat = min(34, max(11, (size ?? 120) * 0.3))
                    Text("\u{1F451}")
                        .font(.system(size: crown))
                        .rotationEffect(.degrees(18))
                        .offset(x: crown * 0.3, y: -crown * 0.4)
                        .accessibilityLabel("Wisp Cup champion")
                }
            }
    }
}

struct TrackRow: View {
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var library: MusicLibrary
    @AppStorage("artMode") private var artMode: ArtMode = .visualizer
    @AppStorage("visualizerStyle") private var visualizerStyle: VisualizerStyle = .sphere
    let track: Track
    /// Shows a track number instead of artwork (album view).
    var number: Int? = nil
    @Environment(\.showsTempo) private var showsTempo

    private func subtitle(_ track: Track) -> String {
        if showsTempo {
            guard let a = track.analysis else { return "\(track.artist) · not analysed yet" }
            return "\(track.artist) · \(a.tempoText) · \(MusicalKey.shortName(a.key)) (\(MusicalKey.camelotName(a.key)))"
        }
        return number == nil ? "\(track.artist) · \(track.album)" : track.artist
    }

    var body: some View {
        // Queue copies can be stale; show the library's latest name / like state.
        let track = library.track(self.track.id) ?? self.track
        let isCurrent = player.current?.id == track.id
        // The playing song's picture comes alive, so it's easy to spot in a list.
        let live = isCurrent && artMode == .visualizer
        HStack(spacing: 12) {
            if let number {
                if live {
                    liveThumbnail(for: track, size: 26, corner: 5)
                } else {
                    Text("\(number)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 26)
                }
            } else if live {
                liveThumbnail(for: track, size: 46, corner: 6)
            } else {
                ArtworkView(track: track, size: 46, corner: 6)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .lineLimit(1)
                    .foregroundStyle(isCurrent ? Color.listenAccent : Color.primary)
                Text(subtitle(track))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if isCurrent {
                Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                    .font(.caption)
                    .foregroundStyle(Color.listenAccent)
            }
            if track.isStream {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Streams from YouTube")
            }
            if track.isLiked {
                Image(systemName: "heart.fill")
                    .font(.caption2)
                    .foregroundStyle(Color.watchAccent)
            }
            Text(TimeFormat.clock(track.duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    private func liveThumbnail(for track: Track, size: CGFloat, corner: CGFloat) -> some View {
        LiveVisualizer(style: visualizerStyle, seed: ArtSeed.of(track.id), detailed: false)
            .background(Color.black)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(Color.listenAccent.opacity(0.6), lineWidth: 1)
            )
    }
}

/// A list of tracks: tap plays the list from that song; long-press and swipe give the usual actions.
/// Put it inside a `List`. Row ids are their offsets, which is what multi-select hands back.
struct TrackRows: View {
    let tracks: [Track]
    var numbered = false
    /// When set (playlists), rows can be removed / reordered instead of offering "Add to Playlist" on swipe.
    var onRemove: ((IndexSet) -> Void)? = nil
    var onMove: ((IndexSet, Int) -> Void)? = nil
    /// Multi-select mode: plain rows the List can check off, no tap-to-play or swipes.
    var selecting = false

    var body: some View {
        ForEach(Array(tracks.enumerated()), id: \.offset) { i, track in
            TrackItem(
                track: track,
                playList: tracks,
                index: i,
                number: numbered ? (track.trackNumber ?? i + 1) : nil,
                onRemove: removeAction(at: i),
                selecting: selecting
            )
        }
        .onDelete(perform: selecting ? nil : onRemove)
        .onMove(perform: onMove)
    }

    private func removeAction(at i: Int) -> (() -> Void)? {
        guard let onRemove else { return nil }
        return { onRemove(IndexSet(integer: i)) }
    }
}

/// One song row: tap plays `playList` from `index`; swipe and long-press give the usual actions.
/// In Select mode it's a plain row the List can check off.
struct TrackItem: View {
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var ui: MusicUIState
    let track: Track
    let playList: [Track]
    let index: Int
    var number: Int? = nil
    /// Set inside playlists: offers "Remove" instead of "Add to Playlist" on swipe.
    var onRemove: (() -> Void)? = nil
    var selecting = false

    var body: some View {
        if selecting {
            TrackRow(track: track, number: number)
        } else {
            Button {
                player.play(playList, startAt: index)
            } label: {
                TrackRow(track: track, number: number)
            }
            .buttonStyle(.plain)
            .contextMenu { menu }
            .swipeActions(edge: .leading) {
                Button { player.playNext([track]) } label: {
                    Label("Play Next", systemImage: "text.insert")
                }
                .tint(.listenAccent)
                Button { library.toggleLike([track.id]) } label: {
                    Label(track.isLiked ? "Unlike" : "Like", systemImage: track.isLiked ? "heart.slash" : "heart.fill")
                }
                .tint(.watchAccent)
            }
            .swipeActions(edge: .trailing) {
                if let onRemove {
                    Button(role: .destructive) { onRemove() } label: {
                        Label("Remove", systemImage: "minus.circle")
                    }
                } else {
                    Button { ui.addToPlaylist = TrackSelection(tracks: [track]) } label: {
                        Label("Playlist", systemImage: "text.badge.plus")
                    }
                    .tint(.indigo)
                }
            }
        }
    }

    @ViewBuilder
    private var menu: some View {
        Button { library.toggleLike([track.id]) } label: {
            Label(track.isLiked ? "Unlike" : "Like", systemImage: track.isLiked ? "heart.slash" : "heart")
        }
        Button { player.playNext([track]) } label: {
            Label("Play Next", systemImage: "text.insert")
        }
        Button { player.addToQueue([track]) } label: {
            Label("Add to Queue", systemImage: "text.append")
        }
        Button { ui.addToPlaylist = TrackSelection(tracks: [track]) } label: {
            Label("Add to Playlist…", systemImage: "music.note.list")
        }
        Button { ui.tagTracks = TrackSelection(tracks: [track]) } label: {
            Label(track.tagList.isEmpty ? "Tags…" : "Tags: " + track.tagList.joined(separator: ", "), systemImage: "tag")
        }
        SongColourMenu(tracks: [library.track(track.id) ?? track])
        Button { ui.editTracks = TrackSelection(tracks: [track]) } label: {
            Label("Edit Info…", systemImage: "pencil")
        }
        Button { ui.songInfo = track } label: {
            Label("Song Info", systemImage: "info.circle")
        }
        if let onRemove {
            Button(role: .destructive) { onRemove() } label: {
                Label("Remove from Playlist", systemImage: "minus.circle")
            }
        }
        Button(role: .destructive) { ui.confirmDelete = TrackSelection(tracks: [track]) } label: {
            Label("Delete from Phone", systemImage: "trash")
        }
    }
}

/// The "Play" / "Shuffle" pair at the top of song lists.
struct PlayShuffleHeader: View {
    @EnvironmentObject private var player: PlayerController
    let tracks: [Track]

    var body: some View {
        HStack(spacing: 12) {
            pill("Play", symbol: "play.fill") { Haptics.tap(); player.play(tracks, startAt: 0, shuffled: false) }
            pill("Shuffle", symbol: "shuffle") { Haptics.tap(); player.play(tracks, shuffled: true) }
        }
        .disabled(tracks.isEmpty)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 12, trailing: 16))
    }

    private func pill(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.headline)
                .foregroundStyle(Color.listenAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// Mini player pinned above the tab bar; tap to open Now Playing.
struct MiniPlayerBar: View {
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var ui: MusicUIState
    @AppStorage("artMode") private var artMode: ArtMode = .visualizer
    @AppStorage("visualizerStyle") private var visualizerStyle: VisualizerStyle = .sphere

    var body: some View {
        if let track = player.current, !ui.isSelecting {
            HStack(spacing: 12) {
                if artMode == .visualizer {
                    LiveVisualizer(style: visualizerStyle, seed: ArtSeed.of(track.id), detailed: false)
                        .background(Color.black)
                        .frame(width: 42, height: 42)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    ArtworkView(track: track, size: 42, corner: 6)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(player.status ?? track.artist)
                        .font(.caption)
                        .foregroundStyle(player.status == nil ? Color.secondary : Color.watchAccent)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button { Haptics.tap(); player.previous() } label: {
                    Image(systemName: "backward.fill")
                        .font(.title3)
                        .frame(width: 36, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Previous")
                Button { Haptics.tap(); player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 36, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button { Haptics.tap(); player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.title3)
                        .frame(width: 36, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Next")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .bottom) {
                GeometryReader { geo in
                    Capsule()
                        .fill(Color.listenAccent)
                        .frame(width: geo.size.width * progress, height: 2)
                }
                .frame(height: 2)
                .padding(.horizontal, 14)
            }
            .contentShape(Rectangle())
            .onTapGesture { ui.showNowPlaying = true }
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { ui.miniBarTop = geo.frame(in: .global).minY }
                        .onChange(of: geo.frame(in: .global).minY) { ui.miniBarTop = $0 }
                }
            )
        }
    }

    private var progress: CGFloat {
        guard player.duration > 0 else { return 0 }
        return CGFloat(min(1, max(0, player.currentTime / player.duration)))
    }
}

struct PlaylistRow: View {
    @EnvironmentObject private var library: MusicLibrary
    let playlist: Playlist

    var body: some View {
        let tracks = library.tracks(in: playlist)
        HStack(spacing: 12) {
            ArtworkView(track: tracks.first(where: \.hasArtwork) ?? tracks.first, seed: ArtSeed.of(playlist.id), style: .sphere, size: 54, corner: 8, allowLive: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text("\(tracks.count) song\(tracks.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

/// System AirPlay / Bluetooth output picker.
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .secondaryLabel
        view.activeTintColor = UIColor(Color.listenAccent)
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

private struct ShowsTempoKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Song rows show tempo and key instead of the album (lists sorted by tempo or key).
    var showsTempo: Bool {
        get { self[ShowsTempoKey.self] }
        set { self[ShowsTempoKey.self] = newValue }
    }
}