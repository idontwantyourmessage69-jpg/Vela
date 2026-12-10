import SwiftUI

// Smart playlists you build yourself: rules like "liked", "tagged gym", "over 120 BPM",
// "under 3 minutes" or "played in the last 30 days". They update themselves as the
// library and your listening change. Kept in ruleplaylists.json.

enum RuleField: String, Codable, CaseIterable, Identifiable {
    case liked, tag, artist, album, title, minutes, bpm, energy, year, plays, playedWithin, notPlayedFor, addedWithin

    var id: String { rawValue }

    var label: String {
        switch self {
        case .liked: return "Liked"
        case .tag: return "Tag"
        case .artist: return "Artist"
        case .album: return "Album"
        case .title: return "Title"
        case .minutes: return "Length (minutes)"
        case .bpm: return "Tempo (BPM)"
        case .energy: return "Energy (0\u{2013}100)"
        case .year: return "Year"
        case .plays: return "Times Played"
        case .playedWithin: return "Played in Last (days)"
        case .notPlayedFor: return "Not Played for (days)"
        case .addedWithin: return "Added in Last (days)"
        }
    }

    enum Kind { case flag, tag, text, number, days }

    var kind: Kind {
        switch self {
        case .liked: return .flag
        case .tag: return .tag
        case .artist, .album, .title: return .text
        case .minutes, .bpm, .energy, .year, .plays: return .number
        case .playedWithin, .notPlayedFor, .addedWithin: return .days
        }
    }

    var ops: [RuleOp] {
        switch kind {
        case .flag, .tag: return [.is, .isNot]
        case .text: return [.contains, .is, .isNot]
        case .number: return [.moreThan, .lessThan, .is]
        case .days: return [.is]
        }
    }
}

enum RuleOp: String, Codable, Identifiable {
    case `is`, isNot, contains, moreThan, lessThan
    var id: String { rawValue }

    func label(for field: RuleField) -> String {
        switch (self, field.kind) {
        case (.is, .flag): return "is"
        case (.isNot, .flag): return "is not"
        case (.is, .tag): return "has"
        case (.isNot, .tag): return "doesn't have"
        case (.is, .number): return "is"
        case (.is, .days): return "within"
        case (.is, _): return "is"
        case (.isNot, _): return "is not"
        case (.contains, _): return "contains"
        case (.moreThan, _): return "over"
        case (.lessThan, _): return "under"
        }
    }
}

struct PlaylistRule: Codable, Identifiable, Hashable {
    var id = UUID()
    var field: RuleField = .liked
    var op: RuleOp = .is
    var text = ""
    var number: Double = 0

    /// A short description, e.g. "Tempo over 120".
    var summary: String {
        let name = field.label.replacingOccurrences(of: " (minutes)", with: "")
            .replacingOccurrences(of: " (BPM)", with: "")
            .replacingOccurrences(of: " (0\u{2013}100)", with: "")
            .replacingOccurrences(of: " (days)", with: "")
        let value: String
        switch field.kind {
        case .flag: return op == .is ? "Liked" : "Not liked"
        case .tag: return (op == .is ? "Tagged #" : "Not tagged #") + text
        case .text: value = "\u{201C}\(text)\u{201D}"
        case .number: value = number == number.rounded() ? String(Int(number)) : String(format: "%.1f", number)
        case .days: return "\(name) \(Int(number)) days"
        }
        return "\(name) \(op.label(for: field)) \(value)"
    }
}

enum RuleSort: String, Codable, CaseIterable, Identifiable {
    case title, artist, recentlyAdded, mostPlayed, tempo, random
    var id: String { rawValue }
    var label: String {
        switch self {
        case .title: return "Title"
        case .artist: return "Artist"
        case .recentlyAdded: return "Recently Added"
        case .mostPlayed: return "Most Played"
        case .tempo: return "Tempo"
        case .random: return "Random"
        }
    }
}

