import SwiftUI

/// One audio file in the library.
struct Track: Identifiable, Codable, Hashable {
    let id: UUID
    /// Path relative to the app's Documents folder (what the Files app shows as "On My iPhone › Vela").
    var fileName: String
    var title: String
    var artist: String
    var album: String
    var trackNumber: Int?
    var duration: Double
    var hasArtwork: Bool
    var dateAdded: Date
    /// When the song was liked; nil = not liked. Optional so older library files still load.
    var likedAt: Date?
    /// Set for songs linked from Watch: they stream from YouTube instead of a file (fileName is empty).
    var remoteVideoID: String?
    var year: Int?
    /// The automatic details lookup has already looked at this song (so it isn't asked again).
    var detailsChecked: Bool?
    /// Volume levelling gain for this song, in dB (measured once).
    var levelGainDB: Double?
    /// Tempo, beat, key and energy, worked out by listening to the song (see AudioAnalyzer).
    var analysis: SongAnalysis?
    /// Listening failed (unreadable file, or no audio); not tried again unless asked.
    var analysisFailed: Bool?
    /// Your own labels ("gym", "rainy"…), lower-case. Optional so older library files still load.
    var tags: [String]?
    /// Main colour of the cover art (0–1), worked out once; -1 when the cover has no clear colour.
    var artHue: Double?
    /// A colour you picked for this song (0–1); wins over the cover's.
    var customHue: Double?

    var isLiked: Bool { likedAt != nil }
    var isStream: Bool { remoteVideoID != nil }
    /// Identifies the album this song belongs to (matches `Album.id`).
    var albumKey: String { album.lowercased() + "\u{1F}" + artist.lowercased() }
}

/// Changes from the Edit Info sheet. nil fields are left alone.
struct TrackEdits {
    var title: String?
    var artist: String?
    var album: String?
    var setTrackNumber = false
    var trackNumber: Int?
    var setYear = false
    var year: Int?
}

struct Playlist: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var trackIDs: [UUID]
    var created: Date
}

/// Albums aren't stored; they're grouped from track tags on the fly.
struct Album: Identifiable, Hashable {
    let id: String
    let name: String
    let artist: String
    let tracks: [Track]

    var cover: Track? { tracks.first(where: \.hasArtwork) ?? tracks.first }
}

/// A set of tracks handed to a sheet or dialog (add to playlist, delete).
struct TrackSelection: Identifiable {
    let id = UUID()
    let tracks: [Track]
    /// Set when "Move to Playlist…" should also take the songs out of their current playlist.
    var sourcePlaylistID: UUID? = nil
    var sourceOffsets = IndexSet()
}

/// Stable numbers derived from IDs, so each song / album / playlist always gets the same generated art.
enum ArtSeed {
    static func of(_ id: UUID) -> UInt64 {
        withUnsafeBytes(of: id.uuid) { fnv($0) }
    }

    static func of(_ text: String) -> UInt64 {
        fnv(Array(text.utf8))
    }

    private static func fnv<S: Sequence>(_ bytes: S) -> UInt64 where S.Element == UInt8 {
        bytes.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }
}

/// Small deterministic random generator (SplitMix64).
struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
}

/// Identifies an artist page to open.
struct ArtistRef: Identifiable {
    let name: String
    var id: String { name.lowercased() }
}

/// Light tap feedback for buttons.
enum Haptics {
    static func tap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

/// Colour themes: Watch's and Listen's accent colours, plus the matching app icon.
enum AppTheme: String, CaseIterable, Identifiable {
    case vela, ocean, sunset, forest, gold, mono, aurora, cherry, midnight, lava, lavender, mint

    var id: String { rawValue }

    var name: String {
        switch self {
        case .vela: return "Vela"
        case .ocean: return "Ocean"
        case .sunset: return "Sunset"
        case .forest: return "Forest"
        case .gold: return "Gold"
        case .mono: return "Mono"
        case .aurora: return "Aurora"
        case .cherry: return "Cherry"
        case .midnight: return "Midnight"
        case .lava: return "Lava"
        case .lavender: return "Lavender"
        case .mint: return "Mint"
        }
    }

