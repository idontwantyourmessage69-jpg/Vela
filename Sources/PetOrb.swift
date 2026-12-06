import SwiftUI
import WidgetKit

// The pet orb: a small glowing creature on the launcher that lives on your listening.
// Its size follows your streak, its colour your week's mood; it sleeps when you've been
// away and unlocks new looks as you listen more. Switch it off in Listen › Settings › Look.

/// Looks the orb can wear, unlocked by listening.

extension OrbStats {
    static func compute(history: ListeningHistory, library: MusicLibrary) -> OrbStats {
        var stats = OrbStats()
        let events = history.events
        let streaks = StatsReport.streaks(events)
        stats.streak = streaks.current
        stats.longestStreak = streaks.longest
        var total = 0.0
        for event in events { total += event.seconds }
        stats.totalHours = total / 3600

        stats.born = events.min(by: { $0.start < $1.start })?.start
        let now = Date()
        let calendar = Calendar.current
        if let last = events.max(by: { $0.start < $1.start }) {
            let lastHeard = last.start.addingTimeInterval(last.seconds)
            stats.asleep = now.timeIntervalSince(lastHeard) > 36 * 3600
            stats.lastHeard = lastHeard
            stats.playedToday = calendar.isDateInToday(last.start)
        }

        // The week's mood: energy of what you played (once songs are analysed), otherwise their colours.
        let weekAgo = now.addingTimeInterval(-7 * 86400)
        var energySum = 0.0, energyWeight = 0.0
        var hueX = 0.0, hueY = 0.0
        for event in events where event.start > weekAgo && event.seconds > 0 {
            let weight = event.seconds
            if let analysis = library.track(event.trackID)?.analysis {
                energySum += analysis.energy * weight
                energyWeight += weight
            }
            let songHue = VisualizerPalette(seed: ArtSeed.of(event.trackID)).hue
            hueX += cos(songHue * 2 * .pi) * weight
            hueY += sin(songHue * 2 * .pi) * weight
        }
        if energyWeight >= 600 {
            let energy = energySum / energyWeight
            var hue = 0.6 + energy * 0.42
            hue -= floor(hue)
            stats.hue = hue
            switch energy {
            case ..<0.35: stats.mood = "calm"
            case ..<0.55: stats.mood = "dreamy"
            case ..<0.72: stats.mood = "upbeat"
            default: stats.mood = "fired up"
            }
        } else if hueX != 0 || hueY != 0 {
            var hue = atan2(hueY, hueX) / (2 * .pi)
            if hue < 0 { hue += 1 }
            stats.hue = hue
            stats.mood = "colourful"
        }
        return stats
    }
}

// MARK: - On the launcher

extension OrbWeather {
    /// The mood from the tags of the song playing right now.
    @MainActor static func current(player: PlayerController, library: MusicLibrary) -> OrbWeather {
        guard player.isPlaying, let track = player.current else { return .none }
        return from(tags: library.track(track.id)?.tagList ?? track.tagList)
    }
}

/// The orb with its status line, for the launcher header.
struct LauncherOrb: View {
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: PlayerController
    @AppStorage("orbName") private var name = "Wisp"
    @AppStorage("orbLook") private var lookRaw = OrbLook.spark.rawValue
    @AppStorage("orbSeenLooks") private var seenLooks = "spark"
    @AppStorage("orbBirthdayCheered") private var cheeredYear = 0
    @State private var pokedAt = Date.distantPast
    @State private var showSheet = false