struct RulePlaylist: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "Smart Playlist"
    var rules: [PlaylistRule] = [PlaylistRule()]
    var matchAll = true
    var sort: RuleSort = .title
    /// 0 = no limit.
    var limit = 0

    var summary: String {
        let parts = rules.map(\.summary)
        return parts.isEmpty ? "Every song" : parts.joined(separator: matchAll ? ", " : " or ")
    }

    /// The songs that match right now.
    func tracks(library: MusicLibrary, history: ListeningHistory) -> [Track] {
        let facts = RuleFacts(history: history)
        let now = Date()
        let matched = library.tracks.filter { track in
            if rules.isEmpty { return true }
            return matchAll ? rules.allSatisfy { Self.matches($0, track, facts, now) }
                            : rules.contains { Self.matches($0, track, facts, now) }
        }
        var sorted: [Track]
        switch sort {
        case .title: sorted = matched.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .artist: sorted = matched.sorted { ($0.artist.lowercased(), $0.album.lowercased(), $0.trackNumber ?? 0) < ($1.artist.lowercased(), $1.album.lowercased(), $1.trackNumber ?? 0) }
        case .recentlyAdded: sorted = matched.sorted { $0.dateAdded > $1.dateAdded }
        case .mostPlayed: sorted = matched.sorted { (facts.plays[$0.id] ?? 0) > (facts.plays[$1.id] ?? 0) }
        case .tempo: sorted = matched.sorted { ($0.analysis?.bpm ?? 0) < ($1.analysis?.bpm ?? 0) }
        case .random:
            // The same order all day, so the list doesn't jump around while you look at it.
            let idBits: UInt64 = withUnsafeBytes(of: id.uuid) { $0.load(as: UInt64.self) }
            var rng = DayRandom(seed: UInt64(Calendar.current.ordinality(of: .day, in: .era, for: now) ?? 0) &+ idBits)
            sorted = matched.shuffled(using: &rng)
        }
        if limit > 0 { sorted = Array(sorted.prefix(limit)) }
        return sorted
    }

    private static func matches(_ rule: PlaylistRule, _ track: Track, _ facts: RuleFacts, _ now: Date) -> Bool {
        let positive = rule.op != .isNot
        switch rule.field {
        case .liked:
            return track.isLiked == positive
        case .tag:
            let tag = rule.text.lowercased()
            guard !tag.isEmpty else { return true }
            return track.tagList.contains(tag) == positive
        case .artist: return text(track.artist, rule)
        case .album: return text(track.album, rule)
        case .title: return text(track.title, rule)
        case .minutes: return number(track.duration / 60, rule)
        case .bpm:
            guard let bpm = track.analysis?.bpm else { return false }
            return number(bpm, rule)
        case .energy:
            guard let energy = track.analysis?.energy else { return false }
            return number(energy * 100, rule)
        case .year:
            guard let year = track.year else { return false }
            return number(Double(year), rule)
        case .plays:
            return number(Double(facts.plays[track.id] ?? 0), rule)
        case .playedWithin:
            guard let last = facts.lastPlayed[track.id] else { return false }
            return now.timeIntervalSince(last) <= rule.number * 86400
        case .notPlayedFor:
            guard let last = facts.lastPlayed[track.id] else { return true }
            return now.timeIntervalSince(last) >= rule.number * 86400
        case .addedWithin:
            return now.timeIntervalSince(track.dateAdded) <= rule.number * 86400
        }
    }

    private static func text(_ value: String, _ rule: PlaylistRule) -> Bool {
        let wanted = rule.text.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        switch rule.op {
        case .contains: return value.range(of: wanted, options: options) != nil
        case .isNot: return value.compare(wanted, options: options) != .orderedSame
        default: return value.compare(wanted, options: options) == .orderedSame
        }
    }

    private static func number(_ value: Double, _ rule: PlaylistRule) -> Bool {
        switch rule.op {
        case .moreThan: return value > rule.number
        case .lessThan: return value < rule.number
        default: return abs(value - rule.number) < 0.5
        }
    }
}

/// Play counts and last plays, worked out once per evaluation.
private struct RuleFacts {
    var plays: [UUID: Int] = [:]
    var lastPlayed: [UUID: Date] = [:]

    init(history: ListeningHistory) {
        for event in history.events {
            if event.countsAsPlay { plays[event.trackID, default: 0] += 1 }
            if (lastPlayed[event.trackID] ?? .distantPast) < event.start { lastPlayed[event.trackID] = event.start }
        }
    }
}

private struct DayRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

final class RulePlaylistStore: ObservableObject {
    static let shared = RulePlaylistStore()
    @Published private(set) var playlists: [RulePlaylist] = []

    private let file: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vela", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("ruleplaylists.json")
    }()

    init() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([RulePlaylist].self, from: data) {
            playlists = saved
        }
    }

    func playlist(_ id: UUID) -> RulePlaylist? { playlists.first { $0.id == id } }

    func save(_ playlist: RulePlaylist) {
        if let i = playlists.firstIndex(where: { $0.id == playlist.id }) {
            playlists[i] = playlist
        } else {
            playlists.append(playlist)
        }
        write()
    }

    func delete(at offsets: IndexSet) {
        playlists.remove(atOffsets: offsets)
        write()
    }

    func delete(_ id: UUID) {
        playlists.removeAll { $0.id == id }
        write()
    }

    private func write() {
        if let data = try? JSONEncoder().encode(playlists) { try? data.write(to: file, options: .atomic) }
    }
}

// MARK: - Views

