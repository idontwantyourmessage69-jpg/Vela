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
