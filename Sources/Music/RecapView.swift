import SwiftUI

/// "Vela Recap": a story-style look back at the selected period, in Vela's look
/// (black, a living visualizer behind everything, red-to-purple accents, big rounded numbers).
struct RecapView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var player: PlayerController
    @Environment(\.dismiss) private var dismiss

    let range: StatsRange
    let previousRange: StatsRange?
    let period: StatsPeriod
    let source: StatsSource

    @State private var page = 0
    @State private var progress: Double = 0
    @State private var paused = false
    /// The summary card as an image, made once for Share.
    @State private var shareImage: Image?

    private static let pageSeconds: Double = 6

    enum Page: Hashable {
        case intro, time, topSong, topSongs, topArtist, habits, discoveries, finale
    }

    var body: some View {
        let report = StatsReport(events: history.events, library: library, range: range, period: period, source: source)
        let previous = previousRange.map {
            StatsReport(events: history.events, library: library, range: $0, period: period, source: source)
        }
        let pages = Self.pages(for: report)
        let current = pages[min(page, pages.count - 1)]

        ZStack {
            Color.black.ignoresSafeArea()
            RecapBackdrop(seed: seed(for: current, report: report), style: page % 2 == 0 ? .sphere : .ring)
                .ignoresSafeArea()
                .opacity(0.55)
            LinearGradient(colors: [.black.opacity(0.65), .clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            // Tap the left third to go back, anywhere else to go on.
            HStack(spacing: 0) {
                Color.clear.contentShape(Rectangle())
                    .frame(maxWidth: .infinity)
                    .onTapGesture { go(-1, count: pages.count) }
                Color.clear.contentShape(Rectangle())
                    .frame(maxWidth: .infinity)
                    .onTapGesture { go(1, count: pages.count) }
                Color.clear.contentShape(Rectangle())
                    .frame(maxWidth: .infinity)
                    .onTapGesture { go(1, count: pages.count) }
            }
            .padding(.top, 80)

            // Slides with buttons take touches; the rest let taps through to the tap areas.
            content(current, report: report, previous: previous)
                .id(page)
                .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.94)), removal: .opacity))
                .padding(.horizontal, 28)
                .allowsHitTesting(current == .topSong || current == .finale)

            VStack {
                topBar(count: pages.count)
                Spacer()
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .task {
            // Story clock: each slide runs for a few seconds, then moves on (stops on the last one).
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !paused, !(page >= pages.count - 1 && progress >= 1) else { continue }
                progress += 0.05 / Self.pageSeconds
                if progress >= 1 {
                    if page < pages.count - 1 {
                        withAnimation(.easeInOut(duration: 0.35)) { page += 1 }
                        progress = 0
                    } else {
                        progress = 1
                    }
                }
            }
        }
    }

    // MARK: Navigation

    private func go(_ step: Int, count: Int) {
        let target = page + step
        guard target >= 0 else { progress = 0; return }
        guard target < count else { progress = 1; return }
        withAnimation(.easeInOut(duration: 0.3)) { page = target }
        progress = 0
    }

    private func topBar(count: Int) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 4) {
                ForEach(0..<count, id: \.self) { i in
                    GeometryReader { geo in
                        Capsule().fill(Color.white.opacity(0.25))
                            .overlay(alignment: .leading) {
                                Capsule().fill(Color.white)
                                    .frame(width: geo.size.width * (i < page ? 1 : i == page ? progress : 0))
                            }
                    }
                    .frame(height: 3)
                }
            }
            HStack {
                Text("VELA RECAP")
                    .font(.caption.weight(.heavy))
                    .tracking(2)
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()
                Button { paused.toggle() } label: {
                    Image(systemName: paused ? "play.fill" : "pause.fill")
                        .frame(width: 36, height: 36)
                }
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .frame(width: 36, height: 36)
                }
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    // MARK: Slides

    static func pages(for report: StatsReport) -> [Page] {
        var pages: [Page] = [.intro, .time]
        if !report.topSongs.isEmpty { pages.append(.topSong) }
        if report.topSongs.count > 1 { pages.append(.topSongs) }
        if !report.topArtists.isEmpty { pages.append(.topArtist) }
        pages.append(.habits)
        pages.append(.discoveries)
        pages.append(.finale)
        return pages
    }

    private func seed(for page: Page, report: StatsReport) -> UInt64 {
        switch page {
        case .topSong, .topSongs: return report.topSongs.first.map { ArtSeed.of($0.id) } ?? 7
        case .topArtist: return report.topArtists.first.map { ArtSeed.of($0.id) } ?? 3
        case .intro: return ArtSeed.of(range.label)
        case .time: return 11
        case .habits: return 5
        case .discoveries: return 2
        case .finale: return 1
        }
    }

    @ViewBuilder
    private func content(_ page: Page, report: StatsReport, previous: StatsReport?) -> some View {
        switch page {
        case .intro:
            VStack(spacing: 18) {
                Caption("Your")
                BigTitle(range.label)
                Text("in music")
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                if source != .all {
                    Text(source.rawValue).font(.subheadline).foregroundStyle(.white.opacity(0.6))
                }
                Text("Tap to begin")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.top, 30)
            }

        case .time:
            VStack(spacing: 16) {
                Caption("You listened for")
                BigNumber(StatsFormat.duration(report.seconds))
                Text("\(report.plays) plays \u{00B7} \(report.songCount) songs \u{00B7} \(report.artistCount) artists")
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.85))
                if let previous, previous.seconds > 0 {
                    let change = (report.seconds - previous.seconds) / previous.seconds
                    Label("\(Int((abs(change) * 100).rounded()))% \(change >= 0 ? "more" : "less") than the period before",
                          systemImage: change >= 0 ? "arrow.up.right" : "arrow.down.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(change >= 0 ? Color.green : Color.orange)
                        .padding(.top, 6)
                }
            }

        case .topSong:
            if let top = report.topSongs.first {
                VStack(spacing: 18) {
                    Caption("Your #1 song")
                    RecapOrb(seed: ArtSeed.of(top.id))
                        .frame(width: 210, height: 210)
                    Text(top.title)
                        .font(.system(size: 34, weight: .heavy, design: .rounded))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .minimumScaleFactor(0.6)
                    Text(top.subtitle)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                    Text("\(top.plays) plays \u{00B7} \(StatsFormat.duration(top.seconds))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.6))
                    if let track = top.track {
                        Button {
                            player.play([track])
                        } label: {
                            Label("Play it", systemImage: "play.fill")
                                .font(.headline)
                                .padding(.horizontal, 22)
                                .padding(.vertical, 11)
                                .background(.white.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 6)
                    }
                }
            }

        case .topSongs:
            VStack(alignment: .leading, spacing: 18) {
                Caption("Your top songs")
                ForEach(Array(report.topSongs.prefix(5).enumerated()), id: \.element.id) { index, song in
                    RankRow(rank: index + 1, title: song.title, detail: "\(song.subtitle) \u{00B7} \(song.plays) plays")
                        .opacity(progress > Double(index) * 0.12 ? 1 : 0)
                        .offset(y: progress > Double(index) * 0.12 ? 0 : 16)
                        .animation(.spring(response: 0.5, dampingFraction: 0.8), value: progress > Double(index) * 0.12)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        case .topArtist:
            if let artist = report.topArtists.first {
                VStack(spacing: 16) {
                    Caption("Your top artist")
                    BigTitle(artist.title)
                    Text("\(artist.plays) plays \u{00B7} \(artist.subtitle) \u{00B7} \(StatsFormat.duration(artist.seconds))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.7))
                    if report.topArtists.count > 1 {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(report.topArtists.dropFirst().prefix(4).enumerated()), id: \.element.id) { index, other in
                                RankRow(rank: index + 2, title: other.title, detail: "\(other.plays) plays")
                            }
                        }
                        .padding(.top, 18)
                    }
                }
            }

        case .habits:
            let peak = report.hours.max(by: { $0.minutes < $1.minutes })
            let bigDay = report.weekdays.max(by: { $0.minutes < $1.minutes })
            VStack(spacing: 16) {
                Caption("You're")
                BigTitle(persona(hour: peak?.id ?? 20))
                if let peak, peak.minutes > 0 {
                    Text("Most of your listening happens around \(peak.label)")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                }
                if period != .day, let bigDay, bigDay.minutes > 0 {
                    Text("\(bigDay.label) is your biggest day of the week")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65))
                }
            }

        case .discoveries:
            let streak = StatsReport.streaks(StatsReport.filter(history.events, library: library, source: source))
            VStack(spacing: 16) {
                Caption("New to you")
                BigNumber("\(report.newSongs.count)")
                Text(report.newSongs.count == 1 ? "song discovered" : "songs discovered")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                ForEach(report.newSongs.prefix(3)) { song in
                    Text("\(song.title) \u{2014} \(song.subtitle)")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                }
                Label("Longest listening streak: \(streak.longest) day\(streak.longest == 1 ? "" : "s")", systemImage: "flame.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.watchAccent)
                    .padding(.top, 14)
            }

        case .finale:
            let card = RecapCard(
                periodLabel: range.label,
                listening: StatsFormat.duration(report.seconds),
                plays: report.plays,
                songs: report.songCount,
                artists: report.artistCount,
                topSong: report.topSongs.first.map { "\($0.title) \u{2014} \($0.subtitle)" },
                topArtist: report.topArtists.first?.title,
                persona: persona(hour: report.hours.max(by: { $0.minutes < $1.minutes })?.id ?? 20),
                seed: report.topSongs.first.map { ArtSeed.of($0.id) } ?? 1
            )
            VStack(spacing: 20) {
                card
                    .task { if shareImage == nil { shareImage = renderedImage(card) } }
                if let image = shareImage {
                    ShareLink(item: image, preview: SharePreview("My Vela Recap", image: image)) {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .font(.headline)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 12)
                            .background(
                                LinearGradient(colors: [.watchAccent, .listenAccent], startPoint: .leading, endPoint: .trailing),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
                Button("Done") { dismiss() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
    }

    private func persona(hour: Int) -> String {
        switch hour {
        case 5..<11: return "an Early Riser"
        case 11..<17: return "a Daytime Listener"
        case 17..<22: return "an Evening Listener"
        default: return "a Night Owl"
        }
    }

    @MainActor
    private func renderedImage(_ card: RecapCard) -> Image? {
        let renderer = ImageRenderer(content: card.frame(width: 340).padding(20).background(Color.black))
        renderer.scale = 3
        return renderer.uiImage.map { Image(uiImage: $0) }
    }
}

// MARK: - Pieces

private struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.footnote.weight(.heavy))
            .tracking(2.5)
            .foregroundStyle(.white.opacity(0.7))
    }
}

private struct BigTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 48, weight: .black, design: .rounded))
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .minimumScaleFactor(0.5)
            .foregroundStyle(
                LinearGradient(colors: [.white, Color.listenAccent], startPoint: .top, endPoint: .bottom)
            )
    }
}

