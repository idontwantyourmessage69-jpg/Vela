import SwiftUI

// Song Duels: two songs face off, you tap the one you like more, and Wisp referees.
// Each pick nudges both songs' scores (like chess ratings), building a ranked Best Of list.

struct DuelRecord: Codable {
    var score: Double = 1000
    var wins = 0
    var losses = 0
    var duels: Int { wins + losses }
}

final class DuelStore: ObservableObject {
    static let shared = DuelStore()
    @Published private(set) var records: [UUID: DuelRecord] = [:]
    private let file: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vela", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        file = support.appendingPathComponent("duels.json")
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([UUID: DuelRecord].self, from: data) {
            records = saved
        }
    }

    func record(_ id: UUID) -> DuelRecord { records[id] ?? DuelRecord() }

    var totalDuels: Int { records.values.reduce(0) { $0 + $1.wins } }

    /// Returns true when it was an upset (the lower-rated song won).
    @discardableResult
    func decide(winner: UUID, loser: UUID) -> Bool {
        var a = record(winner)
        var b = record(loser)
        let expected = 1 / (1 + pow(10, (b.score - a.score) / 400))
        let k = 32.0
        let upset = a.score < b.score - 30
        a.score += k * (1 - expected)
        b.score -= k * (1 - expected)
        a.wins += 1
        b.losses += 1
        records[winner] = a
        records[loser] = b
        save()
        return upset
    }

    func reset() {
        records = [:]
        save()
    }

    /// Songs with at least two duels, best first.
    func ranking(in library: MusicLibrary) -> [(track: Track, record: DuelRecord)] {
        records.compactMap { (entry: (key: UUID, value: DuelRecord)) -> (track: Track, record: DuelRecord)? in
            guard entry.value.duels >= 2, let track = library.track(entry.key) else { return nil }
            return (track: track, record: entry.value)
        }
        .sorted { $0.record.score > $1.record.score }
    }

    private func save() {
        let snapshot = records
        let file = self.file
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: file, options: .atomic) }
        }
    }
}

// MARK: - Picking pairs

extension DuelStore {
    /// One song that hasn't duelled much, against one with a similar score.
    func nextPair(from library: MusicLibrary, history: ListeningHistory, avoiding last: Set<UUID>) -> (Track, Track)? {
        let played = Set(history.events.filter(\.countsAsPlay).map(\.trackID))
        var pool = library.tracks.filter { played.contains($0.id) || $0.isLiked }
        if pool.count < 6 { pool = library.tracks }
        guard pool.count >= 2 else { return nil }

        let byDuels = pool.sorted { record($0.id).duels < record($1.id).duels }
        let fresh = Array(byDuels.prefix(max(2, byDuels.count / 4))).filter { !last.contains($0.id) }
        guard let first = (fresh.isEmpty ? byDuels : fresh).randomElement() else { return nil }
        let firstScore = record(first.id).score
        let others = pool.filter { $0.id != first.id && !last.contains($0.id) }
        let sample = others.shuffled().prefix(12)
        guard let second = sample.min(by: { abs(record($0.id).score - firstScore) < abs(record($1.id).score - firstScore) })
                ?? pool.first(where: { $0.id != first.id }) else { return nil }
        return Bool.random() ? (first, second) : (second, first)
    }
}

// MARK: - Stats card

struct DuelsCard: View {
    @ObservedObject private var store = DuelStore.shared

