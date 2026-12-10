import CoreHaptics
import UIKit

/// How the phone vibrates along with the music.
enum HapticMode: Int, CaseIterable, Identifiable {
    /// No vibration.
    case off = 0
    /// A tap on each bass hit.
    case beat = 1
    /// The haptic visualizer: a continuous buzz that follows the whole song (loudness and brightness),
    /// with stronger taps on the bass hits.
    case wholeSong = 2

    var id: Int { rawValue }
    static let key = "hapticMode"

    var label: String {
        switch self {
        case .off: return "Off"
        case .beat: return "Beat"
        case .wholeSong: return "Whole Song"
        }
    }

    var symbol: String {
        switch self {
        case .off: return "iphone"
        case .beat: return "iphone.radiowaves.left.and.right"
        case .wholeSong: return "waveform.path"
        }
    }

    /// The saved mode (older versions only had the beat on/off switch).
    static var saved: HapticMode {
        let defaults = UserDefaults.standard
        if let raw = defaults.object(forKey: key) as? Int, let mode = HapticMode(rawValue: raw) { return mode }
        return defaults.bool(forKey: "beatHaptics") ? .beat : .off
    }
}

/// Vibrates the phone with the music, using the same live audio analysis that drives the visualizer.
/// Only while Vela is on screen (iOS stops haptics in the background).
final class BeatHaptics {
    private var engine: CHHapticEngine?
    private var timer: Timer?
    private weak var player: PlayerController?
    private var mode: HapticMode = .off

    /// The continuous buzz for Whole Song mode, steered every frame.
    private var flow: CHHapticAdvancedPatternPlayer?
    private var flowRunning = false

    /// Running average of the bass level, to spot hits that stand out.
    private var average: Float = 0.2
    private var lastBeat: CFTimeInterval = 0
    /// Smoothed values for the continuous buzz, so it swells rather than jitters.
    private var smoothIntensity: Float = 0
    private var smoothSharpness: Float = 0

    static var isSupported: Bool { CHHapticEngine.capabilitiesForHardware().supportsHaptics }

    func setMode(_ newMode: HapticMode, player: PlayerController) {
        self.player = player
        guard newMode != mode || (newMode != .off && timer == nil) else { return }
        stop()
        mode = newMode
        if newMode != .off { start() }
    }

    /// Older callers: beat taps on or off.
    func setEnabled(_ enabled: Bool, player: PlayerController) {
        setMode(enabled ? .beat : .off, player: player)
    }

    private func start() {
        guard Self.isSupported, timer == nil else { return }
        do {
            let engine = try CHHapticEngine()
            engine.playsHapticsOnly = true
            engine.isAutoShutdownEnabled = mode == .beat
            engine.resetHandler = { [weak self] in
                guard let self else { return }
                try? self.engine?.start()
                // Players made before a reset no longer work; make the buzz again.
                self.flow = nil
                self.flowRunning = false
            }
            engine.stoppedHandler = { [weak self] _ in self?.flowRunning = false }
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
        try? flow?.stop(atTime: CHHapticTimeImmediate)
        flow = nil
        flowRunning = false
        engine?.stop()
        engine = nil
        smoothIntensity = 0
    }

    private func tick() {
        guard UIApplication.shared.applicationState == .active,
              let player, player.isPlaying,
              let bands = player.spectrum.snapshot(), bands.count > 12 else {
            quietFlow()
            return
        }
        let count = Float(bands.count)
        // Bass = the lowest few bands (roughly 40–150 Hz); treble = the top third.
        let bass = bands[0..<5].reduce(0, +) / 5
        let trebleStart = bands.count * 2 / 3
        let treble = bands[trebleStart...].reduce(0, +) / Float(bands.count - trebleStart)
        let overall = bands.reduce(0, +) / count
        average = average * 0.93 + bass * 0.07

        if mode == .wholeSong { steerFlow(overall: overall, bass: bass, treble: treble) }

        let now = CACurrentMediaTime()
        guard bass > 0.35, bass > average * 1.3, now - lastBeat > 0.16 else { return }
        lastBeat = now
        let extra: Float = mode == .wholeSong ? 0.15 : 0
        fire(intensity: min(1, 0.35 + extra + (bass - average) * 2.5))
    }

    // MARK: Whole Song

    private func steerFlow(overall: Float, bass: Float, treble: Float) {
        guard let engine else { return }
        if flow == nil || !flowRunning {
            let buzz = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.5),
                ],
                relativeTime: 0,
                duration: 30
            )
            guard let pattern = try? CHHapticPattern(events: [buzz], parameters: []),
                  let made = try? engine.makeAdvancedPlayer(with: pattern) else { return }
            made.loopEnabled = true
            try? engine.start()
            do {
                try made.start(atTime: CHHapticTimeImmediate)
                flow = made
                flowRunning = true
            } catch {
                return
            }
        }
        // Loud passages buzz harder; bright, trebly ones feel crisper, bassy ones rounder.
        let targetIntensity = min(0.75, max(0, (overall - 0.08) * 1.1 + bass * 0.25))
        let brightness = treble / max(0.05, bass + treble)
        let targetSharpness = min(0.45, max(-0.45, (brightness - 0.45) * 1.2))
        smoothIntensity += (targetIntensity - smoothIntensity) * 0.25
        smoothSharpness += (targetSharpness - smoothSharpness) * 0.15
        send(intensity: smoothIntensity, sharpness: smoothSharpness)
    }

    private func quietFlow() {
        guard flowRunning, smoothIntensity > 0.001 else { return }
        smoothIntensity *= 0.8
        if smoothIntensity < 0.01 { smoothIntensity = 0 }
        send(intensity: smoothIntensity, sharpness: smoothSharpness)
    }

    private func send(intensity: Float, sharpness: Float) {
        guard let flow else { return }
        let parameters = [
            CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: intensity, relativeTime: 0),
            CHHapticDynamicParameter(parameterID: .hapticSharpnessControl, value: sharpness, relativeTime: 0),
        ]
        try? flow.sendParameters(parameters, atTime: CHHapticTimeImmediate)
    }

    // MARK: Taps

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
