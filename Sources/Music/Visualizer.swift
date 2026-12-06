import SwiftUI

enum VisualizerStyle: String, CaseIterable, Identifiable {
    case ring
    case sphere

    var id: String { rawValue }
    var label: String { self == .ring ? "Ring" : "Sphere" }
}

/// How songs, albums and playlists are pictured.
enum ArtMode: String, CaseIterable, Identifiable {
    case visualizer
    case cover

    var id: String { rawValue }
    var label: String { self == .visualizer ? "3D Visualizer" : "Cover Art" }
}

/// Each song gets its own colour family, picked from a set that sits well on black.
struct VisualizerPalette {
    let hue: Double
    /// 0 = powered off (plain white), 1 = the song's full colour. In between while coming to life.
    var life: Double = 1

    private static let hues: [Double] = [0.99, 0.76, 0.55, 0.07, 0.90, 0.47, 0.67, 0.13]

    init(seed: UInt64, life: Double = 1) {
        hue = SongHues.lookup(seed) ?? Self.hues[Int(seed % UInt64(Self.hues.count))]
        self.life = life
    }

    /// The "switched off" look: white, no colour.
    static let poweredOff = VisualizerPalette(seed: 0, life: 0)

    /// `t` 0...1 runs across the spectrum (bass to treble) and shifts the hue slightly.
    func color(_ t: Double, brightness: Double, opacity: Double = 1) -> Color {
        var h = hue + t * 0.14
        h -= floor(h)
        let saturation = (0.82 - t * 0.3) * life
        // Powered off reads as soft white rather than dim grey.
        let lit = min(1, brightness * (0.72 + 0.28 * life) + (1 - life) * 0.22)
        return Color(hue: h, saturation: saturation, brightness: lit, opacity: max(0, min(1, opacity)))
    }
}

/// Draws one frame of the 3D visualizer. Used live (Now Playing, mini player) and frozen (generated art).
enum VisualizerRenderer {
    static func draw(
        _ context: GraphicsContext,
        size: CGSize,
        levels: [Float],
        time: Double,
        style: VisualizerStyle,
        palette: VisualizerPalette,
        detailed: Bool,
        pulse: Double = 0
    ) {
        guard !levels.isEmpty, size.width > 0, size.height > 0 else { return }
        switch style {
        case .ring: drawRing(context, size: size, levels: levels, time: time, palette: palette, detailed: detailed, pulse: pulse)
        case .sphere: drawSphere(context, size: size, levels: levels, time: time, palette: palette, detailed: detailed, pulse: pulse)
        }
    }

    // MARK: Ring: a circle of bars standing on a tilted floor, slowly turning.

    private struct Bar {
        var base: CGPoint
        var top: CGPoint
        var depth: Double
        var scale: Double
        var level: Double
        var t: Double
    }

