import SwiftUI

// The pet orb's looks, stats and drawing. Shared by the app and the Home Screen widget.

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
struct OrbStats: Equatable, Codable {
    var streak = 0
    var longestStreak = 0
    var totalHours = 0.0
    /// Colour of the week (0–1 hue).
    var hue = 0.75
    var mood = "quiet"
    var asleep = true
    var playedToday = false
    /// When music last played (the widget works out sleep from this as time passes).
    var lastHeard: Date? = nil
    /// The first time you played anything in Vela (its birthday).
    var born: Date? = nil
    /// Extra size from daily habits (0 to about 0.11), set by the app.
    var habitGrowth: Double? = nil

    /// How many years old it turns today, if today is its birthday.
    func birthdayAge(on date: Date = Date()) -> Int? {
        guard let born else { return nil }
        let calendar = Calendar.current
        let b = calendar.dateComponents([.year, .month, .day], from: born)
        let n = calendar.dateComponents([.year, .month, .day], from: date)
        guard let bornYear = b.year, let year = n.year, year > bornYear else { return nil }
        if n.month == b.month && n.day == b.day { return year - bornYear }
        // Born on 29 February: celebrates on the 28th in other years.
        if b.month == 2 && b.day == 29 && n.month == 2 && n.day == 28,
           let tomorrow = calendar.date(byAdding: .day, value: 1, to: date),
           calendar.component(.month, from: tomorrow) == 3 {
            return year - bornYear
        }
        return nil
    }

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

}

/// What the orb widget shows, written by the app.
struct OrbWidgetState: Codable {
    var name: String
    var look: String
    var stats: OrbStats
    var updated: Date
    /// The mood from the playing song's tags.
    var weather: OrbWeather? = nil
    /// The playing song's colour (the orb glows in it while music plays).
    var songHue: Double? = nil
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
    /// Beats played so far in the current song (fractional), to hop in time with the music.
    var beats: (() -> Double?)? = nil
    /// Fixed moment to draw (for still pictures such as the widget).
    var stillTime = 12.3
    /// The mood from the playing song's tags (fire for "gym", rain for "rainy"…).
    var weather: OrbWeather = .none
    /// Being petted since (held down), and when the petting stopped (it fades back).
    var pettingSince: Date? = nil
    var pettingEnded: Date = .distantPast
    /// The colour of the song playing (nil: the orb's own colour).
    var songHue: Double? = nil
    /// Animation speed: follows the playback speed (slow motion when slowed, zippy when sped up).
    var tempo: Double = 1

    var body: some View {
        let party = stats.birthdayAge() != nil
        if animated {
            TimelineView(.animation(minimumInterval: frameInterval)) { timeline in
                canvas(time: timeline.date.timeIntervalSinceReferenceDate * tempo, party: party)
            }
        } else {
            canvas(time: stillTime, party: party)
        }
    }

    /// Smooth while dancing or being petted; a calmer rate when idle, and slower still in Low Power Mode.
    private var frameInterval: Double {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return 1.0 / 10 }
        return playing || pettingSince != nil ? 1.0 / 30 : 1.0 / 15
    }

    private func canvas(time: Double, party: Bool) -> some View {
        let poke = max(0, 1 - Date().timeIntervalSince(pokedAt) / 0.6)
        let beat = beats?()
        let now = Date()
        let pet: Double
        if let since = pettingSince {
            pet = min(1, now.timeIntervalSince(since) / 0.4)
        } else {
            pet = max(0, 1 - now.timeIntervalSince(pettingEnded) / 0.6)
        }
        let painter = OrbPainter(stats: stats, look: look, playing: playing, time: time, poke: poke, beat: beat,
                                 weather: weather, party: party, pet: pet, songHue: songHue)
        return Canvas { context, size in
            painter.draw(in: &context, size: size)
        }
    }
}

/// All the orb's drawing, kept out of the view so each step has plain types.
struct OrbPainter {
    let stats: OrbStats
    let look: OrbLook
    let playing: Bool
    let time: Double
    let poke: Double
    var beat: Double? = nil
    var weather: OrbWeather = .none
    var party = false
    /// 0…1 while being petted: bigger glow, happy closed eyes, rosy cheeks.
    var pet: Double = 0
    /// While a song plays, the orb glows in its colour.
    var songHue: Double? = nil

    /// 1 right on a beat, falling to 0 just after (for the hop).
    private var beatKick: Double {
        guard let beat else { return 0 }
        let phase = beat - floor(beat)
        return exp(-phase * 5)
    }

    private var awake: Bool { playing || !stats.asleep || pet > 0 }

    private func color(_ shift: Double = 0, saturation: Double = 0.75, brightness: Double = 1, opacity: Double = 1) -> Color {
        var hue = (songHue ?? stats.hue) + shift
        if look == .nova { hue += time * 0.05 }
        hue -= floor(hue)
        let sat = awake ? saturation : saturation * 0.35
        return Color(hue: hue, saturation: sat, brightness: brightness, opacity: opacity)
    }

