import ActivityKit
import SwiftUI

/// Keeps the Now Playing Live Activity (Lock Screen and Dynamic Island) in step with the player.
/// Switch it off in Listen › Settings.
enum LiveActivityBridge {
    static let key = "liveActivity"

    static var enabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    @MainActor static func update(_ state: WidgetNowPlaying) {
        guard #available(iOS 16.2, *) else { return }
        LiveActivityRunner.update(state)
    }

    @MainActor static func endAll() {
        guard #available(iOS 16.2, *) else { return }
        LiveActivityRunner.end()
    }
}

@available(iOS 16.2, *)
@MainActor
private enum LiveActivityRunner {
    static var activity: Activity<NowPlayingAttributes>?
    /// The orb is worked out once per song (it reads the whole listening history).
    static var orbFor: UUID?
    static var orbStats = OrbStats()

    static func update(_ now: WidgetNowPlaying) {
        guard LiveActivityBridge.enabled, ActivityAuthorizationInfo().areActivitiesEnabled, let trackID = now.trackID else {
            end()
            return
        }
        if orbFor != trackID {
            orbFor = trackID
            orbStats = OrbStats.compute(history: AppServices.history, library: AppServices.library)
        }
        let defaults = UserDefaults.standard
        let weather = OrbWeather.current(player: AppServices.player, library: AppServices.library)
        let state = NowPlayingAttributes.ContentState(
            title: now.title,
            artist: now.artist,
            isPlaying: now.isPlaying,
            start: now.startDate,
            duration: max(1, now.duration),
            elapsed: now.elapsed,
            songHue: now.songHue ?? 0.75,
            showOrb: defaults.object(forKey: "orbEnabled") as? Bool ?? true,
            orbHue: weather.hue ?? orbStats.hue,
            orbStreak: orbStats.streak,
            orbLook: defaults.string(forKey: "orbLook") ?? OrbLook.spark.rawValue,
            weather: weather.rawValue)
        let content = ActivityContent(state: state, staleDate: nil)

        if activity == nil { activity = Activity<NowPlayingAttributes>.activities.first }
        if let activity, activity.activityState == .active {
            Task { await activity.update(content) }
        } else if now.isPlaying {
            activity = try? Activity.request(attributes: NowPlayingAttributes(), content: content, pushType: nil)
        }
    }

    static func end() {
        let all = Activity<NowPlayingAttributes>.activities
        activity = nil
        for item in all {
            Task { await item.end(nil, dismissalPolicy: .immediate) }
        }
    }
}