    private static func drawRing(_ context: GraphicsContext, size: CGSize, levels: [Float], time: Double, palette: VisualizerPalette, detailed: Bool, pulse: Double) {
        let bandCount = levels.count
        let barCount = bandCount * 2
        let radius = Double(min(size.width, size.height)) * 0.31 * (1 + 0.05 * pulse)
        let center = CGPoint(x: size.width / 2, y: size.height * 0.58)
        let tilt = 0.42
        let distance = radius * 3.2
        let spin = time * 0.22
        let bass = average(levels, upTo: max(1, bandCount / 8))

        func project(x: Double, y: Double, z: Double) -> (point: CGPoint, depth: Double, scale: Double) {
            let y2 = y * cos(tilt) + z * sin(tilt)
            let z2 = z * cos(tilt) - y * sin(tilt)
            let s = distance / (distance + z2)
            return (CGPoint(x: center.x + x * s, y: center.y - y2 * s), z2, s)
        }

        var bars: [Bar] = []
        bars.reserveCapacity(barCount)
        for k in 0..<barCount {
            // Mirror the spectrum so the ring is symmetric.
            let band = k < bandCount ? k : barCount - 1 - k
            let level = Double(levels[band])
            let theta = Double(k) / Double(barCount) * 2 * .pi + spin
            let x = radius * cos(theta)
            let z = radius * sin(theta)
            let height = radius * (0.04 + level * 0.95)
            let base = project(x: x, y: 0, z: z)
            let top = project(x: x, y: height, z: z)
            bars.append(Bar(base: base.point, top: top.point, depth: base.depth, scale: base.scale,
                            level: level, t: Double(band) / Double(max(1, bandCount - 1))))
        }
        bars.sort { $0.depth > $1.depth }

        // Floor orbit.
        var orbit = Path()
        for step in 0...96 {
            let theta = Double(step) / 96 * 2 * .pi
            let p = project(x: radius * cos(theta), y: 0, z: radius * sin(theta)).point
            if step == 0 { orbit.move(to: p) } else { orbit.addLine(to: p) }
        }
        context.stroke(orbit, with: .color(palette.color(0.3, brightness: 1, opacity: 0.18)), lineWidth: detailed ? 1 : 0.6)

        var glow = context
        glow.blendMode = .plusLighter
        let width = max(1.2, radius * (detailed ? 0.05 : 0.085))

        func drawBar(_ bar: Bar) {
            let nearness = max(0, min(1, (bar.scale - 0.72) / 0.5))
            let color = palette.color(bar.t, brightness: 0.55 + 0.45 * bar.level, opacity: 0.35 + 0.65 * nearness)
            var line = Path()
            line.move(to: bar.base)
            line.addLine(to: bar.top)
            if detailed {
                glow.stroke(line, with: .color(color.opacity(0.28)), style: StrokeStyle(lineWidth: width * bar.scale * 2.8, lineCap: .round))
                var reflection = Path()
                reflection.move(to: bar.base)
                reflection.addLine(to: CGPoint(x: bar.base.x, y: bar.base.y + (bar.base.y - bar.top.y) * 0.3))
                glow.stroke(reflection, with: .color(color.opacity(0.12)), style: StrokeStyle(lineWidth: width * bar.scale, lineCap: .round))
            }
            glow.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: width * bar.scale, lineCap: .round))
        }

        // Far half, then the glowing core, then the near half in front of it.
        for bar in bars where bar.depth > 0 { drawBar(bar) }
        drawCore(glow, center: CGPoint(x: center.x, y: center.y - radius * 0.32), radius: radius * (0.42 + bass * 0.3 + pulse * 0.12), bass: max(bass, pulse * 0.8), palette: palette)
        for bar in bars where bar.depth <= 0 { drawBar(bar) }
    }

    // MARK: Sphere: points on a globe pushed outward by the music, bass at the equator.

    private struct Dot {
        var point: CGPoint
        var depth: Double
        var scale: Double
        var level: Double
        var t: Double
    }

    private static func drawSphere(_ context: GraphicsContext, size: CGSize, levels: [Float], time: Double, palette: VisualizerPalette, detailed: Bool, pulse: Double) {
        let bandCount = levels.count
        let count = detailed ? 320 : 110
        // On the beat the whole globe swells a little, then settles.
        let radius = Double(min(size.width, size.height)) * 0.30 * (1 + 0.07 * pulse)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let distance = radius * 3.5
        let spin = time * 0.3
        let tilt = 0.35 + 0.12 * sin(time * 0.2)
        let golden = Double.pi * (3 - sqrt(5))
        let bass = average(levels, upTo: max(1, bandCount / 8))

        var dots: [Dot] = []
        dots.reserveCapacity(count)
        for i in 0..<count {
            let yUnit = 1 - (Double(i) + 0.5) / Double(count) * 2
            let ring = sqrt(max(0, 1 - yUnit * yUnit))
            let phi = golden * Double(i)
            let x = cos(phi) * ring
            let z = sin(phi) * ring
            let band = min(bandCount - 1, Int(abs(yUnit) * Double(bandCount - 1)))
            let level = Double(levels[band])
            let r = radius * (0.72 + level * 0.5)

            let xr = x * cos(spin) + z * sin(spin)
            let zr = -x * sin(spin) + z * cos(spin)
            let yr = yUnit * cos(tilt) - zr * sin(tilt)
            let zt = yUnit * sin(tilt) + zr * cos(tilt)

            let s = distance / (distance + zt * r)
            dots.append(Dot(point: CGPoint(x: center.x + xr * r * s, y: center.y - yr * r * s),
                            depth: zt, scale: s, level: level, t: Double(band) / Double(max(1, bandCount - 1))))
        }
        dots.sort { $0.depth > $1.depth }

        var glow = context
        glow.blendMode = .plusLighter
        drawCore(glow, center: center, radius: radius * (0.55 + bass * 0.35 + pulse * 0.15), bass: max(bass, pulse * 0.8), palette: palette)

        let dotBase = radius * (detailed ? 0.022 : 0.04)
        for dot in dots {
            let front = (1 - dot.depth) / 2
            let size = dotBase * dot.scale * (0.7 + dot.level * 1.6)
            let rect = CGRect(x: dot.point.x - size, y: dot.point.y - size, width: size * 2, height: size * 2)
            glow.fill(Path(ellipseIn: rect), with: .color(palette.color(dot.t, brightness: 0.5 + 0.5 * dot.level, opacity: 0.25 + 0.75 * front)))
        }
    }

    // MARK: Shared

    private static func drawCore(_ context: GraphicsContext, center: CGPoint, radius: Double, bass: Double, palette: VisualizerPalette) {
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let gradient = Gradient(colors: [
            palette.color(0, brightness: 1, opacity: 0.35 + bass * 0.4),
            palette.color(0.4, brightness: 0.7, opacity: 0.08),
            palette.color(0.6, brightness: 0.5, opacity: 0),
        ])
        context.fill(Path(ellipseIn: rect), with: .radialGradient(gradient, center: center, startRadius: 0, endRadius: radius))
    }

    private static func average(_ levels: [Float], upTo n: Int) -> Double {
        let slice = levels.prefix(n)
        return slice.isEmpty ? 0 : Double(slice.reduce(0, +)) / Double(slice.count)
    }

    /// A believable frozen spectrum for generated art: falls off toward the treble, with some character.
    static func staticLevels(seed: UInt64, count: Int) -> [Float] {
        var random = SeededRandom(seed: seed)
        let falloff = 1.5 + random.next() * 2.5
        let wobble = 2 + random.next() * 6
        let phase = random.next() * 2 * .pi
        return (0..<count).map { i in
            let x = Double(i) / Double(max(1, count - 1))
            let shape = exp(-x * falloff) * (0.55 + 0.45 * random.next())
            let ripple = 0.18 * sin(x * wobble * .pi + phase)
            return Float(max(0.08, min(1, 0.2 + shape * 0.75 + ripple)))
        }
    }
}

