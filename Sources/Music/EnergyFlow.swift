import SwiftUI

/// The energy shape an Energy Flow playlist follows from start to finish.
enum EnergyShape: String, CaseIterable, Identifiable {
    case warmUpPeakCoolDown, buildUp, windDown, waves, steadyHigh, steadyCalm

    var id: String { rawValue }

    var label: String {
        switch self {
        case .warmUpPeakCoolDown: return "Warm Up → Peak → Cool Down"
        case .buildUp: return "Build Up"
        case .windDown: return "Wind Down"
        case .waves: return "Waves"
        case .steadyHigh: return "Keep It High"
        case .steadyCalm: return "Keep It Calm"
        }
    }

    var symbol: String {
        switch self {
        case .warmUpPeakCoolDown: return "chart.line.uptrend.xyaxis"
        case .buildUp: return "arrow.up.right"
        case .windDown: return "arrow.down.right"
        case .waves: return "water.waves"
        case .steadyHigh: return "bolt.fill"
        case .steadyCalm: return "leaf.fill"
        }
    }

    /// Wanted energy (0 = your calmest songs, 1 = your most intense) at `x` (0 = start, 1 = end).
    func target(_ x: Double) -> Double {
        switch self {
        case .warmUpPeakCoolDown:
            return x < 0.65 ? 0.2 + 0.75 * (x / 0.65) : 0.95 - 0.65 * ((x - 0.65) / 0.35)
        case .buildUp: return 0.15 + 0.8 * x
        case .windDown: return 0.9 - 0.8 * x
        case .waves: return 0.5 + 0.35 * sin(x * 4 * .pi - .pi / 2)
        case .steadyHigh: return 0.85
        case .steadyCalm: return 0.2
        }
    }
}

enum EnergyFlow {
    /// Picks songs whose energy follows `shape` for about `minutes`. Energy is ranked within the
    /// chosen songs, so the shape spans your own calmest to most intense music.
    static func build(from pool: [Track], shape: EnergyShape, minutes: Int, blendKeys: Bool) -> [Track] {
        let usable = pool.filter { $0.analysis != nil && $0.duration > 20 }
        guard usable.count >= 2 else { return usable }
        let sorted = usable.sorted { $0.analysis!.energy < $1.analysis!.energy }
        var rank: [UUID: Double] = [:]
        for (i, track) in sorted.enumerated() { rank[track.id] = Double(i) / Double(sorted.count - 1) }

        let total = Double(minutes) * 60
        let average = usable.reduce(0) { $0 + $1.duration } / Double(usable.count)
        var remaining = usable
        var result: [Track] = []
        var elapsed = 0.0
        while elapsed < total - average * 0.4, !remaining.isEmpty {
            let x = min(1, (elapsed + average / 2) / total)
            let want = shape.target(x)
            let previous = result.last?.analysis
            let recentArtists = result.suffix(2).map { $0.artist.lowercased() }
            var bestIndex = 0
            var bestCost = Double.infinity
            for (i, candidate) in remaining.enumerated() {
                let a = candidate.analysis!
                var cost = abs((rank[candidate.id] ?? 0.5) - want)
                cost += Double.random(in: 0...0.06)   // a little variety between builds
                if recentArtists.contains(candidate.artist.lowercased()) { cost += 0.25 }
                if let previous {
                    if blendKeys && !MusicalKey.compatible(previous.key, a.key) { cost += 0.12 }
                    if !MusicalKey.tempoCompatible(previous.bpm, a.bpm) { cost += 0.05 }
                }
                if cost < bestCost { bestCost = cost; bestIndex = i }
            }
            let pick = remaining.remove(at: bestIndex)
            result.append(pick)
            elapsed += pick.duration
        }
        return result
    }
}

