import SwiftUI

// Listen › Browse › Sky: the library as a night sky.
// Each song is a star (bigger and brighter the more it has been played), coloured like its visualizer.
// Songs often played back to back are joined by lines into named constellations.
// Drag to drift, pinch to zoom, tap a star to see it and play it.

// MARK: - The map

struct SkyStar {
    let id: UUID
    var x: Double
    var y: Double
    let plays: Int
    let radius: Double
    let hue: Double
    let twinkle: Double
}

struct SkyLink {
    let a: Int
    let b: Int
    let count: Int
}

struct SkyConstellation: Identifiable {
    let id: Int
    let name: String
    let members: [Int]
    let x: Double
    let y: Double
}

/// A small seeded random number source, so the sky is laid out the same way every time.
struct SkyRandom {
    private var state: UInt64

    init(_ seed: UInt64) { state = seed ^ 0x5DEECE66D }

    mutating func next() -> Double {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z = z ^ (z >> 31)
        return Double(z >> 11) / Double(UInt64(1) << 53)
    }
}

struct SkyMap {
    var stars: [SkyStar] = []
    var links: [SkyLink] = []
    var neighbours: [[Int]] = []
    var groups: [SkyConstellation] = []
    /// Star index → constellation id.
    var groupOf: [Int: Int] = [:]
    var index: [UUID: Int] = [:]
    var size: Double = 1000

    static let names = ["Ursa", "Lyra", "Draco", "Corvus", "Cygnus", "Lupus", "Vulpecula", "Lacerta",
                        "Pavo", "Delphinus", "Musca", "Columba", "Felis", "Lepus", "Noctua", "Piscis"]

    /// Works out the whole sky. Pure, so it can run off the main thread.
    static func build(tracks: [Track], events: [PlayEvent]) -> SkyMap {
        var map = SkyMap()
        guard !tracks.isEmpty else { return map }

        var plays: [UUID: Int] = [:]
        for event in events where event.countsAsPlay { plays[event.trackID, default: 0] += 1 }
        let mostPlays = Double(max(1, plays.values.max() ?? 1))
        let size = max(900, Double(tracks.count).squareRoot() * 110)
        map.size = size

        // Each artist gets a patch of sky; their songs are scattered around it.
        let byArtist = Dictionary(grouping: tracks.indices) { tracks[$0].artist.lowercased() }
        let margin = size * 0.08
        for (artist, members) in byArtist {
            var place = SkyRandom(ArtSeed.of(artist))
            let cx = margin + place.next() * (size - 2 * margin)
            let cy = margin + place.next() * (size - 2 * margin)
            let spread = 50 + Double(members.count).squareRoot() * 28
            for i in members {
                let track = tracks[i]
                var own = SkyRandom(ArtSeed.of(track.id))
                let angle = own.next() * 2 * .pi
                let distance = spread * own.next().squareRoot()
                let count = plays[track.id] ?? 0
                let radius = count == 0 ? 1.4 : 2.2 + 5.5 * (Double(count) / mostPlays).squareRoot()
                var hue = VisualizerPalette(seed: ArtSeed.of(track.id)).hue + (own.next() - 0.5) * 0.08
                hue -= floor(hue)
                map.index[track.id] = map.stars.count
                map.stars.append(SkyStar(id: track.id, x: cx + cos(angle) * distance, y: cy + sin(angle) * distance,
                                         plays: count, radius: radius, hue: hue, twinkle: own.next()))
            }
        }

        // Songs played one after the other (within 15 minutes).
        var pairs: [UInt64: Int] = [:]
        let ordered = events.sorted { $0.start < $1.start }
        if ordered.count > 1 {
            for n in 1..<ordered.count {
                let first = ordered[n - 1]
                let second = ordered[n]
                guard let a = map.index[first.trackID], let b = map.index[second.trackID], a != b else { continue }
                let gap = second.start.timeIntervalSince(first.start) - first.seconds
                guard gap < 900 else { continue }
                let low = UInt64(min(a, b))
                let high = UInt64(max(a, b))
                pairs[(low << 32) | high, default: 0] += 1
            }
        }
        let repeated = pairs.filter { $0.value >= 2 }
        let chosen = repeated.count >= 8 ? repeated : pairs
        let strongest = chosen.sorted { $0.value > $1.value }.prefix(500)
        map.links = strongest.map { SkyLink(a: Int($0.key >> 32), b: Int($0.key & 0xFFFF_FFFF), count: $0.value) }

        // Gently pull linked songs towards each other so constellations hold together.
        for _ in 0..<90 {
            for link in map.links {
                let dx = map.stars[link.b].x - map.stars[link.a].x
                let dy = map.stars[link.b].y - map.stars[link.a].y
                let distance = max(0.001, (dx * dx + dy * dy).squareRoot())
                var move = 0.0
                if distance > 70 {
                    move = (distance - 70) / distance * 0.05 * min(1, 0.4 + 0.2 * Double(link.count))
                } else if distance < 22 {
                    move = (distance - 22) / distance * 0.1
                }
                map.stars[link.a].x += dx * move
                map.stars[link.a].y += dy * move
                map.stars[link.b].x -= dx * move
                map.stars[link.b].y -= dy * move
            }
        }

        // Constellations: groups of three or more linked songs.
        map.neighbours = Array(repeating: [], count: map.stars.count)
        for link in map.links {
            map.neighbours[link.a].append(link.b)
            map.neighbours[link.b].append(link.a)
        }
        var seen = Set<Int>()
        for start in map.stars.indices where !map.neighbours[start].isEmpty && !seen.contains(start) {
            var members: [Int] = []
            var queue = [start]
            seen.insert(start)
            while let next = queue.popLast() {
                members.append(next)
                for other in map.neighbours[next] where !seen.contains(other) {
                    seen.insert(other)
                    queue.append(other)
                }
            }
            guard members.count >= 3 else { continue }
            let id = map.groups.count
            for member in members { map.groupOf[member] = id }
            let cx = members.map { map.stars[$0].x }.reduce(0, +) / Double(members.count)
            let cy = members.map { map.stars[$0].y }.reduce(0, +) / Double(members.count)
            let name = constellationName(members: members, map: map, tracks: tracks)
            map.groups.append(SkyConstellation(id: id, name: name, members: members, x: cx, y: cy))
        }
        return map
    }

