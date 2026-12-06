import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

// Lock Screen widgets (Now Playing and Pet Orb) and the Now Playing Live Activity.

// MARK: - Picking the right view per size

struct NowPlayingEntryView: View {
    let entry: VelaEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular, .accessoryRectangular, .accessoryInline:
            NowPlayingAccessory(entry: entry)
        default:
            NowPlayingView(entry: entry)
        }
    }
}

struct OrbEntryView: View {
    let entry: OrbEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular, .accessoryRectangular, .accessoryInline:
            OrbAccessory(entry: entry)
        default:
            OrbWidgetView(entry: entry)
        }
    }
}

// MARK: - Now Playing on the Lock Screen

struct NowPlayingAccessory: View {
    let entry: VelaEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if let state = entry.state, state.hasTrack {
                switch family {
                case .accessoryCircular: circular(state)
                case .accessoryInline: Text("\u{266B} \(state.title) \u{2013} \(state.artist)")
                default: rectangular(state)
                }
            } else {
                switch family {
                case .accessoryInline: Text("\u{266B} Nothing playing")
                case .accessoryCircular:
                    ZStack {
                        AccessoryWidgetBackground()
                        Image(systemName: "music.note").font(.title3)
                    }
                default:
                    VStack(alignment: .leading) {
                        Text("Vela").font(.headline)
                        Text("Nothing playing").font(.caption)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .containerBackground(for: .widget) { Color.clear }
        .widgetURL(URL(string: "vela://listen"))
    }

    private func range(_ state: WidgetNowPlaying) -> ClosedRange<Date> {
        let start = state.startDate
        return start...start.addingTimeInterval(max(1, state.duration))
    }

    private func circular(_ state: WidgetNowPlaying) -> some View {
        ZStack {
            AccessoryWidgetBackground()
            if state.isPlaying {
                ProgressView(timerInterval: range(state), countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .progressViewStyle(.circular)
            } else {
                ProgressView(value: min(state.elapsed, max(1, state.duration)), total: max(1, state.duration))
                    .progressViewStyle(.circular)
            }
            Button(intent: TogglePlaybackIntent()) {
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .bold))
            }
            .buttonStyle(.plain)
        }
    }

    private func rectangular(_ state: WidgetNowPlaying) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: state.isPlaying ? "waveform" : "pause.fill").font(.caption2)
                Text(state.title).font(.headline).lineLimit(1)
            }
            Text(state.artist).font(.caption).lineLimit(1)
            if state.isPlaying {
                ProgressView(timerInterval: range(state), countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
            } else {
                ProgressView(value: min(state.elapsed, max(1, state.duration)), total: max(1, state.duration))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Pet Orb on the Lock Screen

struct OrbAccessory: View {
    let entry: OrbEntry
    @Environment(\.widgetFamily) private var family

    private var stats: OrbStats { entry.state?.stats ?? OrbStats() }
    private var name: String { entry.state?.name ?? "Your orb" }

    private var shortStatus: String {
        if stats.birthdayAge(on: entry.date) != nil { return "Birthday! \u{1F382}" }
        if entry.playing { return (entry.state?.weather ?? .none) == .none ? "Dancing" : (entry.state?.weather ?? .none).doing.capitalized }
        if stats.asleep { return "Asleep" }
        return stats.streak > 0 ? "\(stats.streak)-day streak" : "Waiting for music"
    }

    private var orb: some View {
        OrbView(stats: stats, look: OrbLook(rawValue: entry.state?.look ?? "") ?? .spark,
                playing: entry.playing, animated: false, stillTime: entry.pose,
                weather: entry.playing ? (entry.state?.weather ?? .none) : .none,
                songHue: entry.playing ? entry.state?.songHue : nil)
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryInline:
                Text("\(stats.asleep && !entry.playing ? "\u{1F4A4}" : "\u{2728}") \(name) \u{00B7} \(shortStatus)")
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    orb.padding(2)
                }
            default:
                HStack(spacing: 8) {
                    orb.frame(width: 50, height: 50)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name).font(.headline).lineLimit(1)
                        Text(shortStatus).font(.caption).lineLimit(1)
                        Text("\(stats.stageName) \u{00B7} \(stats.streak)d streak").font(.caption2).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .containerBackground(for: .widget) { Color.clear }
        .widgetURL(URL(string: "vela://home"))
    }
}

// MARK: - Live Activity

struct NowPlayingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NowPlayingAttributes.self) { context in
            LiveLockScreenView(state: context.state)
                .activityBackgroundTint(Color(hue: context.state.songHue, saturation: 0.55, brightness: 0.22).opacity(0.86))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(URL(string: "vela://listen"))
        } dynamicIsland: { context in
            let state = context.state
            let accent = Color(hue: state.songHue, saturation: 0.62, brightness: 1)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    LiveOrb(state: state).frame(width: 52, height: 52)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Button(intent: TogglePlaybackIntent()) {
                        Image(systemName: state.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.title).font(.headline).lineLimit(1)
                        Text(state.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    LiveProgress(state: state, accent: accent)
                }
            } compactLeading: {
                LiveOrb(state: state).frame(width: 24, height: 24)
            } compactTrailing: {
                LiveRing(state: state, accent: accent).frame(width: 20, height: 20)
            } minimal: {
                LiveOrb(state: state).frame(width: 24, height: 24)
            }
            .widgetURL(URL(string: "vela://listen"))
            .keylineTint(accent)
        }
    }
}

