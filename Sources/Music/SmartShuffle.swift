import SwiftUI

/// Smart Shuffle: a weighted random order shaped by your settings, then spaced out so the same
/// artist or album doesn't come round again too soon.
enum SmartShuffle {
    enum Favour: String, CaseIterable, Identifiable {
        case balanced, favourites, discovery
        var id: String { rawValue }
        var label: String {
            switch self {
            case .balanced: return "Balanced"
            case .favourites: return "Favourites"
            case .discovery: return "Discovery"
            }
        }
        var detail: String {
            switch self {
            case .balanced: return "Play counts don't matter."
            case .favourites: return "Songs you play a lot come up more."
            case .discovery: return "Songs you rarely or never play come up more."
            }
        }
    }

    enum Length: String, CaseIterable, Identifiable {
        case any, preferShorter, preferLonger, skipVeryLong, skipVeryShort
        var id: String { rawValue }
        var label: String {
            switch self {
            case .any: return "Any length"
            case .preferShorter: return "Prefer shorter songs"
            case .preferLonger: return "Prefer longer songs"
            case .skipVeryLong: return "Save very long ones for last (8 min+)"
            case .skipVeryShort: return "Save very short ones for last (under 1:30)"
            }
        }
    }

    /// Settings, read from UserDefaults (the Shuffle settings screen writes them).
    struct Settings {
        var enabled = true
        var avoidRecent = true
        var recentHours = 24
        var spreadArtists = true
        var spreadAlbums = true
        var likedBoost = true
        var newBoost = false
        var favour: Favour = .balanced
        var length: Length = .any
        var harmonic = false

        static var current: Settings {
            let d = UserDefaults.standard
            var s = Settings()
            s.enabled = d.object(forKey: "smartShuffle") as? Bool ?? true
            s.avoidRecent = d.object(forKey: "shuffleAvoidRecent") as? Bool ?? true
            s.recentHours = d.object(forKey: "shuffleRecentHours") as? Int ?? 24
            s.spreadArtists = d.object(forKey: "shuffleSpreadArtists") as? Bool ?? true
            s.spreadAlbums = d.object(forKey: "shuffleSpreadAlbums") as? Bool ?? true
            s.likedBoost = d.object(forKey: "shuffleLikedBoost") as? Bool ?? true
            s.newBoost = d.object(forKey: "shuffleNewBoost") as? Bool ?? false
            s.favour = Favour(rawValue: d.string(forKey: "shuffleFavour") ?? "") ?? .balanced
            s.length = Length(rawValue: d.string(forKey: "shuffleLength") ?? "") ?? .any
            s.harmonic = d.bool(forKey: "shuffleHarmonic")
            return s
        }
    }

    /// Shuffles `tracks`. `first`, if given, stays at the front (the song you tapped).
    static func order(_ tracks: [Track], history: ListeningHistory, first: Track? = nil) -> [Track] {
        var pool = tracks
        var result: [Track] = []
        if let first, let i = pool.firstIndex(where: { $0.id == first.id }) {
            result.append(pool.remove(at: i))
        }
        let settings = Settings.current
        guard settings.enabled else { return result + pool.shuffled() }

        let now = Date()
        let lastHeard = Dictionary(history.events.map { ($0.trackID, $0.start) }, uniquingKeysWith: max)
        let plays = Dictionary(grouping: history.events.filter(\.countsAsPlay), by: \.trackID).mapValues(\.count)
        let recentCutoff = now.addingTimeInterval(-Double(settings.recentHours) * 3600)

        // 1. Weighted random order: a random key per song, raised to 1/weight (bigger weight = earlier, on average).
        func weight(_ track: Track) -> Double {
            var w = 1.0
            let count = Double(plays[track.id] ?? 0)
            switch settings.favour {
            case .balanced: break
            case .favourites: w *= 1 + log(1 + count)
            case .discovery: w *= count == 0 ? 2.5 : 1 / (1 + log(1 + count))
            }
            if settings.likedBoost && track.isLiked { w *= 1.8 }
            if settings.newBoost && now.timeIntervalSince(track.dateAdded) < 14 * 86_400 { w *= 1.6 }
            switch settings.length {
            case .any: break
            case .preferShorter: w *= track.duration > 0 ? max(0.3, min(2, 210 / track.duration)) : 1
            case .preferLonger: w *= track.duration > 0 ? max(0.3, min(2, track.duration / 210)) : 1
            case .skipVeryLong: if track.duration >= 480 { w *= 0.05 }
            case .skipVeryShort: if track.duration > 0 && track.duration < 90 { w *= 0.05 }
            }
            return max(w, 0.0001)
        }

        func weightedShuffle(_ list: [Track]) -> [Track] {
            list.map { (track: $0, key: pow(Double.random(in: 0.000001...1), 1 / weight($0))) }
                .sorted { $0.key > $1.key }
                .map { $0.track }
        }

        // Recently heard songs go after everything else (still shuffled among themselves).
        var fresh = pool
        var recent: [Track] = []
        if settings.avoidRecent {
            fresh = pool.filter { (lastHeard[$0.id] ?? .distantPast) < recentCutoff }
            recent = pool.filter { (lastHeard[$0.id] ?? .distantPast) >= recentCutoff }
        }
        let ordered = weightedShuffle(fresh) + weightedShuffle(recent)

        // 2. Spacing: take the next song that doesn't repeat a recent artist / album, if there is one.
        //    Harmonic mixing: better still, one whose key and tempo blend with the song before.
        guard settings.spreadArtists || settings.spreadAlbums || settings.harmonic else { return result + ordered }
        let artistGap = 3
        let albumGap = 4
        var remaining = ordered
        while !remaining.isEmpty {
            let recentArtists = result.suffix(artistGap).map { $0.artist.lowercased() }
            let recentAlbums = result.suffix(albumGap).filter { $0.album != "Unknown Album" }.map(\.albumKey)
            // Only look a little ahead, so the weighting above still mostly decides the order.
            let window = remaining.prefix(settings.harmonic ? 40 : 25)
            func spaced(_ candidate: Track) -> Bool {
                !(settings.spreadArtists && recentArtists.contains(candidate.artist.lowercased()))
                    && !(settings.spreadAlbums && candidate.album != "Unknown Album" && recentAlbums.contains(candidate.albumKey))
            }
            let previous = result.last?.analysis
            func flows(_ candidate: Track) -> Bool {
                guard let previous, let next = candidate.analysis else { return false }
                return MusicalKey.compatible(previous.key, next.key) && MusicalKey.tempoCompatible(previous.bpm, next.bpm)
            }
            let harmonicPick = settings.harmonic && previous != nil ? window.firstIndex(where: { spaced($0) && flows($0) }) : nil
            let pick = harmonicPick ?? window.firstIndex(where: spaced) ?? remaining.startIndex
            result.append(remaining.remove(at: pick))
        }
        return result
    }
}

