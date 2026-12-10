import SwiftUI

/// A little Wisp that floats over Browse and Watch while a song is loaded, glowing in the song's colour.
/// Tap it for play / pause / skip without leaving the section; drag it to either edge.
struct WispBubble: View {
    static let enabledKey = "wispBubble"

    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: PlayerController
    @AppStorage("orbLook") private var lookRaw = OrbLook.spark.rawValue
    @AppStorage("orbName") private var name = "Wisp"
    @AppStorage(WispBubble.enabledKey) private var enabled = true
    @AppStorage("orbEnabled") private var orbEnabled = true
    /// Which edge it sits on, and how far down the screen (0 = top, 1 = bottom).
    @AppStorage("wispBubbleLeft") private var onLeft = false
    @AppStorage("wispBubbleY") private var yFraction = 0.62

    let onOpenListen: () -> Void

    @State private var open = false
    @State private var drag: CGSize = .zero
    @State private var dragging = false
    @State private var pokedAt = Date.distantPast
    /// Hidden for this song only ("Hide" in the card); it comes back with the next song.
    @State private var hiddenFor: UUID?

    private let size: CGFloat = 58

    var body: some View {
        if enabled, orbEnabled, let track = player.current, hiddenFor != track.id {
            GeometryReader { geo in
                bubbleLayer(track: track, geo: geo)
            }
            .transition(.scale.combined(with: .opacity))
        }
    }

    private func bubbleLayer(track: Track, geo: GeometryProxy) -> some View {
        let stats = OrbStats.compute(history: history, library: library)
        let look = OrbLook(rawValue: lookRaw) ?? .spark
        let hue = OrbSongColour.hue(player: player) ?? stats.hue
        let margin: CGFloat = 8
        let top = geo.safeAreaInsets.top + 60
        let bottom = geo.size.height - geo.safeAreaInsets.bottom - 90
        let y = min(bottom, max(top, top + (bottom - top) * yFraction))
        let x = onLeft ? margin + size / 2 : geo.size.width - margin - size / 2

        return ZStack(alignment: .topLeading) {
            // Tapping outside the card closes it.
            if open {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { open = false } }
            }

            if open {
                card(track: track, hue: hue)
                    .frame(width: min(300, geo.size.width - size - 40))
                    .position(x: onLeft ? x + size / 2 + 12 + min(300, geo.size.width - size - 40) / 2
                                        : x - size / 2 - 12 - min(300, geo.size.width - size - 40) / 2,
                              y: y)
                    .transition(.scale(scale: 0.6, anchor: onLeft ? .leading : .trailing).combined(with: .opacity))
            }

            bubble(stats: stats, look: look, hue: hue)
                .position(x: x + drag.width, y: y + drag.height)
                .gesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { value in
                            dragging = true
                            if open { withAnimation(.easeOut(duration: 0.15)) { open = false } }
                            drag = value.translation
                        }
                        .onEnded { value in
                            let endX = x + value.translation.width
                            let endY = y + value.translation.height
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                                onLeft = endX < geo.size.width / 2
                                yFraction = Double(min(1, max(0, (endY - top) / max(1, bottom - top))))
                                drag = .zero
                            }
                            Haptics.tap()
                            DispatchQueue.main.async { dragging = false }
                        }
                )
                .simultaneousGesture(
                    TapGesture().onEnded {
                        guard !dragging else { return }
                        Haptics.tap()
                        pokedAt = Date()
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) { open.toggle() }
                    }
                )
                .accessibilityLabel("\(name), now playing \(track.title)")
                .accessibilityHint("Shows play, pause and skip")
        }
    }

    private func bubble(stats: OrbStats, look: OrbLook, hue: Double) -> some View {
        ZStack {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(Circle().fill(Color(hue: hue, saturation: 0.6, brightness: 0.35).opacity(0.55)))
                .overlay(Circle().stroke(Color(hue: hue, saturation: 0.55, brightness: 1).opacity(player.isPlaying ? 0.8 : 0.35), lineWidth: 1.5))
                .shadow(color: Color(hue: hue, saturation: 0.8, brightness: 1).opacity(player.isPlaying ? 0.55 : 0.2), radius: 10)
            OrbView(stats: stats, look: look, playing: player.isPlaying, pokedAt: pokedAt,
                    weather: OrbWeather.current(player: player, library: library),
                    songHue: OrbSongColour.hue(player: player), tempo: player.isPlaying ? player.speed : 1)
                .frame(width: size * 0.82, height: size * 0.82)
                .opacity(player.isPlaying ? 1 : 0.7)
        }
        .frame(width: size, height: size)
        .scaleEffect(dragging ? 1.12 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: dragging)
        .contentShape(Circle())
    }

    private func card(track: Track, hue: Double) -> some View {
        let accent = Color(hue: hue, saturation: 0.55, brightness: 1)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ArtworkView(track: track, size: 44, corner: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 0) {
                transport("backward.fill") { player.previous() }
                transport(player.isPlaying ? "pause.fill" : "play.fill", big: true) { player.togglePlayPause() }
                transport("forward.fill") { player.next() }
            }
            .foregroundStyle(accent)

            HStack(spacing: 8) {
                Button {
                    Haptics.tap()
                    open = false
                    onOpenListen()
                } label: {
                    Label("Open Listen", systemImage: "music.note")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .foregroundStyle(Color.black)
                        .background(Capsule().fill(accent))
                }
                Button {
                    Haptics.tap()
                    withAnimation(.easeOut(duration: 0.2)) {
                        open = false
                        hiddenFor = track.id
                    }
                } label: {
                    Text("Hide")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .foregroundStyle(.white)
                        .background(Capsule().fill(Color.white.opacity(0.14)))
                }
                .accessibilityHint("Hides \(name) until the next song")
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(hue: hue, saturation: 0.6, brightness: 0.25).opacity(0.5)))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(accent.opacity(0.4), lineWidth: 1))
        )
        .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
        .environment(\.colorScheme, .dark)
    }

    private func transport(_ symbol: String, big: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Image(systemName: symbol)
                .font(big ? .title2 : .title3)
                .frame(maxWidth: .infinity, minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
