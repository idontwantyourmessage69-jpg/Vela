import SwiftUI
import UIKit
import WidgetKit

/// The app's long-lived objects. Kept here (not only in SwiftUI state) so a widget button can
/// reach the player even when iOS starts Vela in the background just to run it.
enum AppServices {
    static let library = MusicLibrary()
    static let history = ListeningHistory()
    static let player = PlayerController(library: library, history: history)

    @MainActor static func handle(_ command: WidgetCommand) {
        switch command {
        case .toggle:
            if player.current == nil {
                player.play(library.tracks, shuffled: true)
            } else {
                player.togglePlayPause()
            }
        case .next: player.next()
        case .previous: player.previous()
        case .playLiked: player.play(library.likedTracks)
        case .shuffleAll: player.play(library.tracks, shuffled: true)
        }
        WidgetBridge.shared.update(player: player, library: library)
    }
}

/// What the Now Playing widget shows in its circle.
enum WidgetPicture: String, CaseIterable, Identifiable {
    case icon
    case visualizer
    case cover

    var id: String { rawValue }
    var label: String {
        switch self {
        case .icon: return "App Icon"
        case .visualizer: return "Visualizer"
        case .cover: return "Cover Art"
        }
    }

    static var current: WidgetPicture {
        WidgetPicture(rawValue: UserDefaults.standard.string(forKey: "widgetArt") ?? "") ?? .icon
    }
}

/// Keeps the widget's copy of "now playing" current, and asks WidgetKit to redraw only
/// when something it shows has changed.
final class WidgetBridge {
    static let shared = WidgetBridge()

    private let queue = DispatchQueue(label: "vela.widget", qos: .utility)
    private var pending: DispatchWorkItem?
    private var lastArtKey = ""
    private var lastHadArtwork = false
    private var lastArtIsVisualizer = false
    private var lastArtIsIcon = false
    private var lastKey = ""

    /// Call on the main thread; quick changes in a row are merged.
    func update(player: PlayerController, library: MusicLibrary) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self, weak player, weak library] in
            guard let self, let player, let library else { return }
            Task { @MainActor in self.write(player: player, library: library) }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    @MainActor private func write(player: PlayerController, library: MusicLibrary) {
        guard let stateURL = WidgetShared.stateURL, let artURL = WidgetShared.artworkURL else { return }
        let track = player.current
        let rgb = AppTheme.current.listenRGB
        let defaults = UserDefaults.standard
        let picture = WidgetPicture.current
        let iconStyle = AppIconStyle.current
        let style = VisualizerStyle(rawValue: defaults.string(forKey: "visualizerStyle") ?? "") ?? .sphere
        let songHue: Double? = track.map { VisualizerPalette(seed: ArtSeed.of($0.id)).hue }

        // The picture changes with the song, the setting, and (for the visualizer) playing vs paused.
        let artKey = [track?.id.uuidString ?? "-", picture.rawValue, style.rawValue, iconStyle.rawValue, "\(player.isPlaying)"]
            .joined(separator: "|")
        let artChanged = artKey != lastArtKey
        var image: UIImage?
        if artChanged, let track {
            let cover = picture == .cover ? library.artwork(for: track) : nil
            let icon = picture == .icon ? UIImage(named: iconStyle.preview) : nil
            lastArtIsIcon = icon != nil
            lastArtIsVisualizer = cover == nil && icon == nil
            image = (icon ?? cover).flatMap { Self.thumbnail($0) }
                ?? Self.visualizerFrame(seed: ArtSeed.of(track.id), style: style, lit: player.isPlaying)
        }
        if artChanged {
            lastHadArtwork = image != nil
            // New song: the orb widget may have woken up or grown.
            OrbWidgetBridge.update(history: AppServices.history, library: AppServices.library)
        }
        lastArtKey = artKey

        var tempo: String?
        var energy: Double?
        if let analysis = track?.analysis {
            tempo = analysis.hasSteadyBeat
                ? "\(analysis.tempoText) · \(MusicalKey.camelotName(analysis.key))"
                : MusicalKey.camelotName(analysis.key)
            energy = analysis.energy
        }

        let state = WidgetNowPlaying(
            trackID: track?.id,
            title: track?.title ?? "",
            artist: track?.artist ?? "",
            isPlaying: player.isPlaying,
            duration: player.duration > 0 ? player.duration : (track?.duration ?? 0),
            elapsed: max(0, player.preciseTime),
            updated: Date(),
            hue: MoodTheme.enabled ? MoodTheme.hue : nil,
            accent: [rgb.0 / 255, rgb.1 / 255, rgb.2 / 255],
            hasArtwork: lastHadArtwork,
            likedCount: library.tracks.reduce(0) { $0 + ($1.isLiked ? 1 : 0) },
            songCount: library.tracks.count,
            songHue: songHue,
            tempo: tempo,
            energy: energy,
            artIsVisualizer: lastArtIsVisualizer,
            artIsIcon: lastArtIsIcon,
            rate: player.speed)

        // What the widget draws. The start time moves only on seeks; while paused the position matters.
        let start = Int(state.startDate.timeIntervalSince1970)
        let key = [state.trackID?.uuidString ?? "-", state.title, state.artist, "\(state.isPlaying)",
                   state.isPlaying ? "\(start / 2)" : "\(Int(state.elapsed))", "\(state.hue ?? -1)",
                   "\(state.accent)", "\(state.hasArtwork)", "\(state.likedCount)", "\(state.songCount)",
                   artKey, state.tempo ?? "-", "\(state.energy ?? -1)"]
            .joined(separator: "|")
        guard key != lastKey else { return }
        lastKey = key
        LiveActivityBridge.update(state)

        queue.async {
            if artChanged {
                if let image, let jpeg = image.jpegData(compressionQuality: 0.85) {
                    try? jpeg.write(to: artURL, options: .atomic)
                } else {
                    try? FileManager.default.removeItem(at: artURL)
                }
            }
            if let data = try? JSONEncoder().encode(state) {
                try? data.write(to: stateURL, options: .atomic)
            }
            DispatchQueue.main.async { WidgetCenter.shared.reloadAllTimelines() }
        }
    }

    /// One still frame of the song's visualizer: lit in its colours while playing, white when paused.
    @MainActor private static func visualizerFrame(seed: UInt64, style: VisualizerStyle, lit: Bool) -> UIImage? {
        let side: CGFloat = 320
        let art = Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            if lit {
                let levels = VisualizerRenderer.staticLevels(seed: seed, count: 48)
                VisualizerRenderer.draw(context, size: size, levels: levels, time: Double(seed % 1000) / 37,
                                        style: style, palette: VisualizerPalette(seed: seed), detailed: true)
            } else {
                let levels = Array(repeating: LevelSmoother.offLevel, count: 48)
                VisualizerRenderer.draw(context, size: size, levels: levels, time: 0.6,
                                        style: style, palette: .poweredOff, detailed: true)
            }
        }
        .frame(width: side, height: side)
        let renderer = ImageRenderer(content: art)
        renderer.scale = 1
        return renderer.uiImage
    }

    /// Small square copy of the cover (widgets have a tight memory limit).
    private static func thumbnail(_ image: UIImage) -> UIImage? {
        let side: CGFloat = 320
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = max(side / image.size.width, side / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2,
                                  width: size.width, height: size.height))
        }
    }
}
