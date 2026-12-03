import SwiftUI

/// Full-screen player: artwork (or the queue), scrubber, transport, shuffle/repeat, AirPlay.
struct NowPlayingView: View {
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var showQueue = false
    @State private var addTarget: TrackSelection?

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
            AddToPlaylistSheet(tracks: selection.tracks)
        }
    }

    private func content(for track: Track) -> some View {
        VStack(spacing: 0) {
            header(for: track)

            Group {
                if showQueue {
                    QueueList()
                } else {
                    ArtworkView(track: track, corner: 14)
                        .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
                        .scaleEffect(player.isPlaying ? 1 : 0.86)
                        .animation(.spring(response: 0.45, dampingFraction: 0.75), value: player.isPlaying)
                        .padding(.vertical, 16)
                }
            }
            .frame(maxHeight: .infinity)

            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title)
                        .font(.title2.bold())
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 8)

            scrubber
                .padding(.top, 18)

            transport
                .padding(.top, 14)

            HStack {
                AirPlayButton()
                    .frame(width: 44, height: 44)
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) { showQueue.toggle() }
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.title3)
                        .foregroundStyle(showQueue ? Color.listenAccent : Color.secondary)
                        .frame(width: 44, height: 44)
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 8)
        }
        .padding(.horizontal, 24)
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
                Text(showQueue ? "Up Next" : "Now Playing")
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                Text(track.album)
                    .font(.footnote)
                    .lineLimit(1)
            }
            Spacer()
            Menu {
                Button { addTarget = TrackSelection(tracks: [track]) } label: {
                    Label("Add to Playlist…", systemImage: "music.note.list")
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
            Button { player.toggleShuffle() } label: {
                Image(systemName: "shuffle")
                    .font(.title3)
                    .foregroundStyle(player.shuffleOn ? Color.listenAccent : Color.secondary)
                    .frame(width: 44, height: 44)
            }
            Spacer()
            Button { player.previous() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 30))
                    .frame(width: 60, height: 60)
            }
            Spacer()
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 76))
                    .symbolRenderingMode(.hierarchical)
            }
            Spacer()
            Button { player.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 30))
                    .frame(width: 60, height: 60)
            }
            Spacer()
            Button { player.cycleRepeat() } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.title3)
                    .foregroundStyle(player.repeatMode == .off ? Color.secondary : Color.listenAccent)
                    .frame(width: 44, height: 44)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    /// Blurred cover art behind everything, darkened so text stays readable.
    private var background: some View {
        Color.black
            .overlay {
                if let track = player.current, let image = library.artwork(for: track) {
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

/// The queue, shown in place of the artwork. Swipe to remove, drag to reorder.
struct QueueList: View {
    @EnvironmentObject private var player: PlayerController

    var body: some View {
        List {
            if let current = player.current {
                Section("Now Playing") {
                    TrackRow(track: current)
                        .listRowBackground(Color.clear)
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
