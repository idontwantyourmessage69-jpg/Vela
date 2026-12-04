import CoreHaptics
import UIKit

/// Taps the phone's vibration motor in time with the bass, using the same live audio analysis
/// that drives the visualizer. Only while Vela is on screen (iOS stops haptics in the background).
final class BeatHaptics {
    private var engine: CHHapticEngine?
    private var timer: Timer?
    private weak var player: PlayerController?

    /// Running average of the bass level, to spot hits that stand out.
    private var average: Float = 0.2
    private var lastBeat: CFTimeInterval = 0

    static var isSupported: Bool { CHHapticEngine.capabilitiesForHardware().supportsHaptics }

    func setEnabled(_ enabled: Bool, player: PlayerController) {
        self.player = player
        enabled ? start() : stop()
    }

    private func start() {
        guard Self.isSupported, timer == nil else { return }
        do {
            let engine = try CHHapticEngine()
            engine.playsHapticsOnly = true
            engine.isAutoShutdownEnabled = true
            engine.resetHandler = { [weak engine] in try? engine?.start() }
            try engine.start()
            self.engine = engine
        } catch {
            return
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        engine?.stop()
        engine = nil
    }

    private func tick() {
        guard UIApplication.shared.applicationState == .active,
              let player, player.isPlaying,
              let bands = player.spectrum.snapshot(), bands.count > 6 else { return }
        // Bass = the lowest few bands (roughly 40–150 Hz).
        let bass = bands[0..<5].reduce(0, +) / 5
        average = average * 0.93 + bass * 0.07

        let now = CACurrentMediaTime()
        guard bass > 0.35, bass > average * 1.3, now - lastBeat > 0.16 else { return }
        lastBeat = now
        fire(intensity: min(1, 0.35 + (bass - average) * 2.5))
    }

    private func fire(intensity: Float) {
        guard let engine else { return }
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.25),
            ],
            relativeTime: 0
        )
        if let pattern = try? CHHapticPattern(events: [event], parameters: []),
           let hit = try? engine.makePlayer(with: pattern) {
            try? engine.start()
            try? hit.start(atTime: CHHapticTimeImmediate)
        }
    }
}
