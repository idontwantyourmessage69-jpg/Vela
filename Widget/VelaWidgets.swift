import AppIntents
import SwiftUI
import WidgetKit

@main
struct VelaWidgets: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        QuickPlayWidget()
        OrbWidget()
        NowPlayingLiveActivity()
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
    /// The song's own colour first (like the visualizer), then the mood colour, then the theme.
    var accentColor: Color {
        if let songHue { return Color(hue: songHue, saturation: 0.62, brightness: 1) }
        if let hue { return Color(hue: hue, saturation: 0.6, brightness: 1) }
        guard accent.count == 3 else { return .purple }
        return Color(red: accent[0], green: accent[1], blue: accent[2])
    }
}

/// Dark background with a glow in the song's colour behind the art, plus the blurred picture.
struct WidgetBackdrop: View {
    let accent: Color
    let artwork: UIImage?
    var glowCenter: UnitPoint = .topLeading
    var lit = true

    var body: some View {
        ZStack {
            Color(white: 0.05)
            LinearGradient(colors: [accent.opacity(lit ? 0.45 : 0.18), Color(white: 0.05)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [accent.opacity(lit ? 0.75 : 0.25), accent.opacity(0)],
                           center: glowCenter, startRadius: 4, endRadius: 170)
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

/// The picture in a circle with a ring round it that fills as the song plays (iOS animates it live).
struct RingArt: View {
    let state: WidgetNowPlaying
    let artwork: UIImage?
    let size: CGFloat

    var body: some View {
        let ring = size + 12
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.14), lineWidth: 3)
                .frame(width: ring, height: ring)
            if state.isPlaying, state.duration > 0, state.endDate > Date() {
                ProgressView(timerInterval: state.startDate...state.endDate, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .progressViewStyle(.circular)
                .tint(state.accentColor)
                .labelsHidden()
                .frame(width: ring, height: ring)
            } else {
                Circle()
                    .trim(from: 0, to: state.duration > 0 ? min(1, state.elapsed / state.duration) : 0)
                    .stroke(state.accentColor.opacity(0.7), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: ring, height: ring)
            }
            art
                .frame(width: size, height: size)
                .clipShape(Circle())
                .saturation(state.artIsIcon == true && !state.isPlaying ? 0.1 : 1)
                .brightness(state.artIsIcon == true && !state.isPlaying ? -0.1 : 0)
                .shadow(color: state.accentColor.opacity(state.isPlaying ? 0.8 : 0.2), radius: state.isPlaying ? 12 : 4)
        }
        .frame(width: ring + 4, height: ring + 4)
    }

    @ViewBuilder private var art: some View {
        if let artwork {
            Image(uiImage: artwork).resizable().scaledToFill()
        } else {
            ZStack {
                LinearGradient(colors: [state.accentColor, state.accentColor.opacity(0.35)], startPoint: .top, endPoint: .bottom)
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
            }
        }
    }
}

/// "122 BPM · 8A" with a five-step energy meter.
struct TempoChip: View {
    let state: WidgetNowPlaying

    var body: some View {
        if let tempo = state.tempo {
            HStack(spacing: 5) {
                Text(tempo)
                    .font(.system(size: 10, weight: .bold))
                    .monospacedDigit()
                    .lineLimit(1)
                if let energy = state.energy {
                    EnergyMeter(energy: energy, color: state.accentColor)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.white.opacity(0.13)))
        }
    }
}

struct EnergyMeter: View {
    let energy: Double
    let color: Color

    var body: some View {
        let filled = Int((max(0, min(1, energy)) * 5).rounded())
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(0..<5, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i < max(filled, 1) ? color : Color.white.opacity(0.22))
                    .frame(width: 2.5, height: CGFloat(4 + i * 2))
            }
        }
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
                .contentTransition(.symbolEffect(.replace))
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
            NowPlayingEntryView(entry: entry)
        }
        .configurationDisplayName("Now Playing")
        .description("The song playing in Vela, with play, pause and skip.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct NowPlayingView: View {
    let entry: VelaEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let state = entry.state
        let accent = state?.accentColor ?? .purple
        let lit = state?.isPlaying ?? false
        Group {
            if let state, state.hasTrack {
                if family == .systemMedium { medium(state) } else { small(state) }
            } else {
                empty(accent: accent, linked: entry.linked)
            }
        }
        .foregroundStyle(.white)
        .containerBackground(for: .widget) {
            WidgetBackdrop(accent: accent, artwork: entry.artwork,
                           glowCenter: family == .systemMedium ? UnitPoint(x: 0.2, y: 0.5) : UnitPoint(x: 0.22, y: 0.22),
                           lit: lit)
        }
        .widgetURL(URL(string: "vela://listen"))
    }

