import SwiftUI

// The pet orb: a small glowing creature on the launcher that lives on your listening.
// Its size follows your streak, its colour your week's mood; it sleeps when you've been
// away and unlocks new looks as you listen more. Switch it off in Listen › Settings › Look.

/// Looks the orb can wear, unlocked by listening.
enum OrbLook: String, CaseIterable, Identifiable {
    case spark, ringed, halo, moons, aurora, crown, nova

    var id: String { rawValue }

    var name: String {
        switch self {
        case .spark: return "Spark"
        case .ringed: return "Ringed"
        case .halo: return "Halo"
        case .moons: return "Twin Moons"
        case .aurora: return "Aurora"
        case .crown: return "Star Crown"
        case .nova: return "Nova"
        }
    }

    var requirement: String {
        switch self {
        case .spark: return "Always yours"
        case .ringed: return "A 3-day streak"
        case .halo: return "10 hours of listening"
        case .moons: return "A 7-day streak"
        case .aurora: return "50 hours of listening"
        case .crown: return "A 30-day streak"
        case .nova: return "150 hours of listening"
        }
    }

    /// 0...1 progress toward unlocking.
    func progress(_ stats: OrbStats) -> Double {
        let value: Double
        switch self {
        case .spark: return 1
        case .ringed: value = Double(stats.longestStreak) / 3
        case .halo: value = stats.totalHours / 10
        case .moons: value = Double(stats.longestStreak) / 7
        case .aurora: value = stats.totalHours / 50
        case .crown: value = Double(stats.longestStreak) / 30
        case .nova: value = stats.totalHours / 150
        }
        return min(1, max(0, value))
    }

    func isUnlocked(_ stats: OrbStats) -> Bool { progress(stats) >= 1 }
}

/// Everything the orb reflects, worked out from listening history.
struct OrbStats: Equatable {
    var streak = 0
    var longestStreak = 0
    var totalHours = 0.0
    /// Colour of the week (0–1 hue).
    var hue = 0.75
    var mood = "quiet"
    var asleep = true
    var playedToday = false

    /// 0 (tiny ember) … 5 (star), from the current streak.
    var stage: Int {
        switch streak {
        case 0: return 0
        case 1...2: return 1
        case 3...6: return 2
        case 7...13: return 3
        case 14...29: return 4
        default: return 5
        }
    }

    var stageName: String { ["Ember", "Spark", "Glow", "Bloom", "Radiant", "Star"][stage] }

    static func compute(history: ListeningHistory, library: MusicLibrary) -> OrbStats {
        var stats = OrbStats()
        let events = history.events
        let streaks = StatsReport.streaks(events)
        stats.streak = streaks.current
        stats.longestStreak = streaks.longest
        var total = 0.0
        for event in events { total += event.seconds }
        stats.totalHours = total / 3600

        let now = Date()
        let calendar = Calendar.current
        if let last = events.max(by: { $0.start < $1.start }) {
            let lastHeard = last.start.addingTimeInterval(last.seconds)
            stats.asleep = now.timeIntervalSince(lastHeard) > 36 * 3600
            stats.playedToday = calendar.isDateInToday(last.start)
        }

        // The week's mood: energy of what you played (once songs are analysed), otherwise their colours.
        let weekAgo = now.addingTimeInterval(-7 * 86400)
        var energySum = 0.0, energyWeight = 0.0
        var hueX = 0.0, hueY = 0.0
        for event in events where event.start > weekAgo && event.seconds > 0 {
            let weight = event.seconds
            if let analysis = library.track(event.trackID)?.analysis {
                energySum += analysis.energy * weight
                energyWeight += weight
            }
            let songHue = VisualizerPalette(seed: ArtSeed.of(event.trackID)).hue
            hueX += cos(songHue * 2 * .pi) * weight
            hueY += sin(songHue * 2 * .pi) * weight
        }
        if energyWeight >= 600 {
            let energy = energySum / energyWeight
            var hue = 0.6 + energy * 0.42
            hue -= floor(hue)
            stats.hue = hue
            switch energy {
            case ..<0.35: stats.mood = "calm"
            case ..<0.55: stats.mood = "dreamy"
            case ..<0.72: stats.mood = "upbeat"
            default: stats.mood = "fired up"
            }
        } else if hueX != 0 || hueY != 0 {
            var hue = atan2(hueY, hueX) / (2 * .pi)
            if hue < 0 { hue += 1 }
            stats.hue = hue
            stats.mood = "colourful"
        }
        return stats
    }
}

