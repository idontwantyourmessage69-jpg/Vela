import ActivityKit
import SwiftUI

/// Keeps the Now Playing Live Activity (Lock Screen and Dynamic Island) in step with the player.
/// Switch it off in Listen › Settings.
///
/// It goes away when Vela closes: straight away when Vela is swiped closed, shortly after
/// Vela is left in the background with nothing playing (iOS may then close Vela without
/// warning), and any left over from a crash are cleared the next time Vela opens.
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

    /// Call once at launch.
    @MainActor static func startWatchingForClose() {
        guard #available(iOS 16.2, *) else { return }
        // Left over from last time (Vela was closed without a chance to tidy up).
        LiveActivityRunner.end()
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            LiveActivityRunner.endBeforeQuitting()
        }
    }

    /// Vela left the screen: with nothing playing, the activity is tidied away shortly after.
    @MainActor static func appLeftScreen(isPlaying: Bool) {
        guard #available(iOS 16.2, *) else { return }
        LiveActivityRunner.checkIdle(isPlaying: isPlaying)
    }
}

@available(iOS 16.2, *)
@MainActor
private enum LiveActivityRunner {
    static var activity: Activity<NowPlayingAttributes>?
    /// The orb is worked out once per song (it reads the whole listening history).
    static var orbFor: UUID?
    static var orbStats = OrbStats()
    static var idleWork: DispatchWorkItem?
    static var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    /// Seconds a paused activity stays while Vela is in the background.
    static let idleGrace: Double = 20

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
            duration: max(1, now.duration) / now.speed,
            elapsed: now.elapsed / now.speed,
            songHue: now.songHue ?? 0.75,
            showOrb: defaults.object(forKey: "orbEnabled") as? Bool ?? true,
            orbHue: OrbSongColour.hue(player: AppServices.player) ?? orbStats.hue,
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
        checkIdle(isPlaying: now.isPlaying)
    }

    /// Paused with Vela in the background: end it after a short grace period (iOS may close
    /// Vela any time after that, and would leave the activity behind).
    static func checkIdle(isPlaying: Bool) {
        idleWork?.cancel()
        idleWork = nil
        let inBackground = UIApplication.shared.applicationState != .active
        guard !isPlaying, inBackground, !Activity<NowPlayingAttributes>.activities.isEmpty else {
            finishBackgroundTask()
            return
        }
        if backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Vela.LiveActivity") {
                end { finishBackgroundTask() }
            }
        }
        let work = DispatchWorkItem { end { finishBackgroundTask() } }
        idleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + idleGrace, execute: work)
    }

    static func finishBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    static func end(then done: (() -> Void)? = nil) {
        let all = Activity<NowPlayingAttributes>.activities
        activity = nil
        idleWork?.cancel()
        idleWork = nil
        Task {
            for item in all {
                await item.end(nil, dismissalPolicy: .immediate)
            }
            done?()
        }
    }

    /// Vela is being closed: end them before it goes (waits up to two seconds).
    static func endBeforeQuitting() {
        let all = Activity<NowPlayingAttributes>.activities
        activity = nil
        guard !all.isEmpty else { return }
        let finished = DispatchSemaphore(value: 0)
        Task.detached {
            for item in all {
                await item.end(nil, dismissalPolicy: .immediate)
            }
            finished.signal()
        }
        _ = finished.wait(timeout: .now() + 2)
    }
}