    /// Title and artist; slides in from below when the song changes.
    private func titles(_ state: WidgetNowPlaying, big: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(state.title)
                .font(big ? .headline : .subheadline.weight(.bold))
                .lineLimit(big ? 2 : 1)
            Text(state.artist)
                .font(big ? .subheadline : .caption)
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
        }
        .id(state.trackID)
        .transition(.push(from: .bottom))
    }

    private func small(_ state: WidgetNowPlaying) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 0) {
                RingArt(state: state, artwork: entry.artwork, size: 42)
                    .id(state.trackID)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                Spacer(minLength: 4)
                VStack(spacing: 6) {
                    ControlButton(intent: TogglePlaybackIntent(), symbol: state.isPlaying ? "pause.fill" : "play.fill",
                                  size: 12, filled: true, accent: state.accentColor)
                    ControlButton(intent: NextTrackIntent(), symbol: "forward.fill", size: 12)
                }
            }
            Spacer(minLength: 0)
            titles(state, big: false)
            TempoChip(state: state)
        }
    }

    private func medium(_ state: WidgetNowPlaying) -> some View {
        HStack(spacing: 14) {
            RingArt(state: state, artwork: entry.artwork, size: 108)
                .id(state.trackID)
                .transition(.scale(scale: 0.7).combined(with: .opacity))
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(state.isPlaying ? "NOW PLAYING" : "PAUSED")
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(state.accentColor)
                        .contentTransition(.interpolate)
                    Spacer(minLength: 0)
                }
                titles(state, big: true)
                TempoChip(state: state)
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    ControlButton(intent: PreviousTrackIntent(), symbol: "backward.fill", size: 14)
                    Spacer()
                    ControlButton(intent: TogglePlaybackIntent(), symbol: state.isPlaying ? "pause.fill" : "play.fill",
                                  size: 16, filled: true, accent: state.accentColor)
                    Spacer()
                    ControlButton(intent: NextTrackIntent(), symbol: "forward.fill", size: 14)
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


// MARK: - Pet orb

struct OrbEntry: TimelineEntry {
    let date: Date
    let state: OrbWidgetState?
    let playing: Bool
    /// Moment of its idle animation to draw, so it looks a little different each hour.
    let pose: Double
}

struct OrbProvider: TimelineProvider {
    func placeholder(in context: Context) -> OrbEntry {
        var stats = OrbStats()
        stats.streak = 5
        stats.longestStreak = 9
        stats.hue = 0.78
        stats.asleep = false
        stats.playedToday = true
        return OrbEntry(date: Date(), state: OrbWidgetState(name: "Wisp", look: "ringed", stats: stats, updated: Date()),
                        playing: false, pose: 3)
    }

    func getSnapshot(in context: Context, completion: @escaping (OrbEntry) -> Void) {
        if WidgetShared.readOrb() == nil { completion(placeholder(in: context)) } else { completion(entries(from: Date()).first!) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<OrbEntry>) -> Void) {
        completion(Timeline(entries: entries(from: Date()), policy: .atEnd))
    }

    /// One picture an hour for the next 12 hours; it falls asleep on time even if Vela isn't opened.
    private func entries(from start: Date) -> [OrbEntry] {
        let state = WidgetShared.readOrb()
        let playing = WidgetShared.read()?.isPlaying ?? false
        return (0..<12).map { hour in
            let date = start.addingTimeInterval(Double(hour) * 3600)
            var adjusted = state
            if let lastHeard = state?.stats.lastHeard {
                adjusted?.stats.asleep = date.timeIntervalSince(lastHeard) > 36 * 3600
                adjusted?.stats.playedToday = Calendar.current.isDate(lastHeard, inSameDayAs: date)
            }
            return OrbEntry(date: date, state: adjusted, playing: playing && hour == 0, pose: Double(hour) * 1.7 + 0.4)
        }
    }
}

struct OrbWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetShared.orbKind, provider: OrbProvider()) { entry in
            OrbEntryView(entry: entry)
        }
        .configurationDisplayName("Pet Orb")
        .description("Your orb: glowing, dancing or asleep, depending on your listening.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct OrbWidgetView: View {
    let entry: OrbEntry
    @Environment(\.widgetFamily) private var family

    private var stats: OrbStats { entry.state?.stats ?? OrbStats() }
    private var name: String { entry.state?.name ?? "Your orb" }
    private var glow: Color { Color(hue: (entry.playing ? entry.state?.songHue : nil) ?? stats.hue, saturation: stats.asleep ? 0.25 : 0.65, brightness: 1) }

    var body: some View {
        Group {
            if entry.state == nil {
                VStack(spacing: 6) {
                    Image(systemName: "sparkles").font(.title2).foregroundStyle(.purple)
                    Text("Open Vela to wake your orb")
                        .font(.caption.weight(.semibold))
                        .multilineTextAlignment(.center)
                }
            } else if family == .systemMedium {
                HStack(spacing: 12) {
                    orb.frame(width: 128, height: 128)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(.headline)
                        Text(status).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(2)
                        Spacer(minLength: 0)
                        HStack(spacing: 12) {
                            fact("flame.fill", "\(stats.streak)", "streak")
                            fact("clock.fill", String(format: "%.0f", stats.totalHours), "hours")
                        }
                        Text(stats.stageName.uppercased())
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(glow)
                    }
                    Spacer(minLength: 0)
                }
            } else {
                VStack(spacing: 2) {
                    orb.frame(maxWidth: .infinity, maxHeight: .infinity)
                    Text(name).font(.caption.weight(.bold)).lineLimit(1)
                    Text(shortStatus).font(.caption2).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
            }
        }
        .foregroundStyle(.white)
        .containerBackground(for: .widget) {
            ZStack {
                Color(white: 0.04)
                RadialGradient(colors: [glow.opacity(stats.asleep ? 0.15 : 0.4), .clear],
                               center: family == .systemMedium ? UnitPoint(x: 0.22, y: 0.5) : UnitPoint(x: 0.5, y: 0.4),
                               startRadius: 5, endRadius: 140)
            }
        }
        .widgetURL(URL(string: "vela://home"))
    }

    private var orb: some View {
        OrbView(stats: stats, look: OrbLook(rawValue: entry.state?.look ?? "") ?? .spark,
                playing: entry.playing, animated: false, stillTime: entry.pose,
                weather: entry.playing ? (entry.state?.weather ?? .none) : .none,
                songHue: entry.playing ? entry.state?.songHue : nil)
    }

    private var status: String {
        if let age = stats.birthdayAge(on: entry.date) { return "It\u{2019}s \(name)\u{2019}s \(orbOrdinal(age)) birthday! \u{1F382}" }
        if entry.playing { return "\(name) is \((entry.state?.weather ?? .none).doing)" }
        if stats.asleep { return "\(name) is asleep. Play something to wake it." }
        if stats.streak > 0 { return "\(name) is glowing on a \(stats.streak)-day streak" }
        return "\(name) is waiting for a song today"
    }

    private var shortStatus: String {
        if stats.birthdayAge(on: entry.date) != nil { return "Birthday! \u{1F382}" }
        if entry.playing { return "Dancing" }
        if stats.asleep { return "Asleep" }
        return stats.streak > 0 ? "\(stats.streak)-day streak" : "Waiting for music"
    }

    private func fact(_ symbol: String, _ value: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.caption2).foregroundStyle(glow)
            Text(value).font(.subheadline.weight(.bold)).monospacedDigit()
            Text(label).font(.caption2).foregroundStyle(.white.opacity(0.6))
        }
    }
}