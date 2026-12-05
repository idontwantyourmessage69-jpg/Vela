import SwiftUI

struct LyricLine: Codable, Identifiable {
    let id: Int
    let time: Double
    let text: String
}

struct Lyrics: Codable {
    var synced: [LyricLine]
    var plain: String?
    /// Nothing was found (cached so we don't keep asking).
    var missing: Bool { synced.isEmpty && (plain?.isEmpty ?? true) }
}

/// Time-synced lyrics from LRCLIB (free, community-run), cached on the phone per song.
enum LyricsService {
    static let folder: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vela/Lyrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static func lyrics(for track: Track, refresh: Bool = false) async -> Lyrics {
        let file = folder.appendingPathComponent("\(track.id.uuidString).json")
        if !refresh, let data = try? Data(contentsOf: file), let cached = try? JSONDecoder().decode(Lyrics.self, from: data) {
            return cached
        }
        var found = Lyrics(synced: [], plain: nil)
        if let exact = await fetchExact(track) {
            found = exact
        } else if let searched = await search(track) {
            found = searched
        }
        found.synced.sort { $0.time < $1.time }
        if let data = try? JSONEncoder().encode(found) { try? data.write(to: file, options: .atomic) }
        return found
    }

    private static func request(_ path: String, _ items: [URLQueryItem]) async -> Any? {
        var components = URLComponents(string: "https://lrclib.net/api/\(path)")!
        components.queryItems = items
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("Vela music player (personal use)", forHTTPHeaderField: "User-Agent")
        let result: (Data, URLResponse)
        do {
            result = try await URLSession.shared.data(for: request)
        } catch {
            if (error as? URLError)?.code != .cancelled {
                Diagnostics.log("Lyrics service unreachable: \(error.localizedDescription)", area: "Lyrics")
            }
            return nil
        }
        let code = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
        if code >= 500 || code == 429 { Diagnostics.log("Lyrics service answered with error \(code)", area: "Lyrics") }
        guard code == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: result.0)
    }

    private static func fetchExact(_ track: Track) async -> Lyrics? {
        var items = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist),
        ]
        if track.album != "Unknown Album" { items.append(URLQueryItem(name: "album_name", value: track.album)) }
        if track.duration > 0 { items.append(URLQueryItem(name: "duration", value: String(Int(track.duration.rounded())))) }
        guard let json = await request("get", items) as? [String: Any] else { return nil }
        return make(from: json)
    }

    private static func search(_ track: Track) async -> Lyrics? {
        let items = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist),
        ]
        guard let results = await request("search", items) as? [[String: Any]] else { return nil }
        // Prefer synced lyrics whose length matches the song.
        let ranked = results.sorted { a, b in
            func score(_ r: [String: Any]) -> Double {
                let synced = (r["syncedLyrics"] as? String)?.isEmpty == false ? 10.0 : 0
                let gap = abs((r["duration"] as? Double ?? 0) - track.duration)
                return synced - min(gap, 30) / 3
            }
            return score(a) > score(b)
        }
        return ranked.first.flatMap(make(from:))
    }

    private static func make(from json: [String: Any]) -> Lyrics? {
        let synced = parse(json["syncedLyrics"] as? String ?? "")
        let plain = json["plainLyrics"] as? String
        if synced.isEmpty && (plain?.isEmpty ?? true) { return nil }
        return Lyrics(synced: synced, plain: plain)
    }

    /// "[01:23.45]Words" lines → timed lines.
    static func parse(_ lrc: String) -> [LyricLine] {
        guard let regex = try? NSRegularExpression(pattern: #"\[(\d+):(\d+(?:\.\d+)?)\]"#) else { return [] }
        var lines: [LyricLine] = []
        for raw in lrc.components(separatedBy: .newlines) {
            let range = NSRange(raw.startIndex..., in: raw)
            let stamps = regex.matches(in: raw, range: range)
            guard !stamps.isEmpty, let last = stamps.last, let textRange = Range(NSRange(location: last.range.upperBound, length: range.length - last.range.upperBound), in: raw) else { continue }
            let text = String(raw[textRange]).trimmingCharacters(in: .whitespaces)
            for stamp in stamps {
                guard let m = Range(stamp.range(at: 1), in: raw), let s = Range(stamp.range(at: 2), in: raw),
                      let minutes = Double(raw[m]), let seconds = Double(raw[s]) else { continue }
                lines.append(LyricLine(id: lines.count, time: minutes * 60 + seconds, text: text))
            }
        }
        return lines.sorted { $0.time < $1.time }.enumerated().map { LyricLine(id: $0.offset, time: $0.element.time, text: $0.element.text) }
    }
}

/// Lyrics for Now Playing: the current line lights up and scrolls to the middle; tap a line to jump there.
struct LyricsView: View {
    @EnvironmentObject private var player: PlayerController
    let track: Track
    @State private var lyrics: Lyrics?
    @State private var loading = true

    var body: some View {
        Group {
            if loading {
                ProgressView().tint(.white)
            } else if let lyrics, !lyrics.synced.isEmpty {
                synced(lyrics.synced)
            } else if let plain = lyrics?.plain, !plain.isEmpty {
                ScrollView(showsIndicators: false) {
                    Text(plain)
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 24)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "text.quote").font(.largeTitle).foregroundStyle(.secondary)
                    Text("No lyrics found for this song").font(.headline)
                    Button("Search Again") { Task { await load(refresh: true) } }
                        .font(.subheadline.weight(.semibold))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: track.id) { await load(refresh: false) }
    }

    private func load(refresh: Bool) async {
        loading = true
        lyrics = await LyricsService.lyrics(for: track, refresh: refresh)
        loading = false
    }

    private func synced(_ lines: [LyricLine]) -> some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let now = player.preciseTime + 0.25
            let active = lines.lastIndex(where: { $0.time <= now }) ?? -1
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(lines) { line in
                            Text(line.text.isEmpty ? "\u{266A}" : line.text)
                                .font(.system(size: 26, weight: .bold, design: .rounded))
                                .foregroundStyle(line.id == active ? Color.white : Color.white.opacity(0.32))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .onTapGesture { player.seek(to: line.time) }
                                .id(line.id)
                        }
                    }
                    .padding(.vertical, 140)
                }
                .mask(
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0), .init(color: .black, location: 0.15),
                        .init(color: .black, location: 0.85), .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                )
                .onChange(of: active) { index in
                    guard index >= 0 else { return }
                    withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(index, anchor: .center) }
                }
                .onAppear {
                    if active >= 0 { proxy.scrollTo(active, anchor: .center) }
                }
            }
        }
    }
}
