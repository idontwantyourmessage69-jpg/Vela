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

extension Color {
    static let listenAccent = Color(red: 0.62, green: 0.45, blue: 1.00)
    static let watchAccent = Color(red: 0.95, green: 0.25, blue: 0.30)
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