struct RulePlaylistRow: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory
    let playlist: RulePlaylist

    var body: some View {
        let count = playlist.tracks(library: library, history: history).count
        HStack(spacing: 12) {
            Image(systemName: "wand.and.stars")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 54, height: 54)
                .background(
                    LinearGradient(colors: [Color.listenAccent, Color.purple.opacity(0.6)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name).font(.body.weight(.semibold)).lineLimit(1)
                Text("\(count) song\(count == 1 ? "" : "s") \u{00B7} \(playlist.summary)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

struct RulePlaylistView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var ui: MusicUIState
    @ObservedObject private var store = RulePlaylistStore.shared
    @Environment(\.dismiss) private var dismiss
    let playlistID: UUID
    @State private var editing = false

    var body: some View {
        if let playlist = store.playlist(playlistID) {
            let tracks = playlist.tracks(library: library, history: history)
            TrackListScreen(tracks: tracks) {
                VStack(spacing: 8) {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 40, weight: .semibold))
                        .foregroundStyle(Color.listenAccent)
                    Text(playlist.name).font(.title2.bold())
                    Text((playlist.matchAll ? "" : "Any of: ") + playlist.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 10) {
                        Button { editing = true } label: {
                            Label("Edit Rules", systemImage: "slider.horizontal.3")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        if !tracks.isEmpty {
                            Button { ui.addToPlaylist = TrackSelection(tracks: tracks) } label: {
                                Label("Save Copy", systemImage: "plus.square.on.square")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowSeparator(.hidden)

                if tracks.isEmpty {
                    Text("No songs match these rules yet.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                } else {
                    PlayShuffleHeader(tracks: tracks)
                }
            }
            .navigationTitle(playlist.name)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $editing) {
                RulePlaylistEditor(playlist: playlist, onDelete: { dismiss() })
            }
        } else {
            Text("This smart playlist was deleted.").foregroundStyle(.secondary)
        }
    }
}

struct RulePlaylistEditor: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory
    @Environment(\.dismiss) private var dismiss
    @State var playlist: RulePlaylist
    var isNew = false
    var onDelete: (() -> Void)? = nil
    @State private var confirmDelete = false

    var body: some View {
        let count = playlist.tracks(library: library, history: history).count
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $playlist.name)
                    Picker("Match", selection: $playlist.matchAll) {
                        Text("All Rules").tag(true)
                        Text("Any Rule").tag(false)
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    ForEach($playlist.rules) { $rule in
                        RuleEditorRow(rule: $rule, tags: library.allTags)
                    }
                    .onDelete { playlist.rules.remove(atOffsets: $0) }
                    Button {
                        playlist.rules.append(PlaylistRule())
                    } label: {
                        Label("Add Rule", systemImage: "plus.circle.fill")
                    }
                } header: {
                    Text("Rules")
                } footer: {
                    Text("\(count) song\(count == 1 ? "" : "s") match right now. Swipe a rule to remove it. Tempo and energy only count songs Vela has analysed.")
                }

                Section {
                    Picker("Order", selection: $playlist.sort) {
                        ForEach(RuleSort.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Limit", selection: $playlist.limit) {
                        Text("No Limit").tag(0)
                        ForEach([10, 25, 50, 100, 200], id: \.self) { Text("\($0) Songs").tag($0) }
                    }
                }

                if !isNew {
                    Section {
                        Button("Delete Smart Playlist", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(isNew ? "New Smart Playlist" : "Edit Smart Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var saved = playlist
                        saved.name = saved.name.trimmingCharacters(in: .whitespaces).isEmpty ? "Smart Playlist" : saved.name
                        RulePlaylistStore.shared.save(saved)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .confirmationDialog("Delete \u{201C}\(playlist.name)\u{201D}?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    RulePlaylistStore.shared.delete(playlist.id)
                    dismiss()
                    onDelete?()
                }
            } message: {
                Text("Only the rules are deleted; your songs stay.")
            }
        }
        .tint(.listenAccent)
    }
}

private struct RuleEditorRow: View {
    @Binding var rule: PlaylistRule
    let tags: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Field", selection: Binding(get: { rule.field }, set: { field in
                    rule.field = field
                    if !field.ops.contains(rule.op) { rule.op = field.ops[0] }
                    if field.kind == .tag, rule.text.isEmpty { rule.text = tags.first ?? "" }
                    if field.kind == .days, rule.number <= 0 { rule.number = 30 }
                    if field == .bpm, rule.number == 0 { rule.number = 120 }
                    if field == .minutes, rule.number == 0 { rule.number = 3 }
                })) {
                    ForEach(RuleField.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                Spacer(minLength: 0)
                if rule.field.ops.count > 1 {
                    Picker("Condition", selection: $rule.op) {
                        ForEach(rule.field.ops) { Text($0.label(for: rule.field)).tag($0) }
                    }
                    .labelsHidden()
                }
            }
            switch rule.field.kind {
            case .flag:
                EmptyView()
            case .tag:
                if tags.isEmpty {
                    Text("No tags yet.").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Picker("Tag", selection: $rule.text) {
                        ForEach(tags, id: \.self) { Text("#\($0)").tag($0) }
                    }
                }
            case .text:
                TextField(rule.field.label, text: $rule.text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            case .number, .days:
                HStack {
                    TextField("Value", value: $rule.number, format: .number)
                        .keyboardType(.decimalPad)
                    if rule.field.kind == .days { Text("days").foregroundStyle(.secondary) }
                }
            }
        }
        .padding(.vertical, 2)
    }
}
