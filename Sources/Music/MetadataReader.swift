import AVFoundation
import UIKit

struct AudioMetadata {
    var title: String?
    var artist: String?
    var album: String?
    var trackNumber: Int?
    var duration: Double = 0
    var artwork: Data?
}

/// Reads tags (ID3 / iTunes) and embedded cover art from an audio file.
enum MetadataReader {
    static func read(_ url: URL) async -> AudioMetadata {
        var meta = AudioMetadata()
        let asset = AVURLAsset(url: url)

        if let duration = try? await asset.load(.duration), duration.seconds.isFinite {
            meta.duration = duration.seconds
        }

        if let items = try? await asset.load(.commonMetadata) {
            for item in items {
                guard let key = item.commonKey else { continue }
                if key == .commonKeyTitle, meta.title == nil {
                    meta.title = try? await item.load(.stringValue)
                } else if key == .commonKeyArtist, meta.artist == nil {
                    meta.artist = try? await item.load(.stringValue)
                } else if key == .commonKeyAlbumName, meta.album == nil {
                    meta.album = try? await item.load(.stringValue)
                } else if key == .commonKeyArtwork, meta.artwork == nil {
                    meta.artwork = try? await item.load(.dataValue)
                }
            }
        }

        // Track number isn't a "common" key, so look for the format-specific tags.
        if let items = try? await asset.load(.metadata) {
            for item in items {
                guard meta.trackNumber == nil, let id = item.identifier else { continue }
                if id == .id3MetadataTrackNumber, let text = try? await item.load(.stringValue) {
                    // ID3 stores "3" or "3/12".
                    let first = text.split(separator: "/").first.map(String.init) ?? text
                    meta.trackNumber = Int(first.trimmingCharacters(in: .whitespaces))
                } else if id == .iTunesMetadataTrackNumber, let data = try? await item.load(.dataValue), data.count >= 4 {
                    let bytes = [UInt8](data)
                    meta.trackNumber = Int(bytes[2]) << 8 | Int(bytes[3])
                }
            }
            if meta.trackNumber == 0 { meta.trackNumber = nil }
        }

        return meta
    }

    /// Shrinks cover art to a JPEG thumbnail so the library stays light.
    static func thumbnail(from data: Data, maxSide: CGFloat = 600) -> Data? {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: 0.85)
    }
}
