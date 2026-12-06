import SwiftUI

// The orb's moods from song tags (fire for "gym", rain for "rainy"…) and its birthday party.

enum OrbWeather: String, Codable, CaseIterable {
    case none, fire, rain, snow, sun, hearts, stars

    private static let keywords: [OrbWeather: Set<String>] = [
        .fire: ["gym", "workout", "run", "running", "hype", "lift", "lifting", "cardio", "pump", "fire", "hiit",
                "sport", "sports", "training", "beast", "rage", "boxing", "energy", "pregame"],
        .rain: ["rain", "rainy", "sad", "cry", "crying", "moody", "melancholy", "storm", "stormy", "grey", "gray",
                "heartbreak", "blue", "gloomy"],
        .snow: ["snow", "winter", "christmas", "xmas", "cold", "cozy", "cosy", "holidays", "frost", "ice"],
        .sun: ["sun", "sunny", "summer", "beach", "drive", "driving", "roadtrip", "road", "happy", "vacation",
               "holiday", "pool", "tropical", "morning"],
        .hearts: ["love", "romance", "romantic", "crush", "date", "wedding", "valentine", "valentines"],
        .stars: ["night", "late", "latenight", "midnight", "focus", "study", "studying", "space", "dream", "dreamy",
                 "sleep", "chill", "calm", "lofi", "ambient", "stargazing"],
    ]

    /// Moods you've picked for your own words (Orb › Tag Moods), stored as tag → mood name.
    /// "none" means that word leaves the orb alone.
    static let customKey = "orbTagMoods"

    static var custom: [String: OrbWeather] {
        let raw = UserDefaults.standard.dictionary(forKey: customKey) as? [String: String] ?? [:]
        var result: [String: OrbWeather] = [:]
        for (tag, name) in raw { if let mood = OrbWeather(rawValue: name) { result[tag] = mood } }
        return result
    }

    static func setCustom(_ mood: OrbWeather?, for tag: String) {
        var raw = UserDefaults.standard.dictionary(forKey: customKey) as? [String: String] ?? [:]
        raw[tag.lowercased()] = mood?.rawValue
        UserDefaults.standard.set(raw, forKey: customKey)
    }

    /// The mood a word gives by itself (ignoring your own picks).
    static func automatic(for tag: String) -> OrbWeather {
        builtIn(tags: [tag])
    }

    /// The first tag that means something to the orb (your own picks win).
    static func from(tags: [String]) -> OrbWeather {
        let mine = custom
        for tag in tags {
            if let picked = mine[tag.lowercased()] {
                if picked == .none { continue }
                return picked
            }
            let auto = builtIn(tags: [tag])
            if auto != .none { return auto }
        }
        return .none
    }

    private static func builtIn(tags: [String]) -> OrbWeather {
        for tag in tags {
            let lower = tag.lowercased()
            let squashed = lower.filter { $0.isLetter }
            let words = lower.split { !$0.isLetter }.map(String.init)
            for kind in [OrbWeather.fire, .rain, .snow, .sun, .hearts, .stars] {
                guard let set = keywords[kind] else { continue }
                if set.contains(squashed) || words.contains(where: { set.contains($0) }) { return kind }
            }
        }
        return .none
    }

    /// The colour it glows in this mood (nil keeps its own).
    var hue: Double? {
        switch self {
        case .none: return nil
        case .fire: return 0.04
        case .rain: return 0.58
        case .snow: return 0.53
        case .sun: return 0.12
        case .hearts: return 0.94
        case .stars: return 0.7
        }
    }

    var title: String {
        switch self {
        case .none: return "No Mood"
        case .fire: return "Fire"
        case .rain: return "Rain"
        case .snow: return "Snow"
        case .sun: return "Sun"
        case .hearts: return "Hearts"
        case .stars: return "Stars"
        }
    }

    var emoji: String {
        switch self {
        case .none: return "\u{26AA}"
        case .fire: return "\u{1F525}"
        case .rain: return "\u{1F327}\u{FE0F}"
        case .snow: return "\u{2744}\u{FE0F}"
        case .sun: return "\u{2600}\u{FE0F}"
        case .hearts: return "\u{1F497}"
        case .stars: return "\u{2728}"
        }
    }