    var body: some View {
        let stats = OrbStats.compute(history: history, library: library)
        let look = OrbLook(rawValue: lookRaw) ?? .spark
        let hasNew = Self.hasNewLook(stats: stats, seen: seenLooks)
        let weather = OrbWeather.current(player: player, library: library)
        Button {
            Haptics.tap()
            pokedAt = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showSheet = true }
        } label: {
            OrbView(stats: stats, look: look, playing: player.isPlaying, pokedAt: pokedAt, weather: weather)
                .frame(width: 96, height: 96)
                .overlay(alignment: .topTrailing) {
                    if hasNew {
                        Text("NEW")
                            .font(.system(size: 9, weight: .heavy))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color(hue: stats.hue, saturation: 0.7, brightness: 1)))
                            .foregroundStyle(.black)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name), your pet orb. \(Self.status(name: name, stats: stats, playing: player.isPlaying, weather: weather))")
        .onAppear {
            // A happy buzz the first time you see it on its birthday.
            let year = Calendar.current.component(.year, from: Date())
            if stats.birthdayAge() != nil && cheeredYear != year {
                cheeredYear = year
                pokedAt = Date()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
        .sheet(isPresented: $showSheet, onDismiss: {
            // A new name or look shows on the orb widget too.
            OrbWidgetBridge.update(history: history, library: library)
        }) {
            OrbSheet(stats: stats)
        }
    }

    static func hasNewLook(stats: OrbStats, seen: String) -> Bool {
        let seenNames = Set(seen.split(separator: ",").map(String.init))
        for look in OrbLook.allCases where look.isUnlocked(stats) && !seenNames.contains(look.rawValue) {
            return true
        }
        return false
    }

    static func status(name: String, stats: OrbStats, playing: Bool, weather: OrbWeather = .none) -> String {
        if let age = stats.birthdayAge() {
            return "It\u{2019}s \(name)\u{2019}s \(orbOrdinal(age)) birthday! \u{1F382}"
        }
        if playing { return "\(name) is \(weather.doing)" }
        if stats.asleep { return "\(name) is asleep. Play something to wake it." }
        if stats.streak > 0 { return "\(name) is glowing · \(stats.streak)-day streak" }
        return "\(name) is waiting for a song today"
    }
}

/// Status line under the launcher title.
struct OrbStatusLine: View {
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: PlayerController
    @AppStorage("orbName") private var name = "Wisp"

