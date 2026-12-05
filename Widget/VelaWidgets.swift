import AppIntents
import SwiftUI
import WidgetKit

@main
struct VelaWidgets: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        QuickPlayWidget()
    }
}

// MARK: - Timeline

struct VelaEntry: TimelineEntry {
    let date: Date
    let state: WidgetNowPlaying?
    let artwork: UIImage?
    /// false = the widget can't reach Vela's shared folder (App Group missing after signing).
    var linked = true
}

struct VelaProvider: TimelineProvider {
    func placeholder(in context: Context) -> VelaEntry {
        VelaEntry(date: Date(), state: .sample, artwork: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (VelaEntry) -> Void) {
        completion(context.isPreview && WidgetShared.read() == nil ? placeholder(in: context) : entry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<VelaEntry>) -> Void) {
        // Vela asks for a redraw whenever something changes, so no schedule is needed.
        completion(Timeline(entries: [entry()], policy: .never))
    }

    private func entry() -> VelaEntry {
        guard WidgetShared.container != nil else {
            return VelaEntry(date: Date(), state: nil, artwork: nil, linked: false)
        }
        WidgetShared.markWidgetSeen()
        let state = WidgetShared.read()
        var art: UIImage?
        if state?.hasArtwork == true, let url = WidgetShared.artworkURL {
            art = UIImage(contentsOfFile: url.path)
        }
        return VelaEntry(date: Date(), state: state, artwork: art)
    }
}

// MARK: - Look

extension WidgetNowPlaying {
    var accentColor: Color {
        if let hue { return Color(hue: hue, saturation: 0.6, brightness: 1) }
        guard accent.count == 3 else { return .purple }
        return Color(red: accent[0], green: accent[1], blue: accent[2])
    }
}

/// Dark background tinted with the accent, or the blurred cover when there is one.
struct WidgetBackdrop: View {
    let accent: Color
    let artwork: UIImage?

    var body: some View {
        ZStack {
            LinearGradient(colors: [accent.opacity(0.55), Color(white: 0.06)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if let artwork {
                Image(uiImage: artwork)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 24)
                    .opacity(0.55)
            }
            Color.black.opacity(0.35)
        }
    }
}

struct CoverArt: View {
    let artwork: UIImage?
    let accent: Color
    let size: CGFloat

    var body: some View {
        Group {
            if let artwork {
                Image(uiImage: artwork).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [accent, accent.opacity(0.35)], startPoint: .top, endPoint: .bottom)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.42, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.18, style: .continuous))
    }
}

struct SongProgress: View {
    let state: WidgetNowPlaying

    var body: some View {
        Group {
            if state.isPlaying, state.duration > 0, state.endDate > Date() {
                ProgressView(timerInterval: state.startDate...state.endDate, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
            } else {
                ProgressView(value: min(state.elapsed, max(state.duration, 1)), total: max(state.duration, 1))
            }
        }
        .progressViewStyle(.linear)
        .tint(state.accentColor)
        .labelsHidden()
    }
}

struct ControlButton<I: AppIntent>: View {
    let intent: I
    let symbol: String
    var size: CGFloat = 17
    var filled = false
    var accent: Color = .white