    /// "Wisp is …"
    var doing: String {
        switch self {
        case .none: return "dancing"
        case .fire: return "on fire"
        case .rain: return "dancing in the rain"
        case .snow: return "dancing in the snow"
        case .sun: return "soaking up the sun"
        case .hearts: return "in love with this one"
        case .stars: return "stargazing"
        }
    }
}

/// "1st", "2nd", "3rd", "4th"…
func orbOrdinal(_ n: Int) -> String {
    let tens = n % 100
    if tens >= 11 && tens <= 13 { return "\(n)th" }
    switch n % 10 {
    case 1: return "\(n)st"
    case 2: return "\(n)nd"
    case 3: return "\(n)rd"
    default: return "\(n)th"
    }
}

extension OrbPainter {
    /// A number from 0 to 1 that's always the same for a given seed.
    private func noise(_ seed: Double) -> Double {
        let x = sin(seed * 12.9898) * 43758.5453
        return x - floor(x)
    }

    private func dot(_ context: inout GraphicsContext, at p: CGPoint, radius r: Double, color: Color) {
        let rect = CGRect(x: p.x - CGFloat(r), y: p.y - CGFloat(r), width: CGFloat(r * 2), height: CGFloat(r * 2))
        context.fill(Path(ellipseIn: rect), with: .color(color))
    }

    func drawWeatherBehind(_ context: inout GraphicsContext, center: CGPoint, radius: Double, side: Double, size: CGSize) {
        switch weather {
        case .fire: drawFlames(&context, center: center, radius: radius, side: side, behind: true)
        case .sun: drawSunRays(&context, center: center, radius: radius)
        default: break
        }
    }

    func drawWeatherFront(_ context: inout GraphicsContext, center: CGPoint, radius: Double, side: Double, size: CGSize) {
        switch weather {
        case .fire: drawFlames(&context, center: center, radius: radius, side: side, behind: false)
        case .rain: drawRain(&context, center: center, radius: radius, side: side, size: size)
        case .snow: drawSnow(&context, side: side, size: size)
        case .hearts: drawFloating(&context, symbol: "\u{2665}", hue: 0.95, center: center, radius: radius, side: side)
        case .stars: drawFloating(&context, symbol: "\u{2726}", hue: 0.14, center: center, radius: radius, side: side)
        default: break
        }
    }

    // MARK: Fire

    private func drawFlames(_ context: inout GraphicsContext, center: CGPoint, radius: Double, side: Double, behind: Bool) {
        let count = behind ? 9 : 6
        for i in 0..<count {
            let seed = Double(i) + (behind ? 0 : 50)
            let speed: Double = 0.9 + noise(seed) * 0.6
            let phase: Double = (time * speed + noise(seed + 7)).truncatingRemainder(dividingBy: 1)
            let spread: Double = (noise(seed + 3) - 0.5) * radius * (behind ? 1.7 : 1.1)
            let sway: Double = sin(time * 5 + seed) * radius * 0.08 * phase
            let x: Double = Double(center.x) + spread * (1 - phase * 0.5) + sway
            let y: Double = Double(center.y) - radius * 0.55 - phase * radius * 1.3
            let r: Double = radius * (behind ? 0.3 : 0.18) * (1 - phase * 0.8)
            let hue: Double = 0.02 + phase * 0.1
            let opacity: Double = (1 - phase) * (behind ? 0.75 : 0.9)
            dot(&context, at: CGPoint(x: x, y: y), radius: r,
                color: Color(hue: hue, saturation: 0.9, brightness: 1, opacity: opacity))
        }
    }

    // MARK: Rain