    func draw(in context: inout GraphicsContext, size: CGSize) {
        let side = Double(min(size.width, size.height))
        let sway = moodOffset(side: side)
        let center = CGPoint(x: size.width / 2 + sway.x, y: size.height / 2 + CGFloat(bob(side)) + sway.y)
        let stageScale = 0.5 + 0.07 * Double(stats.stage) + (stats.habitGrowth ?? 0)
        let speed: Double = playing ? 4.2 : (awake ? 1.6 : 0.8)
        let breathe: Double = beat != nil ? 1 + 0.07 * beatKick : 1 + (awake ? 0.045 : 0.025) * sin(time * speed)
        let squish: Double = 1 + 0.06 * pet + 0.015 * pet * sin(time * 40)
        let radius = side * 0.3 * stageScale * breathe * (1 + 0.12 * sin(poke * .pi)) * squish

        drawGlow(&context, center: center, radius: radius)
        drawWeatherBehind(&context, center: center, radius: radius, side: side, size: size)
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
        drawWeatherFront(&context, center: center, radius: radius, side: side, size: size)
        if party { drawParty(&context, center: center, radius: radius, side: side, size: size) }
    }

    private func bob(_ side: Double) -> Double {
        if let beat {
            // A little hop on every beat.
            let phase = beat - floor(beat)
            return -sin(phase * .pi) * side * 0.06 * moodHop
        }
        let speed: Double = playing ? 4.2 * moodSpeed : 1.1
        let amount: Double = awake ? side * 0.025 * moodHop : side * 0.008
        return sin(time * speed) * amount
    }

    private func drawGlow(_ context: inout GraphicsContext, center: CGPoint, radius: Double) {
        let glow = radius * ((awake ? 2.1 : 1.5) + 0.5 * pet)
        let rect = CGRect(x: center.x - glow, y: center.y - glow, width: glow * 2, height: glow * 2)
        let glowOpacity: Double = (awake ? 0.55 : 0.18) + 0.3 * pet
        let gradient = Gradient(colors: [color(opacity: glowOpacity), color(opacity: 0)])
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
        if pet > 0.4 {
            // Being petted: happy closed eyes (^ ^) and rosy cheeks.
            for side in [-1.0, 1.0] {
                var lid = Path()
                let x = center.x + eyeGap * CGFloat(side)
                lid.addArc(center: CGPoint(x: x, y: eyeY + CGFloat(radius * 0.05)), radius: CGFloat(radius * 0.09),
                           startAngle: .degrees(200), endAngle: .degrees(340), clockwise: false)
                context.stroke(lid, with: .color(eyeColor), style: StrokeStyle(lineWidth: CGFloat(max(1.2, radius * 0.05)), lineCap: .round))
                let cheekX = x + CGFloat(radius * 0.12 * side)
                let cheekY = eyeY + CGFloat(radius * 0.2)
                let cheekR = CGFloat(radius * 0.09)
                let cheek = CGRect(x: cheekX - cheekR, y: cheekY - cheekR * 0.6, width: cheekR * 2, height: cheekR * 1.2)
                context.fill(Path(ellipseIn: cheek), with: .color(Color(hue: 0.97, saturation: 0.6, brightness: 1, opacity: 0.55 * pet)))
            }
            var smile = Path()
            let y = eyeY + CGFloat(radius * 0.26)
            smile.addArc(center: CGPoint(x: center.x, y: y - CGFloat(radius * 0.1)), radius: CGFloat(radius * 0.14),
                         startAngle: .degrees(30), endAngle: .degrees(150), clockwise: false)
            context.stroke(smile, with: .color(eyeColor), style: StrokeStyle(lineWidth: CGFloat(max(1.2, radius * 0.05)), lineCap: .round))
        } else if awake {
            // Blink for a moment every few seconds.
            if playing && weather != .none {
                // Each tag mood has its own face (the orb keeps its colour).
                drawMoodEyes(&context, center: center, radius: radius, eyeY: eyeY, eyeGap: eyeGap, eyeColor: eyeColor)
            } else {
                let phase = time.truncatingRemainder(dividingBy: 4.3)
                let open: Double = phase < 0.14 ? 0.15 : 1
                let w = CGFloat(radius * 0.13)
                let h = CGFloat(radius * 0.22 * open)
                for side in [-1.0, 1.0] {
                    let x = center.x + eyeGap * CGFloat(side)
                    let rect = CGRect(x: x - w / 2, y: eyeY - h / 2, width: w, height: h)
                    context.fill(Path(roundedRect: rect, cornerRadius: w / 2), with: .color(eyeColor))
                }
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