    /// (red, green, blue) 0–255. Kept in sync with tools/make-icon.ps1.
    var watchRGB: (Double, Double, Double) {
        switch self {
        case .vela: return (242, 64, 77)
        case .ocean: return (0, 200, 220)
        case .sunset: return (255, 140, 50)
        case .forest: return (70, 205, 120)
        case .gold: return (255, 196, 70)
        case .mono: return (235, 235, 235)
        case .aurora: return (80, 230, 160)
        case .cherry: return (255, 125, 175)
        case .midnight: return (95, 155, 255)
        case .lava: return (255, 110, 40)
        case .lavender: return (205, 170, 255)
        case .mint: return (140, 245, 205)
        }
    }

    var listenRGB: (Double, Double, Double) {
        switch self {
        case .vela: return (158, 115, 255)
        case .ocean: return (80, 130, 255)
        case .sunset: return (240, 70, 150)
        case .forest: return (30, 175, 195)
        case .gold: return (255, 125, 45)
        case .mono: return (150, 150, 165)
        case .aurora: return (150, 95, 255)
        case .cherry: return (235, 45, 85)
        case .midnight: return (125, 90, 255)
        case .lava: return (215, 30, 60)
        case .lavender: return (255, 140, 205)
        case .mint: return (40, 200, 175)
        }
    }

    var watch: Color { Color(red: watchRGB.0 / 255, green: watchRGB.1 / 255, blue: watchRGB.2 / 255) }
    var listen: Color { Color(red: listenRGB.0 / 255, green: listenRGB.1 / 255, blue: listenRGB.2 / 255) }

    /// Alternate app icon name (nil = the main icon).
    var iconName: String? { self == .vela ? nil : "AppIcon-\(name)" }
    /// Small preview image of the icon, for the picker.
    var iconPreview: String { "IconPreview-\(name)" }

    static var current: AppTheme {
        AppTheme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .vela
    }
}

/// Optional "mood" colours: the accents follow the colour of the song playing (its visualizer hue).
enum MoodTheme {
    /// Hue of the current song (0–1), set by the player; nil when nothing is loaded.
    /// Changes are passed on to `MoodLive`, so every section re-colours as songs change.
    static var hue: Double? {
        didSet {
            guard oldValue != hue else { return }
            let next = hue
            DispatchQueue.main.async {
                withAnimation(.easeInOut(duration: 1.2)) { MoodLive.shared.hue = next }
            }
        }
    }

    static var enabled: Bool { UserDefaults.standard.bool(forKey: "moodTheme") }

    static var listen: Color? {
        guard enabled, let hue else { return nil }
        return Color(hue: hue, saturation: 0.6, brightness: 1)
    }

    /// Browse: the song colour turned a third of the way round the wheel (as with the themes).
    static var browse: Color? {
        guard enabled, let hue else { return nil }
        var shifted = hue + 0.33
        shifted -= floor(shifted)
        return Color(hue: shifted, saturation: 0.6, brightness: 1)
    }

    static var watch: Color? {
        guard enabled, let hue else { return nil }
        var shifted = hue + 0.07
        shifted -= floor(shifted)
        return Color(hue: shifted, saturation: 0.78, brightness: 0.97)
    }
}

/// Lets views redraw (with a slow cross-fade) when the song, and so its colour, changes.
/// A view that uses accent colours observes this, plus @AppStorage("moodTheme").
final class MoodLive: ObservableObject {
    static let shared = MoodLive()
    @Published var hue: Double?
}

extension Color {
    static var listenAccent: Color { MoodTheme.listen ?? AppTheme.current.listen }
    static var watchAccent: Color { MoodTheme.watch ?? AppTheme.current.watch }
}

enum TimeFormat {
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let s = Int(seconds.rounded(.down))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}

extension Optional where Wrapped == String {
    /// The trimmed string, or nil when missing or blank.
    var nonEmpty: String? {
        guard let s = self?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }
}