    /// For example "Ursa Gym Major" (most common tag) or "Lyra Radiohead" (most played artist).
    private static func constellationName(members: [Int], map: SkyMap, tracks: [Track]) -> String {
        let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var tagCounts: [String: Int] = [:]
        var artistPlays: [String: Int] = [:]
        for member in members {
            let star = map.stars[member]
            guard let track = byID[star.id] else { continue }
            for tag in track.tagList { tagCounts[tag, default: 0] += 1 }
            artistPlays[track.artist, default: 0] += star.plays + 1
        }
        let smallest = members.map { ArtSeed.of(map.stars[$0].id) }.min() ?? 0
        let first = names[Int(smallest % UInt64(names.count))]
        var subject = artistPlays.max { $0.value < $1.value }?.key ?? "Nova"
        if let tag = tagCounts.max(by: { $0.value < $1.value }), tag.value * 3 >= members.count {
            subject = tag.key.capitalized
        }
        if members.count >= 8 { return "\(first) \(subject) Major" }
        if members.count <= 4 { return "\(first) \(subject) Minor" }
        return "\(first) \(subject)"
    }

    /// The constellation's songs, starting from one star and spreading out along the lines.
    func path(from start: Int) -> [Int] {
        var order: [Int] = []
        var seen: Set<Int> = [start]
        var queue = [start]
        while !queue.isEmpty {
            let next = queue.removeFirst()
            order.append(next)
            for other in neighbours[next] where !seen.contains(other) {
                seen.insert(other)
                queue.append(other)
            }
        }
        return order
    }
}

// MARK: - Camera

private struct SkyCamera {
    var x: Double
    var y: Double
    var scale: Double

    func screen(_ sx: Double, _ sy: Double, in size: CGSize) -> CGPoint {
        CGPoint(x: (sx - x) * scale + size.width / 2, y: (sy - y) * scale + size.height / 2)
    }

    func sky(_ point: CGPoint, in size: CGSize) -> (Double, Double) {
        ((point.x - size.width / 2) / scale + x, (point.y - size.height / 2) / scale + y)
    }
}

/// A smooth glide from one view of the sky to another.
private struct SkyFlight {
    let from: SkyCamera
    let started: Date
    static let length = 0.9
}

// MARK: - Drawing

private struct SkyPainter {
    let map: SkyMap
    let camera: SkyCamera
    let time: Double
    let selected: Int?
    let playing: Int?
    let accent: Color
    let dust: [SIMD3<Double>]

    func paint(_ context: inout GraphicsContext, size: CGSize) {
        paintDust(&context, size: size)
        paintLinks(&context, size: size)
        paintStars(&context, size: size)
        paintLabels(&context, size: size)
        paintShootingStar(&context, size: size)
    }