    private func drawRain(_ context: inout GraphicsContext, center: CGPoint, radius: Double, side: Double, size: CGSize) {
        // A small cloud above, with drops falling past the orb.
        let cloudY: Double = Double(center.y) - radius * 1.55
        let cloudColor = Color(white: 0.75, opacity: 0.85)
        let puffs: [(Double, Double, Double)] = [(-0.45, 0.1, 0.32), (0, -0.05, 0.42), (0.45, 0.1, 0.3)]
        for puff in puffs {
            let p = CGPoint(x: Double(center.x) + puff.0 * radius, y: cloudY + puff.1 * radius)
            dot(&context, at: p, radius: radius * puff.2, color: cloudColor)
        }
        let dropColor = Color(hue: 0.57, saturation: 0.5, brightness: 1, opacity: 0.85)
        let fallTo: Double = Double(size.height)
        for i in 0..<10 {
            let seed = Double(i)
            let phase: Double = (time * (1.1 + noise(seed) * 0.5) + noise(seed + 2)).truncatingRemainder(dividingBy: 1)
            let x: Double = Double(center.x) + (noise(seed + 4) - 0.5) * radius * 1.6
            let startY: Double = cloudY + radius * 0.25
            let y: Double = startY + phase * (fallTo - startY)
            var path = Path()
            path.move(to: CGPoint(x: x, y: y))
            path.addLine(to: CGPoint(x: x - side * 0.008, y: y + side * 0.05))
            context.stroke(path, with: .color(dropColor), style: StrokeStyle(lineWidth: CGFloat(max(1, side * 0.012)), lineCap: .round))
        }
    }

    // MARK: Snow

    private func drawSnow(_ context: inout GraphicsContext, side: Double, size: CGSize) {
        let width = Double(size.width)
        let height = Double(size.height)
        for i in 0..<16 {
            let seed = Double(i)
            let phase: Double = (time * (0.15 + noise(seed) * 0.12) + noise(seed + 9)).truncatingRemainder(dividingBy: 1)
            let drift: Double = sin(time * 0.9 + seed * 2) * side * 0.04
            let x: Double = noise(seed + 5) * width + drift
            let y: Double = phase * height
            let r: Double = side * (0.008 + noise(seed + 1) * 0.012)
            dot(&context, at: CGPoint(x: x, y: y), radius: r, color: Color.white.opacity(0.85))
        }
    }

    // MARK: Sun

    private func drawSunRays(_ context: inout GraphicsContext, center: CGPoint, radius: Double) {
        let rays = 12
        let turn: Double = time * 0.3
        for i in 0..<rays {
            let angle: Double = Double(i) / Double(rays) * 2 * .pi + turn
            let pulse: Double = 0.85 + 0.15 * sin(time * 3 + Double(i))
            let inner: Double = radius * 1.25
            let outer: Double = radius * (1.6 + 0.2 * pulse)
            var path = Path()
            path.move(to: CGPoint(x: Double(center.x) + cos(angle) * inner, y: Double(center.y) + sin(angle) * inner))
            path.addLine(to: CGPoint(x: Double(center.x) + cos(angle) * outer, y: Double(center.y) + sin(angle) * outer))
            context.stroke(path, with: .color(Color(hue: 0.13, saturation: 0.7, brightness: 1, opacity: 0.8)),
                           style: StrokeStyle(lineWidth: CGFloat(max(1.5, radius * 0.09)), lineCap: .round))
        }
    }

    // MARK: Hearts and stars

    private func drawFloating(_ context: inout GraphicsContext, symbol: String, hue: Double, center: CGPoint, radius: Double, side: Double) {
        for i in 0..<6 {
            let seed = Double(i) + 20
            let phase: Double = (time * (0.25 + noise(seed) * 0.15) + noise(seed + 1)).truncatingRemainder(dividingBy: 1)
            let x: Double = Double(center.x) + (noise(seed + 2) - 0.5) * radius * 3 + sin(time * 2 + seed) * radius * 0.1
            let y: Double = Double(center.y) + radius * 0.8 - phase * radius * 2.6
            let fontSize: Double = max(7, side * (0.06 + noise(seed + 3) * 0.05))
            let opacity: Double = sin(phase * .pi)
            let text = Text(symbol).font(.system(size: CGFloat(fontSize), weight: .bold))
                .foregroundColor(Color(hue: hue, saturation: 0.55, brightness: 1, opacity: opacity))
            context.draw(text, at: CGPoint(x: x, y: y))
        }
    }

    // MARK: Birthday