/// Smooths raw bands frame to frame (quick rise, slow fall) and runs the power-up / power-down:
/// `life` eases to 1 while playing and back to 0 when paused, and the spin slows to a stop.
final class LevelSmoother {
    /// Even, still level of a powered-off sphere.
    static let offLevel: Float = 0.2

    private var values: [Float] = []
    private(set) var life: Double = 0
    /// Rotation clock that only advances while the visualizer is alive.
    private(set) var spin: Double = 0
    private var lastTime: Double?

    func update(raw: [Float]?, time: Double, count: Int, playing: Bool) -> [Float] {
        if values.count != count { values = Array(repeating: Self.offLevel, count: count) }
        let dt = min(0.1, max(0, time - (lastTime ?? time)))
        lastTime = time

        life += ((playing ? 1 : 0) - life) * (playing ? 0.07 : 0.1)
        spin += dt * life

        for i in 0..<count {
            let target: Float
            if playing {
                let idle = Float(0.07 + 0.05 * sin(time * 1.3 + Double(i) * 0.45))
                let incoming: Float = (raw != nil && i < raw!.count) ? raw![i] : 0
                target = max(incoming, idle)
            } else {
                target = Self.offLevel
            }
            let speed: Float = target > values[i] ? 0.55 : 0.12
            values[i] += (target - values[i]) * speed
        }
        return values
    }
}

