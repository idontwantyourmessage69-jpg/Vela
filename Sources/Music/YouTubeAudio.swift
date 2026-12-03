import AVFoundation
import Foundation

/// Finds a playable audio stream for a YouTube video.
///
/// Asks YouTube's player API the way its own mobile apps do, trying a couple of app identities
/// in turn. Stream URLs expire after a few hours, so they're resolved fresh each time a song plays.
/// YouTube changes this interface from time to time; the client details below are the part that
/// needs updating when streaming stops working.
enum YouTubeAudio {
    struct Info {
        let videoID: String
        let title: String
        let author: String
        let duration: Double
        let source: Source
        let userAgent: String
    }

    /// How a stream can be played.
    enum Source {
        /// DASH audio that must be downloaded (in ranges) and converted before iOS will play it.
        case download(URL, length: Int?)
        /// A regular MP4 iOS can stream directly.
        case progressive(URL)
        /// HLS: streams directly, but can't feed the visualizer.
        case hls(URL)
    }

    enum Failure: LocalizedError {
        case unplayable(String)
        case noStream
        case downloadFailed(Int)

        var errorDescription: String? {
            switch self {
            case .unplayable(let reason): return reason
            case .noStream: return "YouTube didn't offer a stream this app can play."
            case .downloadFailed(let code): return "Download refused by YouTube (HTTP \(code))."
            }
        }
    }

    private struct Client {
        let name: String
        let id: String
        let version: String
        let userAgent: String
        let extra: [String: Any]
        /// Whether this client's audio URLs can be fully downloaded (iOS-client URLs stop after 64 KB).
        let fullDownloads: Bool
    }

    private static let clients: [Client] = [
        Client(
            name: "ANDROID_VR", id: "28", version: "1.62.27",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.62.27 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            extra: ["deviceMake": "Oculus", "deviceModel": "Quest 3", "osName": "Android", "osVersion": "12L", "androidSdkVersion": 32],
            fullDownloads: true
        ),
        Client(
            name: "IOS", id: "5", version: "20.10.4",
            userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            extra: ["deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82"],
            fullDownloads: false
        ),
    ]

