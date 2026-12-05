import Foundation

/// Converted audio for streamed songs, kept in Caches so replays start instantly and work offline
/// for a while. iOS may clear it when space runs low; songs are simply fetched again then.
enum StreamCache {
    /// Keep the cache under roughly this many bytes (oldest-played files go first).
    static let sizeLimit = 400 * 1_048_576

    static let folder: URL = {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Streams", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static func file(for videoID: String) -> URL {
        folder.appendingPathComponent("\(videoID).m4a")
    }

    /// The cached file, if present (and marks it as recently used).
    static func cached(_ videoID: String) -> URL? {
        let url = file(for: videoID)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    static func store(_ data: Data, for videoID: String) throws -> URL {
        let url = file(for: videoID)
        try data.write(to: url, options: .atomic)
        prune()
        return url
    }

    /// Empties the cache (songs are fetched again when played).
    static func clear() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files { try? FileManager.default.removeItem(at: file) }
    }

    static func remove(_ videoID: String) {
        try? FileManager.default.removeItem(at: file(for: videoID))
    }

    private static func prune() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return }
        var entries = files.compactMap { url -> (url: URL, size: Int, date: Date)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.size }
        entries.sort { $0.date < $1.date }
        for entry in entries where total > sizeLimit {
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }
}