    var body: some View {
        NavigationLink {
            SongDuelView()
        } label: {
            StatsCard(title: "Song Duels", trailing: store.totalDuels == 0 ? nil : "\(store.totalDuels) duels") {
                HStack(spacing: 12) {
                    Image(systemName: "figure.fencing")
                        .font(.title2)
                        .foregroundStyle(Color.listenAccent)
                    Text(store.totalDuels == 0
                         ? "Two songs face off. Pick your favourite and build your own Best Of list."
                         : "Keep duelling to sharpen your Best Of list.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - The duel

struct SongDuelView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var player: PlayerController
    @ObservedObject private var store = DuelStore.shared
    @AppStorage("orbLook") private var lookRaw = OrbLook.spark.rawValue
    @AppStorage("orbName") private var orbName = "Wisp"

    @State private var pair: (Track, Track)?
    @State private var picked: UUID?
    @State private var line = ""
    @State private var pokedAt = Date.distantPast
    @State private var stats = OrbStats()

    private static let calls = ["Ooh, good pick.", "Fair.", "Noted.", "Solid choice.", "I'd have picked that too.",
                                "Bold.", "Respect.", "Into the Best Of it goes.", "Tough one!", "Obviously."]
    private static let upsets = ["Upset!", "Whoa, an upset!", "Didn't see that coming.", "The underdog wins!"]

    var body: some View {
        VStack(spacing: 14) {
            if let pair {
                card(pair.0, against: pair.1)
                referee
                card(pair.1, against: pair.0)
                Button("Can\u{2019}t Decide") { Haptics.tap(); nextRound(after: 0) }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Spacer()
                Text("Add a couple of songs to start duelling.").foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 80)
        .navigationTitle("Song Duels")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                NavigationLink {
                    BestOfView()
                } label: {
                    Label("Best Of", systemImage: "trophy")
                }
            }
        }
        .onAppear {
            stats = OrbStats.compute(history: history, library: library)
            if pair == nil {
                line = "\(orbName) is refereeing. Tap the song you like more."
                nextRound(after: 0)
            }
        }
    }

    private var referee: some View {
        HStack(spacing: 12) {
            OrbView(stats: stats, look: OrbLook(rawValue: lookRaw) ?? .spark, playing: true, pokedAt: pokedAt)
                .frame(width: 54, height: 54)
            Text(line)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(.easeInOut(duration: 0.2), value: line)
            Text("VS")
                .font(.system(size: 15, weight: .heavy, design: .rounded))
                .foregroundStyle(.secondary)
        }
    }

    private func card(_ track: Track, against other: Track) -> some View {
        let isPicked = picked == track.id
        let isLoser = picked != nil && !isPicked
        let colour = Color(hue: track.shownHue, saturation: 0.6, brightness: 1)
        let record = store.record(track.id)
        return HStack(spacing: 14) {
                ArtworkView(track: track, size: 96, corner: 12)
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title).font(.headline).lineLimit(2)
                    Text(track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    if record.duels > 0 {
                        Text("\(record.wins) won \u{00B7} \(record.losses) lost")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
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
                        .font(.system(size: 34))
                        .foregroundStyle(colour)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Listen to \(track.title)")
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(colour.opacity(isPicked ? 0.32 : 0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(isPicked ? colour : Color.clear, lineWidth: 2)
            )
            .scaleEffect(isPicked ? 1.03 : (isLoser ? 0.95 : 1))
            .opacity(isLoser ? 0.45 : 1)
            .contentShape(Rectangle())
            .onTapGesture {
                if picked == nil { pick(track, over: other) }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Picks this song")
    }

    private func pick(_ winner: Track, over loser: Track) {
        Haptics.tap()
        let upset = store.decide(winner: winner.id, loser: loser.id)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { picked = winner.id }
        pokedAt = Date()
        line = (upset ? Self.upsets : Self.calls).randomElement() ?? ""
        nextRound(after: 0.7)
    }

    private func nextRound(after delay: Double) {
        let last = Set([pair?.0.id, pair?.1.id].compactMap { $0 })
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let next = store.nextPair(from: library, history: history, avoiding: last)
            withAnimation(.easeInOut(duration: 0.25)) {
                pair = next
                picked = nil
            }
        }
    }
}

// MARK: - Best Of

struct BestOfView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: PlayerController
    @ObservedObject private var store = DuelStore.shared
    @State private var confirmReset = false
    @State private var savedNote: String?

    var body: some View {
        let ranking = store.ranking(in: library)
        List {
            if ranking.isEmpty {
                Text("Songs show up here after two duels each.")
                    .foregroundStyle(.secondary)
            } else {
                Section {
                    Button {
                        Haptics.tap()
                        player.play(ranking.map { $0.track }, startAt: 0, shuffled: false)
                    } label: {
                        Label("Play Best Of", systemImage: "play.fill")
                    }
                    Button {
                        let top = ranking.prefix(50).map { $0.track.id }
                        _ = library.createPlaylist(named: "Best Of (Song Duels)", with: Array(top))
                        Haptics.tap()
                        savedNote = "Saved the top \(top.count) as a playlist."
                    } label: {
                        Label("Save Top 50 as Playlist", systemImage: "music.note.list")
                    }
                } footer: {
                    if let savedNote { Text(savedNote) }
                }
                Section("Ranking") {
                    ForEach(Array(ranking.enumerated()), id: \.offset) { place, entry in
                        HStack(spacing: 12) {
                            Text(medal(place))
                                .font(.headline.monospacedDigit())
                                .frame(width: 34)
                            ArtworkView(track: entry.track, size: 40, corner: 6)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.track.title).lineLimit(1)
                                Text(entry.track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Text("\(entry.record.wins)\u{2013}\(entry.record.losses)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            player.play(ranking.map { $0.track }, startAt: place, shuffled: false)
                        }
                    }
                }
                Section {
                    Button("Reset All Duels", role: .destructive) { confirmReset = true }
                }
            }
        }
        .navigationTitle("Best Of")
        .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 70) }
        .confirmationDialog("Reset all duels?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { store.reset() }
        } message: {
            Text("Every song goes back to an even score. This can\u{2019}t be undone.")
        }
    }

    private func medal(_ place: Int) -> String {
        switch place {
        case 0: return "\u{1F947}"
        case 1: return "\u{1F948}"
        case 2: return "\u{1F949}"
        default: return "\(place + 1)"
        }
    }
}
