import SwiftUI

// Tag suggestions: from each song's tempo, energy and key (worked out by listening to it).
// Your own tags with a few songs in them are learned from ("sounds like your other gym songs");
// a handful of starter tags (gym, chill, rainy, party, focus) use simple rules.

struct TagSuggestion: Identifiable {
    var id: String { tag }
    let tag: String
    let reason: String
    let tracks: [Track]
}

enum TagSuggester {
    static let dismissedKey = "tagSuggestDismissed"

    static var dismissed: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: dismissedKey) ?? [])
    }

    static func dismiss(tag: String, ids: [UUID]) {
        var set = dismissed
        for id in ids { set.insert(tag + "|" + id.uuidString) }
        UserDefaults.standard.set(Array(set), forKey: dismissedKey)
    }

    /// Tempo, energy and key as three numbers of similar size.
    private static func features(_ a: SongAnalysis) -> (Double, Double, Double) {
        (min(1, max(0, (a.bpm - 70) / 110)), a.energy, a.key >= 12 ? 0.5 : 0)
    }

    private static func distance(_ x: (Double, Double, Double), _ y: (Double, Double, Double)) -> Double {
        let a = x.0 - y.0
        let b = x.1 - y.1
        let c = x.2 - y.2
        return (a * a + b * b + c * c).squareRoot()
    }

    private struct Starter {
        let tag: String
        let reason: String
        let test: (SongAnalysis) -> Bool
    }

    private static let starters: [Starter] = [
        Starter(tag: "gym", reason: "Fast and intense") { $0.bpm >= 118 && $0.energy >= 0.68 },
        Starter(tag: "party", reason: "Upbeat, danceable and in a major key") { $0.energy >= 0.6 && $0.bpm >= 115 && $0.bpm <= 132 && $0.key < 12 },
        Starter(tag: "chill", reason: "Calm and unhurried") { $0.energy <= 0.35 && $0.bpm < 105 },
        Starter(tag: "rainy", reason: "Mellow and in a minor key") { $0.key >= 12 && $0.energy <= 0.5 },
        Starter(tag: "focus", reason: "Steady and easy to work to") { $0.energy >= 0.25 && $0.energy <= 0.55 && $0.bpm >= 85 && $0.bpm <= 118 && $0.hasSteadyBeat },
    ]

    static func suggestions(for tracks: [Track]) -> [TagSuggestion] {
        let hidden = dismissed
        let analysed = tracks.filter { $0.analysis != nil }
        var result: [TagSuggestion] = []
        var learnedTags = Set<String>()

        // Learned from your tags.
        let tagged = Dictionary(grouping: analysed.flatMap { track in track.tagList.map { ($0, track) } }, by: { $0.0 })
        for (tag, pairs) in tagged where pairs.count >= 3 {
            let points: [(Double, Double, Double)] = pairs.compactMap { pair in pair.1.analysis.map { features($0) } }
            let n = Double(points.count)
            let tempo: Double = points.map { $0.0 }.reduce(0, +) / n
            let energy: Double = points.map { $0.1 }.reduce(0, +) / n
            let minor: Double = points.map { $0.2 }.reduce(0, +) / n
            let centre = (tempo, energy, minor)
            let spread = points.map { distance($0, centre) }.reduce(0, +) / n
            let reach = min(0.3, max(0.12, spread * 1.15))
            let matches = analysed
                .filter { !$0.tagList.contains(tag) && !hidden.contains(tag + "|" + $0.id.uuidString) }
                .compactMap { track -> (Track, Double)? in
                    guard let a = track.analysis else { return nil }
                    let d = distance(features(a), centre)
                    return d <= reach ? (track, d) : nil
                }
                .sorted { $0.1 < $1.1 }
                .prefix(30)
                .map { $0.0 }
            learnedTags.insert(tag)
            if !matches.isEmpty {
                result.append(TagSuggestion(tag: tag, reason: "Sounds like your other \u{201C}\(tag)\u{201D} songs", tracks: Array(matches)))
            }
        }

        // Starter tags (unless that tag has been learned already).
        for starter in starters where !learnedTags.contains(starter.tag) {
            let matches = analysed.filter { track in
                guard let a = track.analysis, !track.tagList.contains(starter.tag),
                      !hidden.contains(starter.tag + "|" + track.id.uuidString) else { return false }
                return starter.test(a)
            }
            if matches.count >= 3 {
                result.append(TagSuggestion(tag: starter.tag, reason: starter.reason, tracks: Array(matches.prefix(30))))
            }
        }
        return result.sorted { $0.tracks.count > $1.tracks.count }
    }
}

/// Playlists › Tags › Suggestions.
struct TagSuggestionsView: View {
    @EnvironmentObject private var library: MusicLibrary
    /// Songs unticked per tag (everything starts ticked).
    @State private var unticked: [String: Set<UUID>] = [:]
    @State private var refresh = 0

    var body: some View {
        let suggestions = TagSuggester.suggestions(for: library.tracks)
        let analysed = library.tracks.filter { $0.analysis != nil }.count
        List {
            if suggestions.isEmpty {
                Section {
                    Text(analysed == 0
                         ? "Suggestions come from each song\u{2019}s tempo, energy and key. Turn on Work Out Tempo and Key in Listen Settings and Vela will listen to your songs."
                         : "No suggestions right now. They\u{2019}ll appear as you tag more songs and add new ones.")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(suggestions) { suggestion in
                section(suggestion)
            }
        }
        .navigationTitle("Tag Suggestions")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 70) }
        .id(refresh)
    }

    private func section(_ suggestion: TagSuggestion) -> some View {
        let off = unticked[suggestion.tag] ?? []
        let chosen = suggestion.tracks.filter { !off.contains($0.id) }
        return Section {
            ForEach(suggestion.tracks) { track in
                Button {
                    var set = unticked[suggestion.tag] ?? []
                    if set.contains(track.id) { set.remove(track.id) } else { set.insert(track.id) }
                    unticked[suggestion.tag] = set
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: off.contains(track.id) ? "circle" : "checkmark.circle.fill")
                            .foregroundStyle(off.contains(track.id) ? Color.secondary : TagColor.of(suggestion.tag))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.title).lineLimit(1)
                            Text(detail(track)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            HStack {
                Button {
                    Haptics.tap()
                    library.setTag(suggestion.tag, on: Set(chosen.map(\.id)), true)
                    // Unticked ones won't be suggested for this tag again.
                    TagSuggester.dismiss(tag: suggestion.tag, ids: Array(off))
                    unticked[suggestion.tag] = nil
                    refresh += 1
                } label: {
                    Text("Tag \(chosen.count) Song\(chosen.count == 1 ? "" : "s")")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(TagColor.of(suggestion.tag))
                .disabled(chosen.isEmpty)
                Button {
                    TagSuggester.dismiss(tag: suggestion.tag, ids: suggestion.tracks.map(\.id))
                    refresh += 1
                } label: {
                    Text("Not These").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .listRowSeparator(.hidden)
        } header: {
            HStack(spacing: 8) {
                TagChip(tag: suggestion.tag)
                Text(suggestion.reason)
                    .font(.caption)
                    .textCase(nil)
            }
        }
    }

    private func detail(_ track: Track) -> String {
        guard let a = track.analysis else { return track.artist }
        let energy = a.energy >= 0.66 ? "high energy" : (a.energy <= 0.33 ? "calm" : "medium energy")
        return "\(track.artist) \u{00B7} \(a.tempoText) \u{00B7} \(MusicalKey.name(a.key)) \u{00B7} \(energy)"
    }
}