/// The visualizer for whatever is current. Playing: comes alive in the song's colours and reacts
/// to the audio. Paused: powers down to the still white sphere.
struct LiveVisualizer: View {
    @EnvironmentObject private var player: PlayerController
    @ObservedObject private var power = PowerState.shared
    @AppStorage("visualizerSaver") private var saverMode: VisualizerSaver = .auto
    @AppStorage("beatPulse") private var beatPulse = true
    let style: VisualizerStyle
    let seed: UInt64
    var detailed = true
    @State private var smoother = LevelSmoother()

    var body: some View {
        let playing = player.isPlaying
        let saving = saverMode.isActive(power)
        // Battery saver: 30 frames a second instead of the screen's full rate, and the lighter drawing.
        let interval: Double? = playing ? (saving ? 1.0 / 30 : nil) : (saving ? 1.0 / 8 : 1.0 / 20)
        // Beat lock: only for songs with a clear, analysed beat.
        let beat = beatPulse ? player.current?.analysis.flatMap { $0.hasSteadyBeat ? $0 : nil } : nil
        TimelineView(.animation(minimumInterval: interval, paused: false)) { timeline in
            Canvas { context, size in
                let time = timeline.date.timeIntervalSinceReferenceDate
                let raw = playing ? player.spectrum.snapshot() : nil
                let levels = smoother.update(raw: raw, time: time, count: AudioSpectrum.bandCount, playing: playing)
                let life = smoother.life
                var pulse = 0.0
                if playing, let beat {
                    // Where we are between beats (0 = on the beat), from the exact playback position.
                    var phase = (player.preciseTime - beat.beatOffset) / beat.beatPeriod
                    phase -= floor(phase)
                    pulse = exp(-phase * 6) * life
                }
                // Powered off it's always the sphere; the chosen shape takes over as it comes alive.
                let shape: VisualizerStyle = life < 0.5 ? .sphere : style
                VisualizerRenderer.draw(context, size: size, levels: levels, time: smoother.spin + Double(seed % 100),
                                        style: shape, palette: VisualizerPalette(seed: seed, life: life),
                                        detailed: detailed && !saving, pulse: pulse)
            }
        }
    }
}

/// When the visualizer saves battery.
enum VisualizerSaver: String, CaseIterable, Identifiable {
    case auto, always, off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "When Battery Is Low"
        case .always: return "Always"
        case .off: return "Never"
        }
    }

    func isActive(_ power: PowerState) -> Bool {
        switch self {
        case .auto: return power.isLow
        case .always: return true
        case .off: return false
        }
    }
}

/// Low Power Mode and battery level, kept current.
final class PowerState: ObservableObject {
    static let shared = PowerState()

    @Published private(set) var lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    @Published private(set) var batteryLevel: Float = -1
    @Published private(set) var charging = false
    private var tokens: [NSObjectProtocol] = []

    /// Low Power Mode on, or under 20% and not charging.
    var isLow: Bool { lowPowerMode || (!charging && batteryLevel >= 0 && batteryLevel <= 0.2) }

    private init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        update()
        let center = NotificationCenter.default
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, UIDevice.batteryLevelDidChangeNotification,
                     UIDevice.batteryStateDidChangeNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.update() })
        }
    }

    private func update() {
        lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        batteryLevel = UIDevice.current.batteryLevel
        let state = UIDevice.current.batteryState
        charging = state == .charging || state == .full
    }
}

/// A still frame of the visualizer, used as the picture for a song, album or playlist.
/// `poweredOff` (how songs that aren't playing look): an even, still, white sphere.
struct GeneratedArt: View {
    let seed: UInt64
    var style: VisualizerStyle = .ring
    var detailed = false
    var poweredOff = false

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            let count = detailed ? 48 : 24
            if poweredOff {
                let levels = Array(repeating: LevelSmoother.offLevel, count: count)
                VisualizerRenderer.draw(context, size: size, levels: levels, time: 0.6,
                                        style: .sphere, palette: .poweredOff, detailed: detailed)
            } else {
                let levels = VisualizerRenderer.staticLevels(seed: seed, count: count)
                VisualizerRenderer.draw(context, size: size, levels: levels, time: Double(seed % 1000) / 37,
                                        style: style, palette: VisualizerPalette(seed: seed), detailed: detailed)
            }
        }
    }
}
