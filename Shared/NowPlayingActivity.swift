#if canImport(ActivityKit)
import ActivityKit
import Foundation

/// The Live Activity (Lock Screen and Dynamic Island) shown while Vela plays music.
@available(iOS 16.1, *)
struct NowPlayingAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var artist: String
        var isPlaying: Bool
        /// When the song started, as if it had played without pausing (drives the live progress bar).
        var start: Date
        var duration: Double
        /// Position when paused.
        var elapsed: Double
        /// The song's colour (0–1).
        var songHue: Double
        var showOrb: Bool
        var orbHue: Double
        var orbStreak: Int
        var orbLook: String
        var weather: String
    }
}
#endif