    var body: some View {
        Button(intent: intent) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(filled ? Color.black : Color.white)
                .frame(width: size * 2.2, height: size * 2.2)
                .background(Circle().fill(filled ? accent : Color.white.opacity(0.14)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Now Playing

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetShared.nowPlayingKind, provider: VelaProvider()) { entry in
            NowPlayingView(entry: entry)
        }
        .configurationDisplayName("Now Playing")
        .description("The song playing in Vela, with play, pause and skip.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct NowPlayingView: View {
    let entry: VelaEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let state = entry.state
        let accent = state?.accentColor ?? .purple
        Group {
            if let state, state.hasTrack {
                if family == .systemMedium { medium(state) } else { small(state) }
            } else {
                empty(accent: accent, linked: entry.linked)
            }
        }
        .foregroundStyle(.white)
        .containerBackground(for: .widget) {
            WidgetBackdrop(accent: accent, artwork: entry.artwork)
        }
        .widgetURL(URL(string: "vela://listen"))
    }

    private func small(_ state: WidgetNowPlaying) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                CoverArt(artwork: entry.artwork, accent: state.accentColor, size: 46)
                Spacer()
                Image(systemName: state.isPlaying ? "waveform" : "pause.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(state.accentColor)
            }
            Spacer(minLength: 0)
            Text(state.title)
                .font(.subheadline.weight(.bold))
                .lineLimit(1)
            Text(state.artist)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
            SongProgress(state: state)
            HStack {
                ControlButton(intent: TogglePlaybackIntent(), symbol: state.isPlaying ? "pause.fill" : "play.fill",
                              size: 15, filled: true, accent: state.accentColor)
                Spacer()
                ControlButton(intent: NextTrackIntent(), symbol: "forward.fill", size: 15)
            }
        }
    }

    private func medium(_ state: WidgetNowPlaying) -> some View {
        HStack(spacing: 14) {
            CoverArt(artwork: entry.artwork, accent: state.accentColor, size: 118)
            VStack(alignment: .leading, spacing: 5) {
                Text(state.isPlaying ? "NOW PLAYING" : "PAUSED")
                    .font(.caption2.weight(.heavy))
                    .foregroundStyle(state.accentColor)
                Text(state.title)
                    .font(.headline)
                    .lineLimit(2)
                Text(state.artist)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                Spacer(minLength: 0)
                SongProgress(state: state)
                HStack(spacing: 0) {
                    ControlButton(intent: PreviousTrackIntent(), symbol: "backward.fill", size: 15)
                    Spacer()
                    ControlButton(intent: TogglePlaybackIntent(), symbol: state.isPlaying ? "pause.fill" : "play.fill",
                                  size: 17, filled: true, accent: state.accentColor)
                    Spacer()
                    ControlButton(intent: NextTrackIntent(), symbol: "forward.fill", size: 15)
                }
            }
        }
    }

    private func empty(accent: Color, linked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "music.note")
                .font(.title2.weight(.bold))
                .foregroundStyle(accent)
            Spacer(minLength: 0)
            Text(linked ? "Nothing playing" : "Can't see Vela")
                .font(.subheadline.weight(.bold))
            if !linked {
                Text("Open Vela › Settings › Diagnostics")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.7))
            }
            Button(intent: ShuffleAllIntent()) {
                Label("Shuffle All", systemImage: "shuffle")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(accent))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Quick Play

struct QuickPlayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetShared.quickPlayKind, provider: VelaProvider()) { entry in
            QuickPlayView(entry: entry)
        }
        .configurationDisplayName("Quick Play")
        .description("Start your liked songs or shuffle everything with one tap.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct QuickPlayView: View {
    let entry: VelaEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let accent = entry.state?.accentColor ?? .purple
        let layout = family == .systemMedium ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 8))
        layout {
            tile(intent: PlayLikedIntent(), symbol: "heart.fill", title: "Play Liked",
                 detail: entry.state.map { count($0.likedCount) }, accent: accent)
            tile(intent: ShuffleAllIntent(), symbol: "shuffle", title: "Shuffle All",
                 detail: entry.state.map { count($0.songCount) }, accent: accent)
        }
        .foregroundStyle(.white)
        .containerBackground(for: .widget) {
            WidgetBackdrop(accent: accent, artwork: nil)
        }
        .widgetURL(URL(string: "vela://listen"))
    }

    private func count(_ n: Int) -> String { "\(n) song\(n == 1 ? "" : "s")" }

    private func tile<I: AppIntent>(intent: I, symbol: String, title: String, detail: String?, accent: Color) -> some View {
        Button(intent: intent) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(accent))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                    if let detail, family == .systemMedium {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.65))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }
}
