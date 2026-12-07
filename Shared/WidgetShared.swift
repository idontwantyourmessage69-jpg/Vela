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
    /// The song's own visualizer colour (0–1), always set while a song is loaded.
    var songHue: Double? = nil
    /// "128 BPM · 8A" once the song has been analysed.
    var tempo: String? = nil
    /// 0–1, from the analysis.
    var energy: Double? = nil
    /// The picture is the visualizer (not a cover), so it can be shown round.
    var artIsVisualizer: Bool? = nil
    /// The picture is Vela's app icon (it fades to grey while paused).
    var artIsIcon: Bool? = nil
    /// Playback speed (nil or 1 = normal).
    var rate: Double? = nil

    var hasTrack: Bool { trackID != nil }

    /// When the song started, as if it had played without pausing (for the live progress bar).
    var startDate: Date { updated.addingTimeInterval(-elapsed / speed) }
    var endDate: Date { startDate.addingTimeInterval(max(duration, 1) / speed) }
    var speed: Double { max(0.5, rate ?? 1) }

    static let sample = WidgetNowPlaying(trackID: UUID(), title: "Midnight Drive", artist: "Vela", isPlaying: true,
                                         duration: 210, elapsed: 64, updated: Date(), hue: 0.78,
                                         accent: [0.6, 0.4, 1], hasArtwork: false, likedCount: 42, songCount: 380,
                                         songHue: 0.76, tempo: "122 BPM · 8A", energy: 0.7, artIsVisualizer: true)
}

/// Things the widget's buttons ask the app to do.
enum WidgetCommand: String {
    case toggle, next, previous, playLiked, shuffleAll
}

enum WidgetShared {
    static let nowPlayingKind = "VelaNowPlaying"
    static let quickPlayKind = "VelaQuickPlay"
    static let orbKind = "VelaOrb"
    static let fallbackGroup = "group.com.vela.app"

    /// Inside the widget, the app's own bundle is two folders up (Vela.app/PlugIns/VelaWidget.appex).
    private static var appBundleURL: URL? {
        let url = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        return url.pathExtension == "app" ? url : nil
    }

    /// Group names SideStore wrote into Info.plist (it renames groups when it signs the app).
    static var infoPlistGroups: [String] {
        var found = (Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String]) ?? []
        if let appBundleURL, let app = Bundle(url: appBundleURL) {
            found += (app.object(forInfoDictionaryKey: "ALTAppGroups") as? [String]) ?? []
        }
        return found
    }

    /// Group names the install profile actually allows (the signed truth).
    static var profileGroups: [String] {
        var urls = [Bundle.main.bundleURL]
        if let appBundleURL { urls.append(appBundleURL) }
        return urls.flatMap { groups(inProfileAt: $0.appendingPathComponent("embedded.mobileprovision")) }
    }

    private static func groups(inProfileAt url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data.subdata(in: start.lowerBound..<end.upperBound),
                                                                      format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else { return [] }
        return (entitlements["com.apple.security.application-groups"] as? [String]) ?? []
    }

    /// Every name worth trying, best first.
    static var candidateGroups: [String] {
        var seen = Set<String>()
        return (infoPlistGroups + profileGroups + [fallbackGroup]).filter { $0.hasPrefix("group.") && seen.insert($0).inserted }
    }

    /// The App Group both halves share: the first candidate iOS actually gives a folder for.
    static let groupID: String = {
        candidateGroups.first { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
            ?? fallbackGroup
    }()

    static var container: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) }
    static var stateURL: URL? { container?.appendingPathComponent("NowPlaying.json") }
    static var artworkURL: URL? { container?.appendingPathComponent("NowPlaying.jpg") }
    static var orbURL: URL? { container?.appendingPathComponent("Orb.json") }

    static func readOrb() -> OrbWidgetState? {
        guard let url = orbURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(OrbWidgetState.self, from: data)
    }
    /// The widget stamps this each time it draws, so the app can tell the two are connected.
    static var widgetSeenURL: URL? { container?.appendingPathComponent("WidgetSeen.txt") }

    static func markWidgetSeen() {
        guard let url = widgetSeenURL else { return }
        try? ISO8601DateFormatter().string(from: Date()).write(to: url, atomically: true, encoding: .utf8)
    }

    static var widgetLastSeen: Date? {
        guard let url = widgetSeenURL, let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return ISO8601DateFormatter().date(from: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func read() -> WidgetNowPlaying? {
        guard let url = stateURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetNowPlaying.self, from: data)
    }
}
