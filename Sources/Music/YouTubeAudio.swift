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
        let streamURL: URL
        /// HLS streams play fine but can't feed the visualizer.
        let isHLS: Bool
        let userAgent: String
    }

    enum Failure: LocalizedError {
        case unplayable(String)
        case noStream

        var errorDescription: String? {
            switch self {
            case .unplayable(let reason): return reason
            case .noStream: return "YouTube didn't offer an audio stream for this video."
            }
        }
    }

    private struct Client {
        let name: String
        let id: String
        let version: String
        let userAgent: String
        let extra: [String: Any]
    }

    private static let clients: [Client] = [
        Client(
            name: "ANDROID_VR", id: "28", version: "1.62.27",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.62.27 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            extra: ["deviceMake": "Oculus", "deviceModel": "Quest 3", "osName": "Android", "osVersion": "12L", "androidSdkVersion": 32]
        ),
        Client(
            name: "IOS", id: "5", version: "20.10.4",
            userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            extra: ["deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82"]
        ),
    ]

    static func resolve(_ videoID: String) async throws -> Info {
        var lastError: Error = Failure.noStream
        for client in clients {
            do {
                return try await resolve(videoID, using: client)
            } catch {
                lastError = error
            }
        }
        throw lastError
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
        let formats = streaming["adaptiveFormats"] as? [[String: Any]] ?? []
        // Prefer AAC audio (plays natively and feeds the visualizer), highest bitrate first.
        let audio = formats
            .filter { ($0["mimeType"] as? String ?? "").hasPrefix("audio/mp4") && $0["url"] is String }
            .sorted { ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0) }

        if let best = audio.first, let text = best["url"] as? String, let url = URL(string: text) {
            return Info(videoID: videoID, title: title, author: author, duration: duration,
                        streamURL: url, isHLS: false, userAgent: client.userAgent)
        }
        if let text = streaming["hlsManifestUrl"] as? String, let url = URL(string: text) {
            return Info(videoID: videoID, title: title, author: author, duration: duration,
                        streamURL: url, isHLS: true, userAgent: client.userAgent)
        }
        throw Failure.noStream
    }

    /// An asset for the stream, sending the same app identity the URL was issued to.
    static func asset(for info: Info) -> AVURLAsset {
        AVURLAsset(url: info.streamURL, options: ["AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": info.userAgent]])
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
