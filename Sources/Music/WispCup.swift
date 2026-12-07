import SwiftUI
import UserNotifications

// Wisp Cup: a weekly knockout tournament of 16 songs (8 for small libraries).
// Play it match by match; the winner is crowned champion and its cover wears a crown for a week.
// Every match also counts as a Song Duel, so the cup feeds your Best Of list.

struct CupState: Codable {
    var weekStart: Date
    /// In bracket order: match m of the first round is entrants[2m] against entrants[2m + 1].
    var entrants: [UUID]
    /// results[round][match] = the winner (nil until played).
    var results: [[UUID?]]
    var finishedAt: Date?

    var roundCount: Int { results.count }
    var champion: UUID? { results.last?.first ?? nil }
}

struct CupChampion: Codable, Identifiable {
    var id: Date { date }
    let trackID: UUID
    let title: String
    let artist: String
    let date: Date
}

final class CupStore: ObservableObject {
    static let shared = CupStore()
    @Published private(set) var cup: CupState?
    @Published private(set) var champions: [CupChampion] = []
    private let file: URL

    private struct Saved: Codable {
        var cup: CupState?
        var champions: [CupChampion]
    }

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vela", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        file = support.appendingPathComponent("wispcup.json")
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            cup = saved.cup
            champions = saved.champions
        }
    }

    /// The song wearing the crown: the latest champion, for seven days after its win.
    var crownedID: UUID? {
        guard let latest = champions.last, Date().timeIntervalSince(latest.date) < 7 * 86400 else { return nil }
        return latest.trackID
    }

    static func weekStart(_ date: Date = Date()) -> Date {
        Calendar.current.dateInterval(of: .weekOfYear, for: date)?.start ?? Calendar.current.startOfDay(for: date)
    }

    /// Starts this week's cup if there isn't one yet. Unfinished cups from earlier weeks are dropped.
    func prepare(library: MusicLibrary, history: ListeningHistory) {
        let week = Self.weekStart()
        if let cup, cup.weekStart == week { return }
        cup = Self.makeCup(week: week, library: library, history: history)
        save()
    }

    private static func makeCup(week: Date, library: MusicLibrary, history: ListeningHistory) -> CupState? {
        let recentCut = Date().addingTimeInterval(-60 * 86400)
        var allPlays: [UUID: Int] = [:]
        var recentPlays: [UUID: Int] = [:]
        for event in history.events where event.countsAsPlay {
            allPlays[event.trackID, default: 0] += 1
            if event.start >= recentCut { recentPlays[event.trackID, default: 0] += 1 }
        }
        var pool = library.tracks.filter { (allPlays[$0.id] ?? 0) > 0 || $0.isLiked }
        if pool.count < 16 { pool = library.tracks }
        let size = pool.count >= 16 ? 16 : (pool.count >= 8 ? 8 : 0)
        guard size > 0 else { return nil }

        // Mostly favourites, plus a few wildcards for surprises.
        let duels = DuelStore.shared
        func strength(_ track: Track) -> Double {
            Double(recentPlays[track.id] ?? 0) * 2 + Double(allPlays[track.id] ?? 0) * 0.5
                + (duels.record(track.id).score - 1000) / 40 + (track.isLiked ? 3 : 0)
        }
        let ranked = pool.sorted { strength($0) > strength($1) }
        let favourites = Array(ranked.prefix(size * 5 / 8))
        let wildcards = Array(ranked.dropFirst(favourites.count).shuffled().prefix(size - favourites.count))
        let seeds = (favourites + wildcards).sorted { strength($0) > strength($1) }

        // Seed 1 meets the last seed, 2 the second-to-last, and so on.
        var entrants: [UUID] = []
        for m in 0..<(size / 2) {
            entrants.append(seeds[m].id)
            entrants.append(seeds[size - 1 - m].id)
        }
        var results: [[UUID?]] = []
        var matches = size / 2
        while matches >= 1 {
            results.append(Array(repeating: nil, count: matches))
            matches /= 2
        }
        return CupState(weekStart: week, entrants: entrants, results: results, finishedAt: nil)
    }

    /// The two sides of a match (nil while an earlier match is still to be played).
    func sides(round: Int, match: Int) -> (UUID?, UUID?) {
        guard let cup else { return (nil, nil) }
        if round == 0 { return (cup.entrants[match * 2], cup.entrants[match * 2 + 1]) }
        return (cup.results[round - 1][match * 2], cup.results[round - 1][match * 2 + 1])
    }

    /// The next match to play.
    var nextMatch: (round: Int, match: Int)? {
        guard let cup else { return nil }
        for round in 0..<cup.roundCount {
            for match in cup.results[round].indices where cup.results[round][match] == nil {
                return (round, match)
            }
        }
        return nil
    }

    func matchesLeft() -> Int {
        cup?.results.reduce(0) { $0 + $1.filter { $0 == nil }.count } ?? 0
    }

    func pick(_ winner: UUID, round: Int, match: Int, loser: UUID?, library: MusicLibrary) {
        guard var state = cup else { return }
        state.results[round][match] = winner
        if let loser { DuelStore.shared.decide(winner: winner, loser: loser) }
        if round == state.roundCount - 1 {
            state.finishedAt = Date()
            if let track = library.track(winner) {
                champions.append(CupChampion(trackID: winner, title: track.title, artist: track.artist, date: Date()))
            }
        }
        cup = state
        save()
        CupReminder.refresh()
    }

    static func roundName(_ round: Int, of count: Int) -> String {
        switch count - round {
        case 1: return "Final"
        case 2: return "Semi-finals"
        case 3: return "Quarter-finals"
        default: return "Round of \(1 << (count - round))"
        }
    }

    private func save() {
        let saved = Saved(cup: cup, champions: champions)
        let file = self.file
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(saved) { try? data.write(to: file, options: .atomic) }
        }
    }
}