    func drawParty(_ context: inout GraphicsContext, center: CGPoint, radius: Double, side: Double, size: CGSize) {
        // Confetti drifting down.
        let width = Double(size.width)
        let height = Double(size.height)
        for i in 0..<18 {
            let seed = Double(i) + 100
            let phase: Double = (time * (0.2 + noise(seed) * 0.15) + noise(seed + 1)).truncatingRemainder(dividingBy: 1)
            let x: Double = noise(seed + 2) * width + sin(time * 1.7 + seed) * side * 0.03
            let y: Double = phase * height
            let w: Double = side * 0.025
            let h: Double = side * 0.012
            var piece = context
            piece.translateBy(x: CGFloat(x), y: CGFloat(y))
            piece.rotate(by: .radians(time * 2 + seed))
            let rect = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
            piece.fill(Path(rect), with: .color(Color(hue: noise(seed + 3), saturation: 0.75, brightness: 1)))
        }

        // A party hat, tilted a little.
        let tilt: Double = -0.25 + sin(time * 2) * 0.05
        let baseY: Double = Double(center.y) - radius * 0.82
        let half: Double = radius * 0.32
        let tall: Double = radius * 0.8
        var hat = context
        hat.translateBy(x: center.x + CGFloat(radius * 0.18), y: CGFloat(baseY))
        hat.rotate(by: .radians(tilt))
        var cone = Path()
        cone.move(to: CGPoint(x: -half, y: 0))
        cone.addLine(to: CGPoint(x: 0, y: -tall))
        cone.addLine(to: CGPoint(x: half, y: 0))
        cone.closeSubpath()
        hat.fill(cone, with: .linearGradient(Gradient(colors: [Color(hue: 0.92, saturation: 0.7, brightness: 1),
                                                               Color(hue: 0.13, saturation: 0.8, brightness: 1)]),
                                              startPoint: CGPoint(x: -half, y: 0), endPoint: CGPoint(x: half, y: -tall)))
        for stripe in 1...2 {
            let t: Double = Double(stripe) / 3
            var line = Path()
            line.move(to: CGPoint(x: -half * (1 - t), y: -tall * t))
            line.addLine(to: CGPoint(x: half * (1 - t), y: -tall * t))
            hat.stroke(line, with: .color(Color.white.opacity(0.8)), lineWidth: CGFloat(max(1, radius * 0.05)))
        }
        let pom = CGRect(x: -radius * 0.1, y: -tall - radius * 0.1, width: radius * 0.2, height: radius * 0.2)
        hat.fill(Path(ellipseIn: pom), with: .color(.white))
    }
}

// MARK: - Mood faces and moves (tag moods no longer change the orb's colour)

extension OrbPainter {
    /// Rain sways side to side; snow shivers.
    func moodOffset(side: Double) -> CGPoint {
        guard playing else { return .zero }
        switch weather {
        case .rain: return CGPoint(x: sin(time * 1.3) * side * 0.03, y: 0)
        case .snow: return CGPoint(x: sin(time * 47) * side * 0.005, y: 0)
        default: return .zero
        }
    }

    /// How big the hops are: fire jumps higher, rain is mellow.
    var moodHop: Double {
        guard playing else { return 1 }
        switch weather {
        case .fire: return 1.6
        case .rain: return 0.6
        case .hearts: return 1.2
        default: return 1
        }
    }

    /// How fast it bobs between beats.
    var moodSpeed: Double {
        guard playing else { return 1 }
        switch weather {
        case .fire: return 1.5
        case .rain, .snow: return 0.7
        default: return 1
        }
    }