    static func resolve(_ videoID: String) async throws -> Info {
        var firstError: Error?
        for client in clients {
            do {
                return try await resolve(videoID, using: client)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        throw firstError ?? Failure.noStream
    }

    private static func resolve(_ videoID: String, using client: Client) async throws -> Info {
        var context: [String: Any] = ["clientName": client.name, "clientVersion": client.version, "hl": "en", "gl": "US"]
        context.merge(client.extra) { current, _ in current }
        let body: [String: Any] = [
            "context": ["client": context],
            "videoId": videoID,
            "contentCheckOk": true,
            "racyCheckOk": true,
        ]

        var request = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(client.id, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(client.version, forHTTPHeaderField: "X-YouTube-Client-Version")

        let (data, _) = try await URLSession.shared.data(for: request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.noStream }

        let playability = json["playabilityStatus"] as? [String: Any]
        let status = playability?["status"] as? String ?? "UNKNOWN"
        guard status == "OK" else {
            throw Failure.unplayable(playability?["reason"] as? String ?? "This video can't be played outside YouTube.")
        }

        let details = json["videoDetails"] as? [String: Any] ?? [:]
        let title = details["title"] as? String ?? "YouTube video"
        let author = details["author"] as? String ?? "YouTube"
        let duration = Double(details["lengthSeconds"] as? String ?? "") ?? 0
        let streaming = json["streamingData"] as? [String: Any] ?? [:]

        func info(_ source: Source) -> Info {
            Info(videoID: videoID, title: title, author: author, duration: duration, source: source, userAgent: client.userAgent)
        }

        // 1. AAC audio-only (smallest, best quality). Needs a client whose URLs allow full downloads.
        if client.fullDownloads {
            let audio = (streaming["adaptiveFormats"] as? [[String: Any]] ?? [])
                .filter { ($0["mimeType"] as? String ?? "").hasPrefix("audio/mp4") && $0["url"] is String }
                .sorted { ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0) }
            if let best = audio.first, let text = best["url"] as? String, let url = URL(string: text) {
                return info(.download(url, length: Int(best["contentLength"] as? String ?? "")))
            }
        }
        // 2. Classic progressive MP4 (itag 18): iOS streams it directly; the audio track is what plays.
        let progressive = (streaming["formats"] as? [[String: Any]] ?? [])
            .first { ($0["itag"] as? Int) == 18 && $0["url"] is String }
        if let text = progressive?["url"] as? String, let url = URL(string: text) {
            return info(.progressive(url))
        }
        // 3. HLS.
        if let text = streaming["hlsManifestUrl"] as? String, let url = URL(string: text) {
            return info(.hls(url))
        }
        throw Failure.noStream
    }

    /// An asset for a directly-streamed URL, sending the same app identity the URL was issued to.
    static func streamingAsset(_ url: URL, userAgent: String) -> AVURLAsset {
        AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": userAgent]])
    }

    /// Downloads DASH audio in 1 MB ranges (YouTube throttles or refuses large single requests).
    /// `queryRange`: ask for each piece with a `range=` URL parameter, the way YouTube's web player does
    /// (used for URLs captured from Watch); otherwise a normal Range header.
    static func downloadAudio(_ url: URL, length: Int?, userAgent: String, queryRange: Bool = false,
                              progress: @escaping (Double) -> Void) async throws -> Data {
        let chunk = 1_048_576
        var data = Data()
        var total = length
        var from = 0
        while total == nil || from < total! {
            let to = total.map { min(from + chunk, $0) - 1 } ?? (from + chunk - 1)
            var request: URLRequest
            if queryRange, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                var items = (components.queryItems ?? []).filter { $0.name != "range" }
                items.append(URLQueryItem(name: "range", value: "\(from)-\(to)"))
                components.queryItems = items
                request = URLRequest(url: components.url ?? url)
            } else {
                request = URLRequest(url: url)
                request.setValue("bytes=\(from)-\(to)", forHTTPHeaderField: "Range")
            }
            request.timeoutInterval = 20
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            let (part, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            let code = http?.statusCode ?? 0
            guard code == 206 || code == 200 else { throw Failure.downloadFailed(code) }
            if total == nil, let range = http?.value(forHTTPHeaderField: "Content-Range"), let slash = range.lastIndex(of: "/") {
                total = Int(range[range.index(after: slash)...])
            }
            if part.isEmpty { break }
            data.append(part)
            from += part.count
            if let total { progress(min(1, Double(from) / Double(max(total, 1)))) }
            // A plain 200 to a header request means the server sent the whole file at once.
            if code == 200 && !queryRange { break }
            if total == nil && queryRange { break }
        }
        return data
    }

    /// A captured web-player URL, cleaned of the per-request parameters so any byte range can be asked for.
    static func cleanedCaptureURL(_ url: URL) -> (url: URL, length: Int?) {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return (url, nil) }
        let dropped: Set<String> = ["range", "rn", "rbuf", "ump", "srfvp", "alr", "cpn"]
        let items = components.queryItems ?? []
        let length = items.first(where: { $0.name == "clen" })?.value.flatMap { Int($0) }
        components.queryItems = items.filter { !dropped.contains($0.name) }
        return (components.url ?? url, length)
    }

    // MARK: - Tidying video titles into song titles

    /// "Artist - Song (Official Video)" → (artist: "Artist", title: "Song").
    /// Falls back to the channel name, minus YouTube's " - Topic" suffix for auto-generated music channels.
    static func songInfo(title: String, channel: String) -> (artist: String, title: String) {
        var cleaned = title
        let noise = #"\s*[\(\[][^\)\]]*(official|video|audio|lyric|lyrics|visuali[sz]er|music video|mv|hd|4k|hq|remaster(ed)?)[^\)\]]*[\)\]]"#
        cleaned = cleaned.replacingOccurrences(of: noise, with: "", options: [.regularExpression, .caseInsensitive])
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)

        let channelName = channel.hasSuffix(" - Topic") ? String(channel.dropLast(" - Topic".count)) : channel
        let guess = MusicLibrary.guessFromFileName(cleaned)
        return (guess.artist ?? channelName, guess.title)
    }

    static func videoID(from url: URL?) -> String? {
        guard let url, let host = url.host?.lowercased() else { return nil }
        if host.hasSuffix("youtu.be") {
            let id = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return id.isEmpty ? nil : id
        }
        guard host.hasSuffix("youtube.com") else { return nil }
        if url.path == "/watch" {
            return URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "v" })?.value
        }
        if url.path.hasPrefix("/shorts/") {
            let id = url.path.dropFirst("/shorts/".count).split(separator: "/").first.map(String.init)
            return (id?.isEmpty ?? true) ? nil : id
        }
        return nil
    }

    static func searchURL(_ query: String) -> URL {
        var components = URLComponents(string: "https://m.youtube.com/results")!
        components.queryItems = [URLQueryItem(name: "search_query", value: query)]
        return components.url ?? URL(string: "https://m.youtube.com/")!
    }
}
