import AVKit
import SwiftUI

/// Square cover art, or a placeholder when the file has none.
struct ArtworkView: View {
    @EnvironmentObject private var library: MusicLibrary
    let track: Track?
    /// nil = fill the available width.
    var size: CGFloat? = nil
    var corner: CGFloat = 8

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let track, let image = library.artwork(for: track) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        LinearGradient(
                            colors: [Color(white: 0.24), Color(white: 0.12)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                        Image(systemName: "music.note")
                            .font(.system(size: (size ?? 160) * 0.38, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.35))
                    }
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

struct TrackRow: View {
    @EnvironmentObject private var player: PlayerController
    let track: Track
    /// Shows a track number instead of artwork (album view).
    var number: Int? = nil

    var body: some View {
        let isCurrent = player.current?.id == track.id
        HStack(spacing: 12) {
            if let number {
                Text("\(number)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 26)
            } else {
                ArtworkView(track: track, size: 46, corner: 6)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .lineLimit(1)
                    .foregroundStyle(isCurrent ? Color.listenAccent : Color.primary)
                Text(number == nil ? "\(track.artist) · \(track.album)" : track.artist)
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
            Text(TimeFormat.clock(track.duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}

/// A list of tracks: tap plays the list from that song; long-press and swipe give the usual actions.
/// Put it inside a `List`.
struct TrackRows: View {
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var ui: MusicUIState
    let tracks: [Track]
    var numbered = false
    /// When set (playlists), rows can be removed / reordered instead of offering "Add to Playlist" on swipe.
    var onRemove: ((IndexSet) -> Void)? = nil
    var onMove: ((IndexSet, Int) -> Void)? = nil

    var body: some View {
        ForEach(Array(tracks.enumerated()), id: \.offset) { i, track in
            Button {
                player.play(tracks, startAt: i)
            } label: {
                TrackRow(track: track, number: numbered ? (track.trackNumber ?? i + 1) : nil)
            }
            .buttonStyle(.plain)
            .contextMenu { menu(for: track, at: i) }
            .swipeActions(edge: .leading) {
                Button { player.playNext([track]) } label: {
                    Label("Play Next", systemImage: "text.insert")
                }
                .tint(.listenAccent)
            }
            .swipeActions(edge: .trailing) {
                if let onRemove {
                    Button(role: .destructive) { onRemove(IndexSet(integer: i)) } label: {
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
        .onDelete(perform: onRemove)
        .onMove(perform: onMove)
    }

    @ViewBuilder
    private func menu(for track: Track, at i: Int) -> some View {
        Button { player.playNext([track]) } label: {
            Label("Play Next", systemImage: "text.insert")
        }
        Button { player.addToQueue([track]) } label: {
            Label("Add to Queue", systemImage: "text.append")
        }
        Button { ui.addToPlaylist = TrackSelection(tracks: [track]) } label: {
            Label("Add to Playlist…", systemImage: "music.note.list")
        }
        if let onRemove {
            Button(role: .destructive) { onRemove(IndexSet(integer: i)) } label: {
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
            pill("Play", symbol: "play.fill") { player.play(tracks, startAt: 0, shuffled: false) }
            pill("Shuffle", symbol: "shuffle") { player.play(tracks, shuffled: true) }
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

    var body: some View {
        if let track = player.current {
            HStack(spacing: 12) {
                ArtworkView(track: track, size: 42, corner: 6)
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.title3)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
            ArtworkView(track: tracks.first(where: \.hasArtwork) ?? tracks.first, size: 54, corner: 8)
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