    private func visible(_ point: CGPoint, size: CGSize, margin: CGFloat = 40) -> Bool {
        point.x > -margin && point.y > -margin && point.x < size.width + margin && point.y < size.height + margin
    }

    /// Faint far-away stars that drift slower than the songs (a little depth).
    private func paintDust(_ context: inout GraphicsContext, size: CGSize) {
        var path = Path()
        let shiftX = camera.x * camera.scale * 0.12
        let shiftY = camera.y * camera.scale * 0.12
        for speck in dust {
            var x = speck.x * Double(size.width) - shiftX
            var y = speck.y * Double(size.height) - shiftY
            x -= floor(x / Double(size.width)) * Double(size.width)
            y -= floor(y / Double(size.height)) * Double(size.height)
            let r = 0.4 + speck.z * 0.7
            path.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }
        context.fill(path, with: .color(.white.opacity(0.22)))
    }

    private var highlightGroup: Int? {
        if let selected, let group = map.groupOf[selected] { return group }
        if let playing, let group = map.groupOf[playing] { return group }
        return nil
    }

    private func paintLinks(_ context: inout GraphicsContext, size: CGSize) {
        var faint = Path()
        var bright = Path()
        let group = highlightGroup
        for link in map.links {
            let a = map.stars[link.a]
            let b = map.stars[link.b]
            let pa = camera.screen(a.x, a.y, in: size)
            let pb = camera.screen(b.x, b.y, in: size)
            guard visible(pa, size: size, margin: 400) || visible(pb, size: size, margin: 400) else { continue }
            if let group, map.groupOf[link.a] == group {
                bright.move(to: pa)
                bright.addLine(to: pb)
            } else {
                faint.move(to: pa)
                faint.addLine(to: pb)
            }
        }
        context.stroke(faint, with: .color(.white.opacity(0.16)), lineWidth: 0.8)
        context.stroke(bright, with: .color(accent.opacity(0.7)), lineWidth: 1.4)
    }

    private func paintStars(_ context: inout GraphicsContext, size: CGSize) {
        let grow = min(1.8, max(0.6, camera.scale))
        for (i, star) in map.stars.enumerated() {
            let p = camera.screen(star.x, star.y, in: size)
            guard visible(p, size: size) else { continue }
            let shimmer = 0.72 + 0.28 * sin(time * (1.1 + star.twinkle * 1.6) + star.twinkle * 9)
            let r = max(0.9, star.radius * grow)
            if star.plays > 0 {
                let glow = r * 3.2
                context.fill(Path(ellipseIn: CGRect(x: p.x - glow, y: p.y - glow, width: glow * 2, height: glow * 2)),
                             with: .color(Color(hue: star.hue, saturation: 0.7, brightness: 1).opacity(0.16 * shimmer)))
            }
            let core = Color(hue: star.hue, saturation: star.plays > 0 ? 0.35 : 0.15, brightness: 1)
            context.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                         with: .color(core.opacity(shimmer * (star.plays > 0 ? 1 : 0.45))))

            if i == playing {
                let ring = r * 2.4 + 3 + 3 * sin(time * 3)
                context.stroke(Path(ellipseIn: CGRect(x: p.x - ring, y: p.y - ring, width: ring * 2, height: ring * 2)),
                               with: .color(accent), lineWidth: 1.6)
            }
            if i == selected {
                let ring = r * 2 + 7
                context.stroke(Path(ellipseIn: CGRect(x: p.x - ring, y: p.y - ring, width: ring * 2, height: ring * 2)),
                               with: .color(.white.opacity(0.9)), lineWidth: 1.2)
            }
        }
    }

    private func paintLabels(_ context: inout GraphicsContext, size: CGSize) {
        guard camera.scale >= 0.55 else { return }
        for group in map.groups {
            let p = camera.screen(group.x, group.y, in: size)
            guard visible(p, size: size, margin: 0) else { continue }
            let label = Text(group.name.uppercased())
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .kerning(1.5)
                .foregroundColor(.white.opacity(0.4))
            context.draw(label, at: CGPoint(x: p.x, y: p.y - 28))
        }
    }

    /// Now and then a shooting star crosses the sky.
    private func paintShootingStar(_ context: inout GraphicsContext, size: CGSize) {
        let period = 11.0
        let phase = time.truncatingRemainder(dividingBy: period)
        guard phase < 0.9 else { return }
        var random = SkyRandom(UInt64(max(0, time / period)))
        let startX = random.next() * Double(size.width)
        let startY = random.next() * Double(size.height) * 0.45
        let length = 140.0
        let t = phase / 0.9
        let head = CGPoint(x: startX + 220 * t, y: startY + 120 * t)
        let tail = CGPoint(x: head.x - length * 0.88 * min(1, t * 3), y: head.y - length * 0.48 * min(1, t * 3))
        var path = Path()
        path.move(to: tail)
        path.addLine(to: head)
        let fade = sin(t * .pi)
        context.stroke(path, with: .linearGradient(Gradient(colors: [.clear, .white.opacity(0.8 * fade)]),
                                                   startPoint: tail, endPoint: head), lineWidth: 1.5)
    }
}

