import Foundation

/// Finds proper song details (album, track number, year, cover art) by searching Apple's free
/// iTunes Search catalogue for the song's title and artist, and checking the length matches.
enum MetadataLookup {
    struct Match {
        let title: String
        let artist: String
        let album: String
        let trackNumber: Int?
        let year: Int?
        let artworkURL: URL?
    }

    static func find(title: String, artist: String, duration: Double) async -> Match? {
        let artistTerm = artist == "Unknown Artist" ? "" : artist
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: "\(artistTerm) \(title)".trimmingCharacters(in: .whitespaces)),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "15"),
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        guard let data = try? await URLSession.shared.data(for: request).0,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else { return nil }

        let wantTitle = normalize(title)
        let wantArtist = normalize(artistTerm)

        var best: (score: Double, match: Match)?
        for result in results {
            guard let name = result["trackName"] as? String,
                  let artistName = result["artistName"] as? String,
                  let album = result["collectionName"] as? String else { continue }
            let gotTitle = normalize(name)
            let gotArtist = normalize(artistName)

            var score = 0.0
            if gotTitle == wantTitle { score += 3 } else if gotTitle.contains(wantTitle) || wantTitle.contains(gotTitle) { score += 1.5 } else { continue }
            if !wantArtist.isEmpty {
                if gotArtist == wantArtist { score += 3 }
                else if gotArtist.contains(wantArtist) || wantArtist.contains(gotArtist) { score += 1.5 }
                else { score -= 2 }
            }
            if let millis = result["trackTimeMillis"] as? Double, duration > 0 {
                let gap = abs(millis / 1000 - duration)
                score += gap < 3 ? 2 : gap < 10 ? 1 : gap > 30 ? -2 : 0
            }
            // Prefer the original album over remixes, live versions and compilations.
            let lowerAlbum = album.lowercased()
            if ["remix", "live", "karaoke", "tribute", "instrumental"].contains(where: { lowerAlbum.contains($0) || name.lowercased().contains($0) }) {
                score -= 1.5
            }

            let year = (result["releaseDate"] as? String).flatMap { Int($0.prefix(4)) }
            let art = (result["artworkUrl100"] as? String)
                .map { $0.replacingOccurrences(of: "100x100bb", with: "600x600bb") }
                .flatMap(URL.init(string:))
            let match = Match(title: name, artist: artistName, album: album,
                              trackNumber: result["trackNumber"] as? Int, year: year, artworkURL: art)
            if best == nil || score > best!.score { best = (score, match) }
        }
        // Needs a confident match: right title plus the right artist or length.
        guard let best, best.score >= 4.5 else { return nil }
        return best.match
    }

    /// Lowercased, without "feat." credits, brackets and punctuation, for comparing names.
    static func normalize(_ text: String) -> String {
        var s = text.lowercased()
        s = s.replacingOccurrences(of: #"\s*[\(\[].*?[\)\]]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+(feat\.?|ft\.?|featuring)\s+.*$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "&", with: "and")
        s = String(s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " })
        return s.split(separator: " ").joined(separator: " ")
    }
}