// MARK: - Stats card

struct CupCard: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory
    @ObservedObject private var store = CupStore.shared

    var body: some View {
        NavigationLink {
            WispCupView()
        } label: {
            StatsCard(title: "Wisp Cup", trailing: trailing) {
                HStack(spacing: 12) {
                    Text("\u{1F3C6}").font(.title2)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
            }
        }
        .buttonStyle(.plain)
        .onAppear { store.prepare(library: library, history: history) }
    }

    private var trailing: String? {
        guard let cup = store.cup else { return nil }
        if cup.finishedAt != nil { return "Done" }
        guard let next = store.nextMatch else { return nil }
        return CupStore.roundName(next.round, of: cup.roundCount)
    }

    private var subtitle: String {
        guard let cup = store.cup else { return "Add a few more songs to start this week\u{2019}s cup." }
        if let champion = cup.champion, let track = library.track(champion) {
            return "\u{1F451} \(track.title) is this week\u{2019}s champion. A new cup starts next week."
        }
        let left = store.matchesLeft()
        return "\(cup.entrants.count) songs, one crown. \(left) match\(left == 1 ? "" : "es") to go."
    }
}

// MARK: - The cup

struct WispCupView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var player: PlayerController
    @ObservedObject private var store = CupStore.shared
    @AppStorage("orbLook") private var lookRaw = OrbLook.spark.rawValue
    @AppStorage("orbName") private var orbName = "Wisp"
    @State private var stats = OrbStats()
    @State private var pokedAt = Date.distantPast
    @State private var picked: UUID?
    @State private var line = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let cup = store.cup {
                    header(cup)
                    if let champion = cup.champion {
                        championView(champion)
                    } else if let next = store.nextMatch {
                        matchView(round: next.round, match: next.match, cup: cup)
                    }
                    bracket(cup)
                    hallOfFame
                } else {
                    Text("Add at least 8 songs to start a Wisp Cup.")
                        .foregroundStyle(.secondary)
                        .padding(.top, 80)
                }
            }
            .padding(16)
            .padding(.bottom, 80)
        }
        .navigationTitle("Wisp Cup")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            store.prepare(library: library, history: history)
            stats = OrbStats.compute(history: history, library: library)
            if line.isEmpty { line = "\(orbName) is your referee. Pick the song you like more." }
        }
    }

    private func header(_ cup: CupState) -> some View {
        let week = cup.weekStart.formatted(.dateTime.month(.abbreviated).day())
        let roundText: String
        if cup.finishedAt != nil {
            roundText = "Finished"
        } else if let next = store.nextMatch {
            roundText = CupStore.roundName(next.round, of: cup.roundCount)
        } else {
            roundText = ""
        }
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Week of \(week)").font(.caption).foregroundStyle(.secondary)
                Text(roundText).font(.title2.weight(.bold))
            }
            Spacer()
            Text("\(store.matchesLeft()) left")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Match

    private func matchView(round: Int, match: Int, cup: CupState) -> some View {
        let sides = store.sides(round: round, match: match)
        let a = sides.0.flatMap { library.track($0) }
        let b = sides.1.flatMap { library.track($0) }
        return VStack(spacing: 12) {
            if let a, let b {
                entrant(a, against: b, round: round, match: match)
                HStack(spacing: 12) {
                    OrbView(stats: stats, look: OrbLook(rawValue: lookRaw) ?? .spark, playing: true, pokedAt: pokedAt)
                        .frame(width: 50, height: 50)
                    Text(line)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Let \(orbName) Decide") {
                        let coin = Bool.random()
                        line = "\(orbName) flipped a coin\u{2026}"
                        decide(coin ? a : b, over: coin ? b : a, round: round, match: match)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .disabled(picked != nil)
                }
                entrant(b, against: a, round: round, match: match)
            } else {
                // A song in this match was deleted: the other one goes through.
                Color.clear.frame(height: 1).onAppear {
                    if let survivor = (a ?? b) {
                        store.pick(survivor.id, round: round, match: match, loser: nil, library: library)
                    } else if let id = sides.0 ?? sides.1 {
                        store.pick(id, round: round, match: match, loser: nil, library: library)
                    }
                }
            }
        }
    }

    private func entrant(_ track: Track, against other: Track, round: Int, match: Int) -> some View {
        let colour = Color(hue: track.shownHue, saturation: 0.6, brightness: 1)
        let isPicked = picked == track.id
        let isLoser = picked != nil && !isPicked
        return HStack(spacing: 14) {
            ArtworkView(track: track, size: 84, corner: 12)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title).font(.headline).lineLimit(2)
                Text(track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                Haptics.tap()
                if player.current?.id == track.id {
                    player.togglePlayPause()
                } else {
                    player.play([track], startAt: 0, shuffled: false)
                }
            } label: {
                Image(systemName: player.current?.id == track.id && player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(colour)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Listen to \(track.title)")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(colour.opacity(isPicked ? 0.32 : 0.12)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(isPicked ? colour : .clear, lineWidth: 2))
        .scaleEffect(isPicked ? 1.03 : (isLoser ? 0.95 : 1))
        .opacity(isLoser ? 0.45 : 1)
        .contentShape(Rectangle())
        .onTapGesture {
            if picked == nil { decide(track, over: other, round: round, match: match) }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Sends this song through")
    }

    private func decide(_ winner: Track, over loser: Track, round: Int, match: Int) {
        Haptics.tap()
        pokedAt = Date()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { picked = winner.id }
        let isFinal = round == (store.cup?.roundCount ?? 1) - 1
        if !line.hasSuffix("\u{2026}") {
            line = isFinal ? "And the champion is\u{2026}" : ["Through to the next round!", "Onwards!", "It\u{2019}s a knockout.", "What a match.", "Next!"].randomElement() ?? ""
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            withAnimation(.easeInOut(duration: 0.3)) {
                store.pick(winner.id, round: round, match: match, loser: loser.id, library: library)
                picked = nil
            }
            if isFinal { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            line = "Pick the song you like more."
        }
    }

    // MARK: Champion

    private func championView(_ id: UUID) -> some View {
        let track = library.track(id)
        var party = stats
        party.asleep = false
        return VStack(spacing: 12) {
            ZStack(alignment: .topTrailing) {
                if let track { ArtworkView(track: track, size: 170, corner: 20) }
            }
            Text("\u{1F451} Champion").font(.caption.weight(.heavy)).foregroundStyle(.yellow)
            Text(track?.title ?? "Unknown").font(.title2.weight(.bold)).multilineTextAlignment(.center)
            Text(track?.artist ?? "").foregroundStyle(.secondary)
            HStack(spacing: 10) {
                OrbView(stats: party, look: OrbLook(rawValue: lookRaw) ?? .spark, playing: true, pokedAt: pokedAt, weather: .stars)
                    .frame(width: 60, height: 60)
                Text("\(orbName) is very proud. It wears the crown for a week; a new cup starts next week.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let track {
                Button {
                    Haptics.tap()
                    player.play([track], startAt: 0, shuffled: false)
                } label: {
                    Label("Play the Champion", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hue: track.shownHue, saturation: 0.6, brightness: 1))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.yellow.opacity(0.08)))
    }

    // MARK: Bracket

    private func bracket(_ cup: CupState) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(0..<cup.roundCount, id: \.self) { round in
                VStack(alignment: .leading, spacing: 6) {
                    Text(CupStore.roundName(round, of: cup.roundCount).uppercased())
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(.secondary)
                    ForEach(cup.results[round].indices, id: \.self) { match in
                        matchRow(round: round, match: match, winner: cup.results[round][match])
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func matchRow(round: Int, match: Int, winner: UUID?) -> some View {
        let sides = store.sides(round: round, match: match)
        return HStack(spacing: 6) {
            side(sides.0, winner: winner)
            Text("vs").font(.caption2).foregroundStyle(.tertiary)
            side(sides.1, winner: winner)
        }
    }

    private func side(_ id: UUID?, winner: UUID?) -> some View {
        let track = id.flatMap { library.track($0) }
        let won = id != nil && id == winner
        let lost = winner != nil && !won
        return Text(track?.title ?? "\u{2014}")
            .font(.caption.weight(won ? .bold : .regular))
            .foregroundStyle(lost ? Color.secondary.opacity(0.6) : (won ? Color.primary : Color.secondary))
            .strikethrough(lost)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Hall of fame

    @ViewBuilder
    private var hallOfFame: some View {
        if !store.champions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Hall of Fame").font(.headline)
                ForEach(store.champions.reversed()) { champion in
                    HStack {
                        Text("\u{1F451}")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(champion.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(champion.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(champion.date.formatted(date: .abbreviated, time: .omitted))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let track = library.track(champion.trackID) {
                            player.play([track], startAt: 0, shuffled: false)
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

// MARK: - Friday reminder

/// A gentle nudge on Friday at 6 pm, only while this week's cup is unfinished.
enum CupReminder {
    static let identifier = "vela.wispCupReminder"
    static let key = "cupReminder"

    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// Called whenever Vela leaves the screen (and after each match), so the message stays current.
    static func refresh() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        let store = CupStore.shared
        guard enabled, let cup = store.cup, cup.finishedAt == nil, let next = store.nextMatch else { return }

        let calendar = Calendar.current
        var friday = DateComponents()
        friday.weekday = 6
        friday.hour = 18
        guard let fire = calendar.nextDate(after: cup.weekStart, matching: friday, matchingPolicy: .nextTime),
              fire > Date(), fire < cup.weekStart.addingTimeInterval(7 * 86400) else { return }

        let left = store.matchesLeft()
        let round = CupStore.roundName(next.round, of: cup.roundCount)
        let waiting: String
        switch round {
        case "Final": waiting = "The Final is waiting!"
        case "Semi-finals", "Quarter-finals": waiting = "\(round) are waiting!"
        default: waiting = "The \(round) is waiting!"
        }
        let name = UserDefaults.standard.string(forKey: "orbName") ?? "Wisp"

        Task {
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "\u{1F3C6} \(name) Cup"
            content.body = "\(waiting) \(left) match\(left == 1 ? "" : "es") to go before the week\u{2019}s out."
            content.sound = .default
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
        }
    }
}
