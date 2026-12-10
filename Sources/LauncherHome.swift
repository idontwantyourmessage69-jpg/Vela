import SwiftUI

// Launcher 2.0: the launcher as a home screen. Under Wisp: the search box, the song playing,
// a line about today, and shortcuts into all three sections. Off in the launcher's
// customise sheet ("Home Screen Extras") brings back the classic launcher.

enum LauncherHome {
    static let key = "launcherHome"
}

/// The song playing, with play / pause / skip. Tap it to open Listen.
struct LauncherNowPlaying: View {
    let onOpen: () -> Void
    @EnvironmentObject private var player: PlayerController

    var body: some View {
        if let track = player.current {
            let hue = VisualizerPalette(seed: ArtSeed.of(track.id)).hue
            let accent = Color(hue: hue, saturation: 0.5, brightness: 1)
            HStack(spacing: 12) {
                Button {
                    Haptics.tap()
                    onOpen()
                } label: {
                    HStack(spacing: 12) {
                        ArtworkView(track: track, size: 46, corner: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(player.isPlaying ? track.artist : "Paused \u{00B7} \(track.artist)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens Listen")

                Button {
                    Haptics.tap()
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                Button {
                    Haptics.tap()
                    player.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.body)
                        .frame(width: 36, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Next song")
            }
            .foregroundStyle(.white)
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(hue: hue, saturation: 0.55, brightness: 0.3).opacity(0.7))
            )
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(accent.opacity(0.35), lineWidth: 1))
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

/// One line about today: songs so far, the streak, and the Wisp Cup.
struct LauncherTodayLine: View {
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var library: MusicLibrary
    @ObservedObject private var cups = CupStore.shared

    var body: some View {
        let text = Self.text(history: history, library: library, cups: cups)
        if !text.isEmpty {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private static var cached: (key: String, text: String)?

    static func text(history: ListeningHistory, library: MusicLibrary, cups: CupStore) -> String {
        let events = history.events
        let cupLeft = cups.matchesLeft()
        let key = "\(events.count)|\(cupLeft)|\(Int(Date().timeIntervalSince1970 / 600))"
        if let cached, cached.key == key { return cached.text }

        var parts: [String] = []
        let calendar = Calendar.current
        let today = events.filter { calendar.isDateInToday($0.start) && $0.countsAsPlay }
        if let first = today.min(by: { $0.start < $1.start }) {
            let count = today.count
            parts.append("\(count) song\(count == 1 ? "" : "s") since \(first.start.formatted(date: .omitted, time: .shortened))")
        } else {
            parts.append("Nothing played yet today")
        }
        let stats = OrbStats.compute(history: history, library: library)
        if stats.streak > 1 { parts.append("\(stats.streak)-day streak") }
        if let cup = cups.cup, cup.finishedAt == nil, cupLeft > 0, let next = cups.nextMatch {
            parts.append(next.round == cup.roundCount - 1 ? "cup final waiting" : "\(cupLeft) cup match\(cupLeft == 1 ? "" : "es") left")
        }
        let text = parts.joined(separator: " \u{00B7} ")
        cached = (key, text)
        return text
    }
}

/// Shortcuts into all three sections: your most-played playlists and tags, liked songs, and Browse bookmarks.
struct LauncherShortcuts: View {
    let onAction: (LauncherAction) -> Void
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: PlayerController

    private struct Shortcut: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let color: Color
        let run: () -> Void
    }

    var body: some View {
        let items = shortcuts()
        if !items.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(items) { item in
                        Button {
                            Haptics.tap()
                            item.run()
                        } label: {
                            Label(item.title, systemImage: item.symbol)
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .foregroundStyle(item.color)
                                .background(item.color.opacity(0.15), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 24)
            }
            .padding(.horizontal, -24)
        }
    }

    private func shortcuts() -> [Shortcut] {
        var items: [Shortcut] = []
        let listen = Color.listenAccent
        if !library.tracks.isEmpty {
            items.append(Shortcut(id: "shuffle", title: "Shuffle All", symbol: "shuffle", color: listen) {
                player.play(library.tracks, shuffled: true)
            })
        }
        let liked = library.likedTracks
        if !liked.isEmpty {
            items.append(Shortcut(id: "liked", title: "Liked", symbol: "heart.fill", color: listen) {
                player.play(liked, startAt: 0, shuffled: false)
            })
        }
        for playlist in Self.topPlaylists(history: history, library: library) {
            items.append(Shortcut(id: "p" + playlist.id.uuidString, title: playlist.name, symbol: "music.note.list", color: listen) {
                player.play(library.tracks(in: playlist), startAt: 0, shuffled: false)
            })
        }
        for tag in library.allTags.prefix(2) {
            items.append(Shortcut(id: "t" + tag, title: "#\(tag)", symbol: "tag", color: listen) {
                player.play(library.tracks(tagged: tag), shuffled: true)
            })
        }
        let bookmarks = UserDefaults.standard.data(forKey: "browseBookmarks")
            .flatMap { try? JSONDecoder().decode([WebBookmark].self, from: $0) } ?? BrowseModel.starterBookmarks
        for bookmark in bookmarks.prefix(3) {
            items.append(Shortcut(id: "b" + bookmark.url.absoluteString, title: bookmark.title, symbol: "bookmark", color: .browseAccent) {
                onAction(.browse(bookmark.url.absoluteString))
            })
        }
        items.append(Shortcut(id: "yt", title: "YouTube", symbol: "play.rectangle", color: .red) {
            onAction(.watch(nil))
        })
        return items
    }

    private static var cachedPlaylists: (key: String, ids: [UUID])?

    /// The two playlists you've played the most from in the last month.
    static func topPlaylists(history: ListeningHistory, library: MusicLibrary) -> [Playlist] {
        let events = history.events
        let key = "\(events.count)|\(library.playlists.count)|\(library.playlists.map(\.trackIDs.count).reduce(0, +))"
        if let cachedPlaylists, cachedPlaylists.key == key {
            return cachedPlaylists.ids.compactMap { library.playlist($0) }
        }
        let monthAgo = Date().addingTimeInterval(-30 * 86400)
        var plays: [UUID: Int] = [:]
        for event in events where event.start > monthAgo { plays[event.trackID, default: 0] += 1 }
        let scored: [(id: UUID, score: Int)] = library.playlists.map { playlist in
            let score: Int = playlist.trackIDs.reduce(0) { $0 + (plays[$1] ?? 0) }
            return (playlist.id, score)
        }
        let ids: [UUID] = scored.filter { $0.score > 0 }.sorted { $0.score > $1.score }.prefix(2).map { $0.id }
        cachedPlaylists = (key, ids)
        return ids.compactMap { library.playlist($0) }
    }
}