private struct BigNumber: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 76, weight: .black, design: .rounded).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(
                LinearGradient(colors: [Color.watchAccent, Color.listenAccent], startPoint: .leading, endPoint: .trailing)
            )
    }
}

private struct RankRow: View {
    let rank: Int
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 16) {
            Text("\(rank)")
                .font(.system(size: 34, weight: .black, design: .rounded))
                .foregroundStyle(
                    LinearGradient(colors: [Color.watchAccent, Color.listenAccent], startPoint: .top, endPoint: .bottom)
                )
                .frame(width: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
            }
        }
    }
}

/// A slowly moving visualizer that fills the screen behind the slides (not tied to audio).
private struct RecapBackdrop: View {
    let seed: UInt64
    let style: VisualizerStyle

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let levels = RecapBackdrop.levels(time: t, count: 48)
                VisualizerRenderer.draw(context, size: size, levels: levels, time: t * 0.6,
                                        style: style, palette: VisualizerPalette(seed: seed), detailed: true)
            }
        }
    }

    /// A gentle, music-like pulse.
    static func levels(time t: Double, count: Int) -> [Float] {
        (0..<count).map { i in
            let x = Double(i) / Double(count)
            let pulse = 0.55 + 0.45 * sin(t * 2.1 + x * 9)
            let shape = exp(-x * 1.8) * 0.7 + 0.2
            return Float(max(0.08, min(1, shape * pulse + 0.12 * sin(t * 3.3 + Double(i)))))
        }
    }
}

