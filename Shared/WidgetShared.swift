import Foundation

/// What the Home Screen widgets show. The app writes it into the shared App Group folder
/// whenever the song or play state changes; the widget only reads it.
struct WidgetNowPlaying: Codable {
    var trackID: UUID?
    var title: String
    var artist: String
    var isPlaying: Bool
    var duration: Double
    /// Position when `updated` was written (seconds).
    var elapsed: Double
    var updated: Date
    /// The song's own colour (0–1) when "Colours Follow the Song" is on.
    var hue: Double?
    /// The theme's Listen colour, 0–1 RGB.
    var accent: [Double]
    var hasArtwork: Bool
    var likedCount: Int
    var songCount: Int

    var hasTrack: Bool { trackID != nil }

    /// When the song started, as if it had played without pausing (for the live progress bar).
    var startDate: Date { updated.addingTimeInterval(-elapsed) }
    var endDate: Date { startDate.addingTimeInterval(max(duration, 1)) }

    static let sample = WidgetNowPlaying(trackID: UUID(), title: "Midnight Drive", artist: "Vela", isPlaying: true,
                                         duration: 210, elapsed: 64, updated: Date(), hue: 0.78,
                                         accent: [0.6, 0.4, 1], hasArtwork: false, likedCount: 42, songCount: 380)
}

/// Things the widget's buttons ask the app to do.
enum WidgetCommand: String {
    case toggle, next, previous, playLiked, shuffleAll
}

enum WidgetShared {
    static let nowPlayingKind = "VelaNowPlaying"
    static let quickPlayKind = "VelaQuickPlay"
    static let fallbackGroup = "group.com.vela.app"

    /// The App Group both halves share. SideStore renames groups when it signs the app and lists the
    /// real names under ALTAppGroups in the app's Info.plist, so look there first.
    static let groupID: String = {
        func groups(_ bundle: Bundle?) -> [String] { (bundle?.object(forInfoDictionaryKey: "ALTAppGroups") as? [String]) ?? [] }
        var candidates = groups(Bundle.main)
        // Inside the widget, the app's own bundle is two folders up (Vela.app/PlugIns/VelaWidget.appex).
        let appURL = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        if appURL.pathExtension == "app" { candidates += groups(Bundle(url: appURL)) }
        candidates.append(fallbackGroup)
        return candidates.first { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
            ?? fallbackGroup
    }()

    static var container: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) }
    static var stateURL: URL? { container?.appendingPathComponent("NowPlaying.json") }
    static var artworkURL: URL? { container?.appendingPathComponent("NowPlaying.jpg") }

    static func read() -> WidgetNowPlaying? {
        guard let url = stateURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetNowPlaying.self, from: data)
    }
}