// MARK: - Drawing

/// The orb itself. `animated: false` draws a still (for the looks grid).
struct OrbView: View {
    let stats: OrbStats
    let look: OrbLook
    var playing = false
    var animated = true
    /// When it was last tapped (it gives a little bounce).
    var pokedAt: Date = .distantPast

    var body: some View {
        if animated {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                canvas(time: timeline.date.timeIntervalSinceReferenceDate)
            }
        } else {
            canvas(time: 12.3)
        }
    }

    private func canvas(time: Double) -> some View {
        let poke = max(0, 1 - Date().timeIntervalSince(pokedAt) / 0.6)
        return Canvas { context, size in
            OrbPainter(stats: stats, look: look, playing: playing, time: time, poke: poke).draw(in: &context, size: size)
        }
    }
}

/// All the orb's drawing, kept out of the view so each step has plain types.
private struct OrbPainter {
    let stats: OrbStats
    let look: OrbLook
    let playing: Bool
    let time: Double
    let poke: Double

    private var awake: Bool { playing || !stats.asleep }

    private func color(_ shift: Double = 0, saturation: Double = 0.75, brightness: Double = 1, opacity: Double = 1) -> Color {
        var hue = stats.hue + shift
        if look == .nova { hue += time * 0.05 }
        hue -= floor(hue)
        let sat = awake ? saturation : saturation * 0.35
        return Color(hue: hue, saturation: sat, brightness: brightness, opacity: opacity)
    }

    func draw(in context: inout GraphicsContext, size: CGSize) {
        let side = Double(min(size.width, size.height))
        let center = CGPoint(x: size.width / 2, y: size.height / 2 + CGFloat(bob(side)))
        let stageScale = 0.5 + 0.07 * Double(stats.stage)
        let breathe = 1 + (awake ? 0.045 : 0.025) * sin(time * (playing ? 4.2 : (awake ? 1.6 : 0.8)))
        let radius = side * 0.3 * stageScale * breathe * (1 + 0.12 * sin(poke * .pi))

        drawGlow(&context, center: center, radius: radius)
        if look == .aurora { drawAurora(&context, center: center, radius: radius) }
        if look == .ringed { drawRing(&context, center: center, radius: radius, front: false) }
        if look == .moons { drawMoons(&context, center: center, radius: radius, front: false) }
        drawBody(&context, center: center, radius: radius)
        drawFace(&context, center: center, radius: radius)
        if look == .ringed { drawRing(&context, center: center, radius: radius, front: true) }
        if look == .moons { drawMoons(&context, center: center, radius: radius, front: true) }
        if look == .halo { drawHalo(&context, center: center, radius: radius) }
        if look == .crown { drawCrown(&context, center: center, radius: radius) }
        drawSparks(&context, center: center, radius: radius, side: side)
        if !awake { drawSleep(&context, center: center, radius: radius) }
    }

    private func bob(_ side: Double) -> Double {
        let speed: Double = playing ? 4.2 : 1.1
        let amount: Double = awake ? side * 0.025 : side * 0.008
        return sin(time * speed) * amount
    }

    private func drawGlow(_ context: inout GraphicsContext, center: CGPoint, radius: Double) {
        let glow = radius * (awake ? 2.1 : 1.5)
        let rect = CGRect(x: center.x - glow, y: center.y - glow, width: glow * 2, height: glow * 2)
        let gradient = Gradient(colors: [color(opacity: awake ? 0.55 : 0.18), color(opacity: 0)])
        context.fill(Path(ellipseIn: rect),
                     with: .radialGradient(gradient, center: center, startRadius: radius * 0.4, endRadius: glow))
    }