/// Smart Shuffle settings (Listen Settings, and Now Playing's ••• menu).
struct ShuffleSettingsView: View {
    @AppStorage("smartShuffle") private var enabled = true
    @AppStorage("shuffleAvoidRecent") private var avoidRecent = true
    @AppStorage("shuffleRecentHours") private var recentHours = 24
    @AppStorage("shuffleSpreadArtists") private var spreadArtists = true
    @AppStorage("shuffleSpreadAlbums") private var spreadAlbums = true
    @AppStorage("shuffleLikedBoost") private var likedBoost = true
    @AppStorage("shuffleNewBoost") private var newBoost = false
    @AppStorage("shuffleFavour") private var favour: SmartShuffle.Favour = .balanced
    @AppStorage("shuffleLength") private var length: SmartShuffle.Length = .any
    @AppStorage("shuffleHarmonic") private var harmonic = false

    var body: some View {
        Form {
            Section {
                Toggle("Smart Shuffle", isOn: $enabled)
            } footer: {
                Text(enabled
                     ? "Shuffle follows the rules below. They apply the next time you shuffle."
                     : "Plain random shuffle.")
            }

            if enabled {
                Section {
                    Toggle("Hold Back Recently Played", isOn: $avoidRecent)
                    if avoidRecent {
                        Picker("Counts as recent", selection: $recentHours) {
                            Text("Last hour").tag(1)
                            Text("Last 6 hours").tag(6)
                            Text("Last 24 hours").tag(24)
                            Text("Last 3 days").tag(72)
                            Text("Last week").tag(168)
                        }
                    }
                } footer: {
                    Text("Songs you've heard recently wait until everything else has played.")
                }

                Section {
                    Toggle("Spread Out Artists", isOn: $spreadArtists)
                    Toggle("Spread Out Albums", isOn: $spreadAlbums)
                } footer: {
                    Text("Avoids the same artist within 3 songs and the same album within 4, when possible.")
                }

                Section {
                    Toggle("Harmonic Mixing", isOn: $harmonic)
                } header: {
                    Text("Flow")
                } footer: {
                    Text("Each song leads into one in a key that blends with it (on the Camelot wheel) at a similar tempo, when there's one nearby. "
                         + "Uses the tempo and key Vela works out for each song.")
                }

                Section {
                    Picker("Favour", selection: $favour) {
                        ForEach(SmartShuffle.Favour.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Boost Liked Songs", isOn: $likedBoost)
                    Toggle("Boost Recently Added", isOn: $newBoost)
                } header: {
                    Text("What comes up more")
                } footer: {
                    Text(favour.detail + " Boosts make songs likelier to come up early; nothing is ever left out.")
                }

                Section("Song length") {
                    Picker("Length", selection: $length) {
                        ForEach(SmartShuffle.Length.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
        }
        .navigationTitle("Shuffle")
        .navigationBarTitleDisplayMode(.inline)
        .tint(.listenAccent)
    }
}