    func drawMoodEyes(_ context: inout GraphicsContext, center: CGPoint, radius: Double, eyeY: CGFloat, eyeGap: CGFloat, eyeColor: Color) {
        let r = CGFloat(radius)
        let line = StrokeStyle(lineWidth: max(1.2, r * 0.05), lineCap: .round)
        switch weather {
        case .none:
            return
        case .fire:
            // Fired up: wide eyes under determined brows.
            let w = r * 0.14
            let h = r * 0.24
            for side in [-1.0, 1.0] {
                let s = CGFloat(side)
                let x = center.x + eyeGap * s
                context.fill(Path(roundedRect: CGRect(x: x - w / 2, y: eyeY - h / 2, width: w, height: h), cornerRadius: w / 2),
                             with: .color(eyeColor))
                var brow = Path()
                brow.move(to: CGPoint(x: x + r * 0.13 * s, y: eyeY - r * 0.27))
                brow.addLine(to: CGPoint(x: x - r * 0.1 * s, y: eyeY - r * 0.17))
                context.stroke(brow, with: .color(eyeColor), style: line)
            }
        case .rain:
            // Cosy: eyes half closed.
            let w = r * 0.16
            let h = r * 0.1
            for side in [-1.0, 1.0] {
                let x = center.x + eyeGap * CGFloat(side)
                let rect = CGRect(x: x - w / 2, y: eyeY, width: w, height: h)
                context.fill(Path(roundedRect: rect, cornerRadius: h / 2), with: .color(eyeColor))
                var lid = Path()
                lid.move(to: CGPoint(x: x - w * 0.7, y: eyeY))
                lid.addLine(to: CGPoint(x: x + w * 0.7, y: eyeY))
                context.stroke(lid, with: .color(eyeColor), style: line)
            }
        case .snow:
            // Chilly: normal eyes, rosy cheeks.
            let w = r * 0.13
            let h = r * 0.2
            for side in [-1.0, 1.0] {
                let s = CGFloat(side)
                let x = center.x + eyeGap * s
                context.fill(Path(roundedRect: CGRect(x: x - w / 2, y: eyeY - h / 2, width: w, height: h), cornerRadius: w / 2),
                             with: .color(eyeColor))
                let cheekR = r * 0.09
                let cheek = CGRect(x: x + r * 0.1 * s - cheekR, y: eyeY + r * 0.16, width: cheekR * 2, height: cheekR * 1.2)
                context.fill(Path(ellipseIn: cheek), with: .color(Color(hue: 0.97, saturation: 0.55, brightness: 1, opacity: 0.6)))
            }
        case .sun:
            // Too cool: sunglasses.
            let w = r * 0.3
            let h = r * 0.2
            for side in [-1.0, 1.0] {
                let x = center.x + eyeGap * CGFloat(side)
                let lens = CGRect(x: x - w / 2, y: eyeY - h / 2, width: w, height: h)
                context.fill(Path(roundedRect: lens, cornerRadius: h * 0.45), with: .color(Color.black.opacity(0.88)))
                var glint = Path()
                glint.move(to: CGPoint(x: lens.minX + w * 0.2, y: lens.minY + h * 0.3))
                glint.addLine(to: CGPoint(x: lens.minX + w * 0.4, y: lens.minY + h * 0.3))
                context.stroke(glint, with: .color(.white.opacity(0.7)), style: StrokeStyle(lineWidth: max(1, r * 0.025), lineCap: .round))
            }
            var bridge = Path()
            bridge.move(to: CGPoint(x: center.x - eyeGap + w / 2, y: eyeY - h * 0.15))
            bridge.addLine(to: CGPoint(x: center.x + eyeGap - w / 2, y: eyeY - h * 0.15))
            context.stroke(bridge, with: .color(Color.black.opacity(0.88)), style: StrokeStyle(lineWidth: max(1.2, r * 0.04)))
        case .hearts:
            // Smitten: heart eyes that beat.
            let beat: CGFloat = 1 + 0.15 * CGFloat(max(0, sin(time * 6)))
            for side in [-1.0, 1.0] {
                let x = center.x + eyeGap * CGFloat(side)
                let heart = Text("\u{2665}")
                    .font(.system(size: r * 0.34 * beat, weight: .bold))
                    .foregroundColor(Color(hue: 0.97, saturation: 0.8, brightness: 0.95))
                context.draw(heart, at: CGPoint(x: x, y: eyeY))
            }
        case .stars:
            // Starry-eyed: twinkling star eyes.
            for side in [-1.0, 1.0] {
                let x = center.x + eyeGap * CGFloat(side)
                let twinkle: CGFloat = 0.85 + 0.25 * CGFloat(sin(time * 4 + side))
                let star = Text("\u{2726}")
                    .font(.system(size: r * 0.32 * twinkle, weight: .bold))
                    .foregroundColor(Color(hue: 0.14, saturation: 0.35, brightness: 1))
                context.draw(star, at: CGPoint(x: x, y: eyeY))
            }
        }
    }
}