private func liveRange(_ state: NowPlayingAttributes.ContentState) -> ClosedRange<Date> {
    state.start...state.start.addingTimeInterval(max(1, state.duration))
}

/// The orb (or a note, if the orb is switched off), in the song's mood.
struct LiveOrb: View {
    let state: NowPlayingAttributes.ContentState

    var body: some View {
        if state.showOrb {
            OrbView(stats: stats, look: OrbLook(rawValue: state.orbLook) ?? .spark, playing: state.isPlaying,
                    animated: false, stillTime: state.elapsed,
                    weather: state.isPlaying ? (OrbWeather(rawValue: state.weather) ?? .none) : .none)
        } else {
            Image(systemName: "music.note")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color(hue: state.songHue, saturation: 0.62, brightness: 1))
        }
    }

    private var stats: OrbStats {
        var stats = OrbStats()
        stats.hue = state.orbHue
        stats.streak = state.orbStreak
        stats.asleep = false
        stats.playedToday = true
        return stats
    }
}

struct LiveRing: View {
    let state: NowPlayingAttributes.ContentState
    let accent: Color

    var body: some View {
        Group {
            if state.isPlaying {
                ProgressView(timerInterval: liveRange(state), countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
            } else {
                ProgressView(value: min(state.elapsed, state.duration), total: max(1, state.duration))
            }
        }
        .progressViewStyle(.circular)
        .tint(accent)
    }
}

struct LiveProgress: View {
    let state: NowPlayingAttributes.ContentState
    let accent: Color

    var body: some View {
        VStack(spacing: 4) {
            if state.isPlaying {
                ProgressView(timerInterval: liveRange(state), countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .tint(accent)
            } else {
                ProgressView(value: min(state.elapsed, state.duration), total: max(1, state.duration))
                    .tint(accent)
            }
            HStack {
                if state.isPlaying {
                    Text(timerInterval: liveRange(state), countsDown: false)
                } else {
                    Text(Self.clock(state.elapsed))
                }
                Spacer()
                Text(Self.clock(state.duration))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct LiveLockScreenView: View {
    let state: NowPlayingAttributes.ContentState

    var body: some View {
        let accent = Color(hue: state.songHue, saturation: 0.62, brightness: 1)
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                LiveOrb(state: state)
                    .frame(width: 54, height: 54)
                    .background(Circle().fill(accent.opacity(0.18)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title).font(.headline).lineLimit(1)
                    Text(state.artist).font(.subheadline).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Spacer(minLength: 0)
                HStack(spacing: 14) {
                    Button(intent: PreviousTrackIntent()) {
                        Image(systemName: "backward.fill").font(.title3)
                    }
                    Button(intent: TogglePlaybackIntent()) {
                        Image(systemName: state.isPlaying ? "pause.fill" : "play.fill").font(.title2)
                    }
                    Button(intent: NextTrackIntent()) {
                        Image(systemName: "forward.fill").font(.title3)
                    }
                }
                .buttonStyle(.plain)
            }
            LiveProgress(state: state, accent: accent)
        }
        .foregroundStyle(.white)
        .padding(14)
    }
}
