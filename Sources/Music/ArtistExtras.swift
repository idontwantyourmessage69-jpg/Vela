import SwiftUI

// Artist pages 2.0: the artist's colours, when you first heard them, their top songs,
// their best song in Song Duels, and any Wisp Cup wins.

/// The artist's colour: the average of their songs' colours (around the colour wheel).
enum ArtistColour {
    static func hue(of tracks: [Track]) -> Double {
        var x = 0.0, y = 0.0
        for track in tracks {
            let hue = VisualizerPalette(seed: ArtSeed.of(track.id)).hue
            x += cos(hue * 2 * .pi)
            y += sin(hue * 2 * .pi)
        }
        guard x != 0 || y != 0 else { return 0.75 }
        var hue = atan2(y, x) / (2 * .pi)
        if hue < 0 { hue += 1 }
        return hue
    }
}

/// A soft glow behind the artist's header, in their colour.
struct ArtistGlow: View {
    let tracks: [Track]

    var body: some View {
        let hue = ArtistColour.hue(of: tracks)
        LinearGradient(colors: [Color(hue: hue, saturation: 0.6, brightness: 0.45).opacity(0.55), .clear],
                       startPoint: .top, endPoint: .bottom)
    }
}

/// One dot per song, in each song's colour.
struct ArtistColourStrip: View {
    let tracks: [Track]

    var body: some View {
        let shown = Array(tracks.prefix(30))
        HStack(spacing: 4) {
            ForEach(shown) { track in
                Circle()
                    .fill(Color(hue: VisualizerPalette(seed: ArtSeed.of(track.id)).hue, saturation: 0.6, brightness: 1))
                    .frame(width: 8, height: 8)
            }
            if tracks.count > shown.count {
                Text("+\(tracks.count - shown.count)").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .accessibilityHidden(true)
    }
}

/// First heard, duel champion, cup wins, and the top songs.
struct ArtistHighlights: View {
    @EnvironmentObject private var player: PlayerController
    @ObservedObject private var duels = DuelStore.shared
    @ObservedObject private var cups = CupStore.shared
    let tracks: [Track]
    let events: [PlayEvent]

    private static func playCounts(_ events: [PlayEvent], ids: Set<UUID>) -> [UUID: Int] {
        var plays: [UUID: Int] = [:]
        for event in events where event.countsAsPlay && ids.contains(event.trackID) { plays[event.trackID, default: 0] += 1 }
        return plays
    }

    var body: some View {
        let ids = Set(tracks.map(\.id))
        let plays = Self.playCounts(events, ids: ids)
        let firstHeard = events.min(by: { $0.start < $1.start })?.start
        let top: [Track] = tracks
            .filter { (plays[$0.id] ?? 0) > 0 }
            .sorted { (plays[$0.id] ?? 0) > (plays[$1.id] ?? 0) }
            .prefix(5)
            .map { $0 }
        let champ: Track? = tracks
            .filter { duels.record($0.id).duels > 0 }
            .max { duels.record($0.id).score < duels.record($1.id).score }
        let cupWins = cups.champions.filter { ids.contains($0.trackID) }.count
        let hue = ArtistColour.hue(of: tracks)
        let accent = Color(hue: hue, saturation: 0.5, brightness: 1)

        VStack(alignment: .leading, spacing: 12) {
            if firstHeard != nil || champ != nil || cupWins > 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if let firstHeard {
                            fact("First heard", firstHeard.formatted(.dateTime.month(.abbreviated).year()), symbol: "sparkle", accent: accent)
                        }
                        if let champ {
                            fact("Duel champ", "\(champ.title) \u{00B7} \(Int(duels.record(champ.id).score))", symbol: "figure.fencing", accent: accent)
                        }
                        if cupWins > 0 {
                            fact("Wisp Cups", "\(cupWins) won", symbol: "trophy.fill", accent: accent)
                        }
                    }
                }
            }

            if !top.isEmpty {
                Text("Top Songs").font(.headline)
                VStack(spacing: 0) {
                    ForEach(Array(top.enumerated()), id: \.element.id) { index, track in
                        Button {
                            Haptics.tap()
                            player.play(top, startAt: index, shuffled: false)
                        } label: {
                            HStack(spacing: 12) {
                                Text("\(index + 1)")
                                    .font(.headline.monospacedDigit())
                                    .foregroundStyle(accent)
                                    .frame(width: 20)
                                ArtworkView(track: track, size: 40, corner: 6)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.title).lineLimit(1)
                                    Text(track.album).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Text("\(plays[track.id] ?? 0) plays")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func fact(_ title: String, _ value: String, symbol: String, accent: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption2).foregroundStyle(.secondary)
                Text(value).font(.caption.weight(.semibold)).lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