/// The song's own visualizer, alive, for the #1 song slide.
private struct RecapOrb: View {
    let seed: UInt64

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                VisualizerRenderer.draw(context, size: size, levels: RecapBackdrop.levels(time: t * 1.3, count: 48),
                                        time: t * 0.8, style: .sphere, palette: VisualizerPalette(seed: seed), detailed: true)
            }
        }
        .background(Color.black.opacity(0.3), in: Circle())
    }
}

/// The shareable summary (also rendered to an image for Share).
struct RecapCard: View {
    let periodLabel: String
    let listening: String
    let plays: Int
    let songs: Int
    let artists: Int
    let topSong: String?
    let topArtist: String?
    let persona: String
    let seed: UInt64

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                GeneratedArt(seed: seed, style: .sphere, detailed: false)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 0) {
                    Text("VELA RECAP")
                        .font(.caption.weight(.heavy))
                        .tracking(2)
                        .foregroundStyle(.white.opacity(0.7))
                    Text(periodLabel)
                        .font(.title3.weight(.black))
                        .foregroundStyle(.white)
                }
            }
            Text(listening)
                .font(.system(size: 44, weight: .black, design: .rounded))
                .foregroundStyle(
                    LinearGradient(colors: [Color.watchAccent, Color.listenAccent], startPoint: .leading, endPoint: .trailing)
                )
            HStack(spacing: 0) {
                cardStat("\(plays)", "plays")
                cardStat("\(songs)", "songs")
                cardStat("\(artists)", "artists")
            }
            if let topSong {
                cardLine("Top song", topSong)
            }
            if let topArtist {
                cardLine("Top artist", topArtist)
            }
            cardLine("Listening style", persona.prefix(1).uppercased() + persona.dropFirst())
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.07), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(
                    LinearGradient(colors: [Color.watchAccent, Color.listenAccent], startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 1.5
                )
        )
    }

    private func cardStat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.title3.weight(.bold).monospacedDigit()).foregroundStyle(.white)
            Text(label).font(.caption).foregroundStyle(.white.opacity(0.6))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func cardLine(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label.uppercased())
                .font(.caption2.weight(.heavy))
                .tracking(1.5)
                .foregroundStyle(.white.opacity(0.55))
            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
        }
    }
}