/// Playlists › Energy Flow: build a playlist that rises and falls the way you want.
struct EnergyFlowView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: PlayerController
    @AppStorage("flowShape") private var shape: EnergyShape = .warmUpPeakCoolDown
    @AppStorage("flowMinutes") private var minutes = 60
    @AppStorage("flowBlendKeys") private var blendKeys = true
    @State private var source = "all"
    @State private var built: [Track] = []
    @State private var saved: String?

    private var pool: [Track] {
        switch source {
        case "all": return library.tracks
        case "liked": return library.likedTracks
        default:
            guard let id = UUID(uuidString: source), let playlist = library.playlist(id) else { return library.tracks }
            return library.tracks(in: playlist)
        }
    }

    var body: some View {
        let analysed = pool.filter { $0.analysis != nil }.count
        List {
            Section {
                Picker("From", selection: $source) {
                    Text("All Songs").tag("all")
                    Text("Liked Songs").tag("liked")
                    ForEach(library.playlists) { Text($0.name).tag($0.id.uuidString) }
                }
                Picker("Shape", selection: $shape) {
                    ForEach(EnergyShape.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
                }
                Picker("Length", selection: $minutes) {
                    ForEach([20, 30, 45, 60, 90, 120], id: \.self) { Text("\($0) minutes").tag($0) }
                }
                Toggle("Blend Keys", isOn: $blendKeys)
            } footer: {
                Text("\(analysed) of \(pool.count) songs have tempo and energy worked out"
                     + (analysed < pool.count ? " (the rest are analysed in the background)." : ".")
                     + " Blend Keys prefers songs in keys that flow into each other.")
            }

            Section {
                FlowChart(shape: shape, tracks: built, ranks: ranks)
                    .frame(height: 120)
                    .listRowBackground(Color.clear)
                Button {
                    Haptics.tap()
                    saved = nil
                    withAnimation { built = EnergyFlow.build(from: pool, shape: shape, minutes: minutes, blendKeys: blendKeys) }
                } label: {
                    Label(built.isEmpty ? "Build Playlist" : "Build Again", systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(analysed < 2)
                .listRowBackground(Color.clear)
            }

            if !built.isEmpty {
                Section {
                    HStack(spacing: 12) {
                        Button {
                            Haptics.tap()
                            player.play(built, startAt: 0, shuffled: false)
                        } label: {
                            Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        Button {
                            let name = "\(shape.label) · \(Date().formatted(date: .abbreviated, time: .omitted))"
                            library.createPlaylist(named: name, with: built.map(\.id))
                            saved = "Saved as \u{201C}\(name)\u{201D}."
                        } label: {
                            Label("Save", systemImage: "plus.square.on.square").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    .listRowBackground(Color.clear)
                } footer: {
                    Text(saved ?? "\(built.count) songs · \(TimeFormat.clock(built.reduce(0) { $0 + $1.duration }))")
                }

                Section {
                    TrackRows(tracks: built)
                }
                .environment(\.showsTempo, true)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Energy Flow")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: shape) { _ in built = [] }
        .onChange(of: source) { _ in built = [] }
    }

    private var ranks: [UUID: Double] {
        let sorted = pool.filter { $0.analysis != nil }.sorted { $0.analysis!.energy < $1.analysis!.energy }
        guard sorted.count > 1 else { return [:] }
        var result: [UUID: Double] = [:]
        for (i, t) in sorted.enumerated() { result[t.id] = Double(i) / Double(sorted.count - 1) }
        return result
    }
}

/// The wanted shape as a line, with the built playlist's songs as dots.
private struct FlowChart: View {
    let shape: EnergyShape
    let tracks: [Track]
    let ranks: [UUID: Double]

    var body: some View {
        Canvas { context, size in
            let inset: CGFloat = 8
            let w = size.width - inset * 2, h = size.height - inset * 2
            func point(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: inset + w * x, y: inset + h * (1 - y))
            }
            var line = Path()
            for step in 0...60 {
                let x = Double(step) / 60
                let p = point(x, shape.target(x))
                if step == 0 { line.move(to: p) } else { line.addLine(to: p) }
            }
            context.stroke(line, with: .color(Color.listenAccent.opacity(0.8)),
                           style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            guard !tracks.isEmpty else { return }
            let total = max(1, tracks.reduce(0) { $0 + $1.duration })
            var elapsed = 0.0
            for track in tracks {
                let x = (elapsed + track.duration / 2) / total
                elapsed += track.duration
                let p = point(x, ranks[track.id] ?? 0.5)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(.white.opacity(0.9)))
            }
        }
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityLabel("Energy shape: \(shape.label)")
    }
}