    private func blobPath(center: CGPoint, radius: Double) -> Path {
        var path = Path()
        let wobble: Double = playing ? 0.07 : (awake ? 0.04 : 0.015)
        let count = 72
        for i in 0...count {
            let angle = Double(i) / Double(count) * 2 * .pi
            let waveA: Double = sin(3 * angle + time * 1.3) * wobble
            let waveB: Double = sin(5 * angle - time * 2.1) * wobble * 0.6
            let wave: Double = waveA + waveB
            let r = radius * (1 + wave)
            let point = CGPoint(x: center.x + CGFloat(cos(angle) * r), y: center.y + CGFloat(sin(angle) * r))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }

    private func drawBody(_ context: inout GraphicsContext, center: CGPoint, radius: Double) {
        let path = blobPath(center: center, radius: radius)
        let highlight = CGPoint(x: center.x - CGFloat(radius * 0.3), y: center.y - CGFloat(radius * 0.35))
        let gradient = Gradient(colors: [Color.white.opacity(awake ? 0.95 : 0.7),
                                         color(saturation: 0.55, brightness: 1),
                                         color(0.06, saturation: 0.85, brightness: awake ? 0.75 : 0.45)])
        context.fill(path, with: .radialGradient(gradient, center: highlight, startRadius: 0, endRadius: radius * 1.5))
        context.stroke(path, with: .color(Color.white.opacity(0.18)), lineWidth: 1)
    }

    private func drawFace(_ context: inout GraphicsContext, center: CGPoint, radius: Double) {
        let eyeY = center.y - CGFloat(radius * 0.05)
        let eyeGap = CGFloat(radius * 0.3)
        let eyeColor = Color.black.opacity(0.7)
        if awake {
            // Blink for a moment every few seconds.
            let phase = time.truncatingRemainder(dividingBy: 4.3)
            let open: Double = phase < 0.14 ? 0.15 : 1
            let w = CGFloat(radius * 0.13)
            let h = CGFloat(radius * 0.22 * open)
            for side in [-1.0, 1.0] {
                let x = center.x + eyeGap * CGFloat(side)
                let rect = CGRect(x: x - w / 2, y: eyeY - h / 2, width: w, height: h)
                context.fill(Path(roundedRect: rect, cornerRadius: w / 2), with: .color(eyeColor))
            }
            if playing || stats.playedToday {
                var smile = Path()
                let y = eyeY + CGFloat(radius * 0.26)
                smile.addArc(center: CGPoint(x: center.x, y: y - CGFloat(radius * 0.1)), radius: CGFloat(radius * 0.14),
                             startAngle: .degrees(30), endAngle: .degrees(150), clockwise: false)
                context.stroke(smile, with: .color(eyeColor), style: StrokeStyle(lineWidth: CGFloat(max(1.2, radius * 0.05)), lineCap: .round))
            }
        } else {
            // Asleep: closed, curved eyes.
            for side in [-1.0, 1.0] {
                var lid = Path()
                let x = center.x + eyeGap * CGFloat(side)
                lid.addArc(center: CGPoint(x: x, y: eyeY - CGFloat(radius * 0.04)), radius: CGFloat(radius * 0.09),
                           startAngle: .degrees(20), endAngle: .degrees(160), clockwise: false)
                context.stroke(lid, with: .color(eyeColor), style: StrokeStyle(lineWidth: CGFloat(max(1.2, radius * 0.045)), lineCap: .round))
            }
        }
    }

    private func drawRing(_ context: inout GraphicsContext, center: CGPoint, radius: Double, front: Bool) {
        let rx = radius * 1.65
        let ry = radius * 0.42
        let tilt = -0.25
        var path = Path()
        let steps = 40
        for i in 0...steps {
            // Front half runs along the bottom of the ellipse (sin > 0).
            let angle = (front ? 0 : Double.pi) + Double(i) / Double(steps) * Double.pi
            let x: Double = cos(angle) * rx
            let y: Double = sin(angle) * ry
            let turnedX: Double = x * cos(tilt) - y * sin(tilt)
            let turnedY: Double = x * sin(tilt) + y * cos(tilt)
            let point = CGPoint(x: center.x + CGFloat(turnedX), y: center.y + CGFloat(turnedY))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        context.stroke(path, with: .color(color(0.08, saturation: 0.5, opacity: front ? 0.95 : 0.5)),
                       style: StrokeStyle(lineWidth: CGFloat(max(1.5, radius * 0.1)), lineCap: .round))
    }

    private func drawHalo(_ context: inout GraphicsContext, center: CGPoint, radius: Double) {
        let y = center.y - CGFloat(radius * 1.32 + sin(time * 1.4) * radius * 0.05)
        let rect = CGRect(x: center.x - CGFloat(radius * 0.62), y: y - CGFloat(radius * 0.14),
                          width: CGFloat(radius * 1.24), height: CGFloat(radius * 0.28))
        context.stroke(Path(ellipseIn: rect), with: .color(Color(hue: 0.13, saturation: 0.55, brightness: 1, opacity: 0.95)),
                       lineWidth: CGFloat(max(1.5, radius * 0.08)))
    }

    private func drawMoons(_ context: inout GraphicsContext, center: CGPoint, radius: Double, front: Bool) {
        for (index, speed) in [0.9, -0.6].enumerated() {
            let angle = time * speed + Double(index) * 2.4
            let depth = sin(angle)
            guard (depth > 0) == front else { continue }
            let x = cos(angle) * radius * 1.7
            let y = depth * radius * 0.45 - radius * 0.1 * Double(index)
            let size: Double = index == 0 ? 0.2 : 0.14
            let r: Double = radius * size * (1 + depth * 0.15)
            let rect = CGRect(x: center.x + CGFloat(x - r), y: center.y + CGFloat(y - r), width: CGFloat(r * 2), height: CGFloat(r * 2))
            context.fill(Path(ellipseIn: rect), with: .color(color(0.15 * Double(index + 1), saturation: 0.3, brightness: 1)))
        }
    }

    private func drawAurora(_ context: inout GraphicsContext, center: CGPoint, radius: Double) {
        for band in 0..<3 {
            var path = Path()
            let offset = Double(band) * 0.8
            for i in 0...30 {
                let t = Double(i) / 30
                let x = center.x + CGFloat((t - 0.5) * radius * 3.4)
                let wave = sin(t * 6 + time * 1.5 + offset) * radius * 0.18
                let y = center.y + CGFloat(radius * (0.55 + 0.22 * Double(band)) + wave)
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(path, with: .color(color(0.12 * Double(band) + 0.3, saturation: 0.7, opacity: 0.45)),
                           style: StrokeStyle(lineWidth: CGFloat(radius * 0.16), lineCap: .round))
        }
    }

    private func drawCrown(_ context: inout GraphicsContext, center: CGPoint, radius: Double) {
        for i in 0..<5 {
            let angle = (-150.0 + Double(i) * 30.0) * .pi / 180
            let twinkle = 0.75 + 0.25 * sin(time * 3 + Double(i))
            let p = CGPoint(x: center.x + CGFloat(cos(angle) * radius * 1.3), y: center.y + CGFloat(sin(angle) * radius * 1.3))
            star(&context, at: p, size: radius * 0.17 * twinkle, color: Color(hue: 0.13, saturation: 0.5, brightness: 1))
        }
    }

    private func drawSparks(_ context: inout GraphicsContext, center: CGPoint, radius: Double, side: Double) {
        guard awake else { return }
        let count = 2 + stats.stage * 2
        for i in 0..<count {
            let seed = Double(i) * 1.618
            let angle = seed * 2.4 + time * (0.25 + 0.05 * Double(i % 3))
            let distance = radius * (1.35 + 0.35 * sin(seed * 3 + time * 0.7))
            let twinkle = 0.5 + 0.5 * sin(time * 2.6 + seed * 5)
            let p = CGPoint(x: center.x + CGFloat(cos(angle) * distance), y: center.y + CGFloat(sin(angle) * distance))
            let r = CGFloat(max(0.8, side * 0.012 * twinkle))
            let dot = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
            let opacity: Double = 0.4 + 0.6 * twinkle
            context.fill(Path(ellipseIn: dot), with: .color(color(0.05, saturation: 0.35, opacity: opacity)))
        }
    }

    private func drawSleep(_ context: inout GraphicsContext, center: CGPoint, radius: Double) {
        for i in 0..<3 {
            let phase = (time * 0.35 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
            let x = center.x + CGFloat(radius * (0.9 + phase * 0.6))
            let y = center.y - CGFloat(radius * (0.6 + phase * 1.1))
            let fontSize = CGFloat(max(7, radius * (0.28 + phase * 0.25)))
            let text = Text("z").font(.system(size: fontSize, weight: .bold, design: .rounded))
                .foregroundColor(Color.white.opacity(0.75 * (1 - phase)))
            context.draw(text, at: CGPoint(x: x, y: y))
        }
    }

    private func star(_ context: inout GraphicsContext, at p: CGPoint, size: Double, color: Color) {
        var path = Path()
        for i in 0..<8 {
            let angle = Double(i) * .pi / 4 - .pi / 2
            let r = i % 2 == 0 ? size : size * 0.35
            let point = CGPoint(x: p.x + CGFloat(cos(angle) * r), y: p.y + CGFloat(sin(angle) * r))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        context.fill(path, with: .color(color))
    }
}

// MARK: - On the launcher

/// The orb with its status line, for the launcher header.
struct LauncherOrb: View {
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: PlayerController
    @AppStorage("orbName") private var name = "Wisp"
    @AppStorage("orbLook") private var lookRaw = OrbLook.spark.rawValue
    @AppStorage("orbSeenLooks") private var seenLooks = "spark"
    @State private var pokedAt = Date.distantPast
    @State private var showSheet = false

    var body: some View {
        let stats = OrbStats.compute(history: history, library: library)
        let look = OrbLook(rawValue: lookRaw) ?? .spark
        let hasNew = Self.hasNewLook(stats: stats, seen: seenLooks)
        Button {
            Haptics.tap()
            pokedAt = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showSheet = true }
        } label: {
            OrbView(stats: stats, look: look, playing: player.isPlaying, pokedAt: pokedAt)
                .frame(width: 96, height: 96)
                .overlay(alignment: .topTrailing) {
                    if hasNew {
                        Text("NEW")
                            .font(.system(size: 9, weight: .heavy))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color(hue: stats.hue, saturation: 0.7, brightness: 1)))
                            .foregroundStyle(.black)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name), your pet orb. \(Self.status(name: name, stats: stats, playing: player.isPlaying))")
        .sheet(isPresented: $showSheet) {
            OrbSheet(stats: stats)
        }
    }

    static func hasNewLook(stats: OrbStats, seen: String) -> Bool {
        let seenNames = Set(seen.split(separator: ",").map(String.init))
        for look in OrbLook.allCases where look.isUnlocked(stats) && !seenNames.contains(look.rawValue) {
            return true
        }
        return false
    }

    static func status(name: String, stats: OrbStats, playing: Bool) -> String {
        if playing { return "\(name) is dancing" }
        if stats.asleep { return "\(name) is asleep. Play something to wake it." }
        if stats.streak > 0 { return "\(name) is glowing · \(stats.streak)-day streak" }
        return "\(name) is waiting for a song today"
    }
}

/// Status line under the launcher title.
struct OrbStatusLine: View {
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: PlayerController
    @AppStorage("orbName") private var name = "Wisp"

    var body: some View {
        let stats = OrbStats.compute(history: history, library: library)
        Text(LauncherOrb.status(name: name, stats: stats, playing: player.isPlaying))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(2)
    }
}

// MARK: - Orb sheet

struct OrbSheet: View {
    let stats: OrbStats
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: PlayerController
    @AppStorage("orbName") private var name = "Wisp"
    @AppStorage("orbLook") private var lookRaw = OrbLook.spark.rawValue
    @AppStorage("orbSeenLooks") private var seenLooks = "spark"
    @AppStorage("orbEnabled") private var enabled = true
    @State private var pokedAt = Date.distantPast

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 12)]

    var body: some View {
        let look = OrbLook(rawValue: lookRaw) ?? .spark
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    OrbView(stats: stats, look: look, playing: player.isPlaying, pokedAt: pokedAt)
                        .frame(width: 220, height: 220)
                        .onTapGesture {
                            Haptics.tap()
                            pokedAt = Date()
                        }
                    TextField("Name", text: $name)
                        .font(.title.weight(.heavy))
                        .multilineTextAlignment(.center)
                        .submitLabel(.done)
                    Text("\(stats.stageName) · \(LauncherOrb.status(name: name, stats: stats, playing: player.isPlaying))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    HStack(spacing: 10) {
                        statTile("\(stats.streak)", "day streak", "flame.fill")
                        statTile("\(stats.longestStreak)", "longest", "trophy.fill")
                        statTile(String(format: "%.0f", stats.totalHours), "hours", "clock.fill")
                    }
                    Text(moodLine)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Looks").font(.title3.weight(.bold))
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(OrbLook.allCases) { option in
                                lookTile(option, selected: option == look)
                            }
                        }
                    }

                    Toggle("Show on the Launcher", isOn: $enabled)
                        .padding(14)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    Text("It grows with your streak (\(stats.stageName) now; up to Star at 30 days), takes on the colour of the music you played this week, and falls asleep after a day and a half without music.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear {
                // Everything unlocked so far has now been seen.
                let unlocked = OrbLook.allCases.filter { $0.isUnlocked(stats) }.map(\.rawValue)
                seenLooks = unlocked.joined(separator: ",")
            }
        }
        .preferredColorScheme(.dark)
    }

    private var moodLine: String {
        if stats.mood == "quiet" { return "No music this week yet, so it's wearing its own colour." }
        return "Your week felt \(stats.mood), so it's glowing that colour."
    }

    private func statTile(_ value: String, _ label: String, _ symbol: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .foregroundStyle(Color(hue: stats.hue, saturation: 0.6, brightness: 1))
            Text(value).font(.title2.weight(.bold)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func lookTile(_ option: OrbLook, selected: Bool) -> some View {
        let unlocked = option.isUnlocked(stats)
        var awakeStats = stats
        awakeStats.asleep = false
        return Button {
            guard unlocked else { return }
            Haptics.tap()
            lookRaw = option.rawValue
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    OrbView(stats: awakeStats, look: option, animated: false)
                        .frame(width: 70, height: 70)
                        .opacity(unlocked ? 1 : 0.25)
                    if !unlocked {
                        Image(systemName: "lock.fill").foregroundStyle(.white.opacity(0.8))
                    }
                }
                Text(option.name).font(.caption.weight(.semibold))
                if unlocked {
                    Text(selected ? "Wearing" : "Tap to wear").font(.caption2).foregroundStyle(.secondary)
                } else {
                    ProgressView(value: option.progress(stats))
                        .tint(Color(hue: stats.hue, saturation: 0.6, brightness: 1))
                    Text(option.requirement).font(.caption2).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(selected ? 0.12 : 0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? Color(hue: stats.hue, saturation: 0.6, brightness: 1) : Color.clear, lineWidth: 2)
            )
        }
        .buttonStyle(.plain)
    }
}
