import ImageIO
import SwiftUI
import UIKit

// Each song's colour: your own pick, else its cover art's main colour, else one of the
// visualizer's preset shades. Everything that colours itself by the song (visualizer, mood
// theme, Wisp, Sky, widgets, Live Activity) goes through VisualizerPalette, which asks here first.

extension Track {
    /// The colour chosen for this song (yours, or its cover's); nil means the preset shade.
    var colourHue: Double? {
        if let customHue { return customHue }
        if let artHue, artHue >= 0 { return artHue }
        return nil
    }

    /// The hue this song actually shows (0–1).
    var shownHue: Double { VisualizerPalette(seed: ArtSeed.of(id)).hue }
}

/// Song seed → hue, for every song with its own colour. Read from any thread.
enum SongHues {
    private static let lock = NSLock()
    private static var table: [UInt64: Double] = [:]

    static func lookup(_ seed: UInt64) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return table[seed]
    }

    static func rebuild(from tracks: [Track]) {
        var fresh: [UInt64: Double] = [:]
        for track in tracks {
            if let hue = track.colourHue { fresh[ArtSeed.of(track.id)] = hue }
        }
        lock.lock()
        table = fresh
        lock.unlock()
    }
}

/// Finds the main colour of a cover.
enum ArtColour {
    /// A small copy of a cover, decoded straight at 64 px (much lighter than loading the full image).
    static func thumbnail(_ url: URL) -> UIImage? {
        downsample(url, maxPixels: 64).map { UIImage(cgImage: $0) }
    }

    /// Decodes an image file straight to a small size (much cheaper than decoding it full-size).
    static func downsample(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// 0–1, or -1 when the cover is mostly black, white or grey.
    static func hue(of image: UIImage) -> Double {
        guard let cg = image.cgImage else { return -1 }
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return -1 }

        let binCount = 36
        var bins = [Double](repeating: 0, count: binCount)
        var hueX = [Double](repeating: 0, count: binCount)
        var hueY = [Double](repeating: 0, count: binCount)
        var total = 0.0
        for p in 0..<(side * side) {
            let r = Double(pixels[p * 4]) / 255
            let g = Double(pixels[p * 4 + 1]) / 255
            let b = Double(pixels[p * 4 + 2]) / 255
            let high = max(r, g, b)
            let low = min(r, g, b)
            let chroma = high - low
            guard high > 0.18, chroma > 0.12 else { continue }
            let saturation = chroma / high
            guard saturation > 0.22 else { continue }
            var hue: Double
            if high == r {
                hue = (g - b) / chroma
            } else if high == g {
                hue = (b - r) / chroma + 2
            } else {
                hue = (r - g) / chroma + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }
            // Vivid, bright pixels count most.
            let weight = saturation * saturation * high
            let bin = min(binCount - 1, Int(hue * Double(binCount)))
            bins[bin] += weight
            hueX[bin] += cos(hue * 2 * .pi) * weight
            hueY[bin] += sin(hue * 2 * .pi) * weight
            total += weight
        }
        guard total > Double(side * side) * 0.025 else { return -1 }

        // The strongest run of three neighbouring bins wins; its average hue is the colour.
        var best = 0
        var bestScore = -1.0
        for i in 0..<binCount {
            let score = bins[(i + binCount - 1) % binCount] + bins[i] + bins[(i + 1) % binCount]
            if score > bestScore {
                bestScore = score
                best = i
            }
        }
        var x = 0.0
        var y = 0.0
        for offset in -1...1 {
            let i = (best + offset + binCount) % binCount
            x += hueX[i]
            y += hueY[i]
        }
        var hue = atan2(y, x) / (2 * .pi)
        if hue < 0 { hue += 1 }
        return hue
    }
}

/// Colours you can pick for a song.
enum SongColourChoice: CaseIterable, Identifiable {
    case red, orange, yellow, lime, green, mint, teal, sky, blue, indigo, purple, magenta, pink

    var id: Self { self }

    var name: String {
        switch self {
        case .red: return "Red"
        case .orange: return "Orange"
        case .yellow: return "Yellow"
        case .lime: return "Lime"
        case .green: return "Green"
        case .mint: return "Mint"
        case .teal: return "Teal"
        case .sky: return "Sky Blue"
        case .blue: return "Blue"
        case .indigo: return "Indigo"
        case .purple: return "Purple"
        case .magenta: return "Magenta"
        case .pink: return "Pink"
        }
    }

    var hue: Double {
        switch self {
        case .red: return 0.995
        case .orange: return 0.07
        case .yellow: return 0.14
        case .lime: return 0.22
        case .green: return 0.33
        case .mint: return 0.43
        case .teal: return 0.49
        case .sky: return 0.55
        case .blue: return 0.61
        case .indigo: return 0.68
        case .purple: return 0.76
        case .magenta: return 0.85
        case .pink: return 0.93
        }
    }
}

/// "Colour" submenu for song menus: Automatic, or one of the picks.
struct SongColourMenu: View {
    let tracks: [Track]
    @EnvironmentObject private var library: MusicLibrary

    var body: some View {
        let ids = Set(tracks.map(\.id))
        let current: Double? = tracks.count == 1 ? tracks[0].customHue : nil
        Menu {
            Button {
                library.setCustomHue(nil, on: ids)
            } label: {
                if tracks.count == 1 && current == nil {
                    Label("Automatic", systemImage: "checkmark")
                } else {
                    Text("Automatic")
                }
            }
            Divider()
            ForEach(SongColourChoice.allCases) { choice in
                Button {
                    library.setCustomHue(choice.hue, on: ids)
                } label: {
                    if let current, abs(current - choice.hue) < 0.001 {
                        Label(choice.name, systemImage: "checkmark")
                    } else {
                        Label(choice.name, systemImage: "circle.fill")
                    }
                }
            }
        } label: {
            Label("Colour", systemImage: "paintpalette")
        }
    }
}
