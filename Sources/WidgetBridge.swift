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

/// Keeps the widget's copy of "now playing" current, and asks WidgetKit to redraw only
/// when something it shows has changed.
final class WidgetBridge {
    static let shared = WidgetBridge()

    private let queue = DispatchQueue(label: "vela.widget", qos: .utility)
    private var pending: DispatchWorkItem?
    private var lastTrackID: UUID?
    private var lastHadArtwork = false
    private var lastKey = ""

    /// Call on the main thread; quick changes in a row are merged.
    func update(player: PlayerController, library: MusicLibrary) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self, weak player, weak library] in
            guard let self, let player, let library else { return }
            self.write(player: player, library: library)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func write(player: PlayerController, library: MusicLibrary) {
        guard let stateURL = WidgetShared.stateURL, let artURL = WidgetShared.artworkURL else { return }
        let track = player.current
        let rgb = AppTheme.current.listenRGB
        let artChanged = track?.id != lastTrackID || track == nil
        let image = artChanged ? track.flatMap { library.artwork(for: $0) } : nil
        if artChanged { lastHadArtwork = image != nil }
        lastTrackID = track?.id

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
            songCount: library.tracks.count)

        // What the widget draws. The start time moves only on seeks; while paused the position matters.
        let start = Int(state.startDate.timeIntervalSince1970)
        let key = [state.trackID?.uuidString ?? "-", state.title, state.artist, "\(state.isPlaying)",
                   state.isPlaying ? "\(start / 2)" : "\(Int(state.elapsed))", "\(state.hue ?? -1)",
                   "\(state.accent)", "\(state.hasArtwork)", "\(state.likedCount)", "\(state.songCount)"]
            .joined(separator: "|")
        guard key != lastKey else { return }
        lastKey = key

        queue.async {
            if artChanged {
                if let image, let jpeg = Self.thumbnail(image)?.jpegData(compressionQuality: 0.8) {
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