// MARK: - The view

struct SongSkyView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var ui: MusicUIState
    @AppStorage("skyHintSeen") private var hintSeen = false

    @State private var map = SkyMap()
    @State private var ready = false
    @State private var camX = 500.0
    @State private var camY = 500.0
    @State private var scale = 0.6
    @State private var flight: SkyFlight?
    @State private var viewSize = CGSize(width: 390, height: 600)
    @State private var selected: Int?
    @GestureState private var drag = CGSize.zero
    @GestureState private var pinch: CGFloat = 1

    private static let dust: [SIMD3<Double>] = {
        var random = SkyRandom(42)
        return (0..<170).map { _ in SIMD3(random.next(), random.next(), random.next()) }
    }()

    private var buildKey: String { "\(library.tracks.count)-\(history.events.count)" }

    private var playingIndex: Int? {
        guard let id = player.current?.id else { return nil }
        return map.index[id]
    }

    private func clamp(_ value: Double) -> Double { min(5, max(0.12, value)) }

    /// Where the camera is right now (including a drag or pinch in progress, or a glide).
    private func camera(at date: Date) -> SkyCamera {
        let s = clamp(scale * Double(pinch))
        var target = SkyCamera(x: camX - Double(drag.width) / s, y: camY - Double(drag.height) / s, scale: s)
        if let flight {
            let t = min(1, date.timeIntervalSince(flight.started) / SkyFlight.length)
            if t < 1 {
                let e = t * t * (3 - 2 * t)
                target.x = flight.from.x + (target.x - flight.from.x) * e
                target.y = flight.from.y + (target.y - flight.from.y) * e
                target.scale = flight.from.scale + (target.scale - flight.from.scale) * e
            }
        }
        return target
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.02, green: 0.02, blue: 0.08), Color(red: 0.06, green: 0.03, blue: 0.16)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            if library.tracks.isEmpty {
                Text("Your sky fills with stars as you add songs.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if !ready {
                ProgressView("Mapping the stars\u{2026}")
            } else {
                sky
            }
        }
        .task(id: buildKey) { await rebuild() }
    }

    private var sky: some View {
        GeometryReader { geo in
            ZStack {
                TimelineView(.animation(minimumInterval: PowerState.shared.isLow ? 1.0 / 15 : 1.0 / 30)) { timeline in
                    let cam = camera(at: timeline.date)
                    Canvas { context, size in
                        let painter = SkyPainter(map: map, camera: cam,
                                                 time: timeline.date.timeIntervalSinceReferenceDate,
                                                 selected: selected, playing: playingIndex,
                                                 accent: .listenAccent, dust: Self.dust)
                        painter.paint(&context, size: size)
                    }
                }
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { value in tap(at: value.location) })
                .simultaneousGesture(panAndZoom)
                .accessibilityElement()
                .accessibilityLabel("Song sky with \(map.stars.count) stars and \(map.groups.count) constellations")

                VStack {
                    HStack(alignment: .top) {
                        if !hintSeen {
                            Text("Bright stars are your most played. Lines join songs you often play back to back. Tap a star.")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.75))
                                .padding(10)
                                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .frame(maxWidth: 240, alignment: .leading)
                        }
                        Spacer()
                        controls
                    }
                    Spacer()
                    if let selected, map.stars.indices.contains(selected) {
                        starCard(selected)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(12)
                .padding(.bottom, bottomClearance(geo))
            }
            .onAppear { viewSize = geo.size }
            .onChange(of: geo.size) { viewSize = $0 }
        }
    }

    /// How far the mini player reaches up into the sky, so the card and buttons stay above it.
    private func bottomClearance(_ geo: GeometryProxy) -> CGFloat {
        guard player.current != nil, !ui.isSelecting, let top = ui.miniBarTop else { return 0 }
        return max(0, geo.frame(in: .global).maxY - top)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            if playingIndex != nil {
                skyButton("scope", label: "Find the song playing") {
                    if let playing = playingIndex { fly(toStar: playing) }
                }
            }
            skyButton("arrow.up.left.and.arrow.down.right", label: "Show the whole sky") { flyToWholeSky() }
            skyButton("shuffle", label: "Fly to a random constellation") { flyToRandomConstellation() }
        }
    }

    private func skyButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(.ultraThinMaterial, in: Circle())
        }
        .accessibilityLabel(label)
    }

    private var panAndZoom: some Gesture {
        let pan = DragGesture(minimumDistance: 6)
            .updating($drag) { value, state, _ in state = value.translation }
            .onEnded { value in
                let s = clamp(scale)
                flight = nil
                camX -= Double(value.translation.width) / s
                camY -= Double(value.translation.height) / s
            }
        let zoom = MagnificationGesture()
            .updating($pinch) { value, state, _ in state = value }
            .onEnded { value in
                flight = nil
                scale = clamp(scale * Double(value))
            }
        return pan.simultaneously(with: zoom)
    }

    // MARK: Actions

    private func rebuild() async {
        let tracks = library.tracks
        let events = history.events
        let built = await Task.detached(priority: .userInitiated) {
            SkyMap.build(tracks: tracks, events: events)
        }.value
        let selectedID = selected.flatMap { map.stars.indices.contains($0) ? map.stars[$0].id : nil }
        map = built
        selected = selectedID.flatMap { built.index[$0] }
        if !ready {
            ready = true
            if let playing = playingIndex {
                camX = built.stars[playing].x
                camY = built.stars[playing].y
                scale = 1.2
            } else {
                showWholeSky(animated: false)
            }
        }
    }

    private func tap(at point: CGPoint) {
        let cam = camera(at: Date())
        var best: Int?
        var bestDistance = 26.0
        for (i, star) in map.stars.enumerated() {
            let p = cam.screen(star.x, star.y, in: viewSize)
            let distance = hypot(Double(p.x - point.x), Double(p.y - point.y))
            if distance < bestDistance {
                bestDistance = distance
                best = i
            }
        }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { selected = best }
        if best != nil {
            Haptics.tap()
            hintSeen = true
        }
    }

    private func startFlight() {
        flight = SkyFlight(from: camera(at: Date()), started: Date())
    }

    private func fly(toStar index: Int) {
        startFlight()
        camX = map.stars[index].x
        camY = map.stars[index].y
        scale = max(scale, 1.3)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { selected = index }
    }

    private func showWholeSky(animated: Bool) {
        if animated { startFlight() }
        camX = map.size / 2
        camY = map.size / 2
        scale = clamp(min(Double(viewSize.width), Double(viewSize.height)) / map.size * 1.05)
    }

    private func flyToWholeSky() {
        withAnimation { selected = nil }
        showWholeSky(animated: true)
    }

    private func flyToRandomConstellation() {
        guard let group = map.groups.randomElement() else {
            if let star = map.stars.indices.randomElement() { fly(toStar: star) }
            return
        }
        startFlight()
        camX = group.x
        camY = group.y
        scale = max(1.1, min(scale, 2))
        let brightest = group.members.max { map.stars[$0].plays < map.stars[$1].plays }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { selected = brightest }
    }

    private func play(_ indices: [Int]) {
        let tracks = indices.compactMap { library.track(map.stars[$0].id) }
        guard !tracks.isEmpty else { return }
        Haptics.tap()
        player.play(tracks, startAt: 0, shuffled: false)
    }

    // MARK: Card

    private func starCard(_ index: Int) -> some View {
        let star = map.stars[index]
        let track = library.track(star.id)
        let group = map.groupOf[index].map { map.groups[$0] }
        let color = Color(hue: star.hue, saturation: 0.6, brightness: 1)
        let playsText = star.plays == 0 ? "Never played" : "\(star.plays) play\(star.plays == 1 ? "" : "s")"
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Circle()
                    .fill(color)
                    .frame(width: 14, height: 14)
                    .shadow(color: color, radius: 6)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track?.title ?? "Unknown").font(.headline).lineLimit(1)
                    Text(track?.artist ?? "").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    Text(group.map { "\(playsText) \u{00B7} \($0.name)" } ?? playsText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Button {
                    withAnimation { selected = nil }
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                }
                .accessibilityLabel("Close")
            }
            HStack(spacing: 10) {
                Button {
                    play([index])
                } label: {
                    Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                if group != nil {
                    Button {
                        play(map.path(from: index))
                    } label: {
                        Label("Play Constellation", systemImage: "sparkles").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                if let track {
                    Button {
                        ui.songInfo = track
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Song Info")
                }
            }
            .tint(color)
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