    var body: some View {
        let stats = OrbStats.compute(history: history, library: library)
        let weather = OrbWeather.current(player: player, library: library)
        Text(LauncherOrb.status(name: name, stats: stats, playing: player.isPlaying, weather: weather))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(2)
    }
}

// MARK: - Orb sheet

struct OrbSheet: View {
    let stats: OrbStats
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var library: MusicLibrary
    @AppStorage("orbName") private var name = "Wisp"
    @AppStorage("orbLook") private var lookRaw = OrbLook.spark.rawValue
    @AppStorage("orbSeenLooks") private var seenLooks = "spark"
    @AppStorage("orbEnabled") private var enabled = true
    @State private var pokedAt = Date.distantPast

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 12)]

    var body: some View {
        let look = OrbLook(rawValue: lookRaw) ?? .spark
        let weather = OrbWeather.current(player: player, library: library)
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    OrbView(stats: stats, look: look, playing: player.isPlaying, pokedAt: pokedAt, weather: weather)
                        .frame(width: 220, height: 220)
                        .onTapGesture {
                            Haptics.tap()
                            pokedAt = Date()
                        }
                    TextField("Name", text: $name)
                        .font(.title.weight(.heavy))
                        .multilineTextAlignment(.center)
                        .submitLabel(.done)
                    Text("\(stats.stageName) · \(LauncherOrb.status(name: name, stats: stats, playing: player.isPlaying, weather: weather))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    HStack(spacing: 10) {
                        statTile("\(stats.streak)", "day streak", "flame.fill")
                        statTile("\(stats.longestStreak)", "longest", "trophy.fill")
                        statTile(String(format: "%.0f", stats.totalHours), "hours", "clock.fill")
                    }
                    Text(moodLine)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if let born = stats.born {
                        Label("Born \(born.formatted(date: .long, time: .omitted)), the day you first played music in Vela",
                              systemImage: "birthday.cake")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Looks").font(.title3.weight(.bold))
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(OrbLook.allCases) { option in
                                lookTile(option, selected: option == look)
                            }
                        }
                    }

                    NavigationLink {
                        OrbTagMoodsView()
                    } label: {
                        HStack {
                            Label("Tag Moods", systemImage: "tag")
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    Toggle("Show on the Launcher", isOn: $enabled)
                        .padding(14)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    Text("It grows with your streak (\(stats.stageName) now; up to Star at 30 days), takes on the colour of the music you played this week, and falls asleep after a day and a half without music. Songs you've tagged change its mood while they play: \u{201C}gym\u{201D} sets it on fire, \u{201C}rainy\u{201D} brings a rain cloud, \u{201C}summer\u{201D} or \u{201C}drive\u{201D} some sun, \u{201C}winter\u{201D} snow, \u{201C}love\u{201D} hearts, and \u{201C}night\u{201D}, \u{201C}chill\u{201D} or \u{201C}focus\u{201D} stars.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear {
                // Everything unlocked so far has now been seen.
                let unlocked = OrbLook.allCases.filter { $0.isUnlocked(stats) }.map(\.rawValue)
                seenLooks = unlocked.joined(separator: ",")
            }
        }
        .preferredColorScheme(.dark)
    }

    private var moodLine: String {
        if stats.mood == "quiet" { return "No music this week yet, so it's wearing its own colour." }
        return "Your week felt \(stats.mood), so it's glowing that colour."
    }

    private func statTile(_ value: String, _ label: String, _ symbol: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .foregroundStyle(Color(hue: stats.hue, saturation: 0.6, brightness: 1))
            Text(value).font(.title2.weight(.bold)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func lookTile(_ option: OrbLook, selected: Bool) -> some View {
        let unlocked = option.isUnlocked(stats)
        var awakeStats = stats
        awakeStats.asleep = false
        return Button {
            guard unlocked else { return }
            Haptics.tap()
            lookRaw = option.rawValue
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    OrbView(stats: awakeStats, look: option, animated: false)
                        .frame(width: 70, height: 70)
                        .opacity(unlocked ? 1 : 0.25)
                    if !unlocked {
                        Image(systemName: "lock.fill").foregroundStyle(.white.opacity(0.8))
                    }
                }
                Text(option.name).font(.caption.weight(.semibold))
                if unlocked {
                    Text(selected ? "Wearing" : "Tap to wear").font(.caption2).foregroundStyle(.secondary)
                } else {
                    ProgressView(value: option.progress(stats))
                        .tint(Color(hue: stats.hue, saturation: 0.6, brightness: 1))
                    Text(option.requirement).font(.caption2).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(selected ? 0.12 : 0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? Color(hue: stats.hue, saturation: 0.6, brightness: 1) : Color.clear, lineWidth: 2)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - In Now Playing

/// A tiny orb in the corner of Now Playing that hops on the beat (once the song's tempo is known).
struct NowPlayingOrb: View {
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: PlayerController
    @AppStorage("orbLook") private var lookRaw = OrbLook.spark.rawValue
    @State private var stats = OrbStats()
    @State private var pokedAt = Date.distantPast
    let track: Track

    /// Beats played so far, when the song has a steady, known beat.
    private func beatClock() -> (() -> Double?)? {
        guard let analysis = track.analysis, analysis.hasSteadyBeat, player.isPlaying else { return nil }
        let player: PlayerController = self.player
        let offset: Double = analysis.beatOffset
        let period: Double = analysis.beatPeriod
        let clock: () -> Double? = { (player.preciseTime - offset) / period }
        return clock
    }

    var body: some View {
        let weather: OrbWeather = player.isPlaying ? OrbWeather.from(tags: library.track(track.id)?.tagList ?? track.tagList) : .none
        OrbView(stats: stats, look: OrbLook(rawValue: lookRaw) ?? .spark, playing: player.isPlaying,
                pokedAt: pokedAt, beats: beatClock(), weather: weather)
            .frame(width: 58, height: 58)
            .padding(.leading, 6)
            .padding(.bottom, 2)
            .onTapGesture {
                Haptics.tap()
                pokedAt = Date()
            }
            .onAppear { stats = OrbStats.compute(history: history, library: library) }
            .accessibilityHidden(true)
    }
}

// MARK: - Home Screen widget

/// Keeps the orb widget's copy of the orb current.
enum OrbWidgetBridge {
    private static var lastData: Data?

    @MainActor static func update(history: ListeningHistory, library: MusicLibrary) {
        guard let url = WidgetShared.orbURL else { return }
        let defaults = UserDefaults.standard
        let state = OrbWidgetState(name: defaults.string(forKey: "orbName") ?? "Wisp",
                                   look: defaults.string(forKey: "orbLook") ?? OrbLook.spark.rawValue,
                                   stats: OrbStats.compute(history: history, library: library),
                                   updated: Date(),
                                   weather: OrbWeather.current(player: AppServices.player, library: library))
        var compare = state
        compare.updated = .distantPast
        let key = try? JSONEncoder().encode(compare)
        guard key != lastData, let data = try? JSONEncoder().encode(state) else { return }
        lastData = key
        try? data.write(to: url, options: .atomic)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetShared.orbKind)
    }
}