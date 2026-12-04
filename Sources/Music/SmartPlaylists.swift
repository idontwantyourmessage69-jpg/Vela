import SwiftUI

/// Playlists Vela builds and keeps up to date from your library and listening history.
enum SmartPlaylist: String, CaseIterable, Identifiable {
    case onRepeat
    case forgottenFavourites
    case recentlyAdded
    case neverPlayed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .onRepeat: return "On Repeat"
        case .forgottenFavourites: return "Forgotten Favourites"
        case .recentlyAdded: return "Recently Added"
        case .neverPlayed: return "Never Played"
        }
    }

    var symbol: String {
        switch self {
        case .onRepeat: return "repeat"
        case .forgottenFavourites: return "clock.arrow.circlepath"
        case .recentlyAdded: return "sparkles"
        case .neverPlayed: return "questionmark.circle"
        }
    }

    var explanation: String {
        switch self {
        case .onRepeat: return "Your 25 most-played songs of the last 30 days."
        case .forgottenFavourites: return "Songs you liked or played a lot that you haven't heard in two months."
        case .recentlyAdded: return "The 50 newest songs in your library."
        case .neverPlayed: return "Songs you haven't listened to yet."
        }
    }

    func tracks(library: MusicLibrary, history: ListeningHistory) -> [Track] {
        let now = Date()
        let plays = history.events.filter(\.countsAsPlay)
        switch self {
        case .onRepeat:
            let since = now.addingTimeInterval(-30 * 86_400)
            let counts = Dictionary(grouping: plays.filter { $0.start >= since }, by: \.trackID).mapValues(\.count)
            return counts.sorted { $0.value > $1.value }
                .prefix(25)
                .compactMap { library.track($0.key) }

        case .forgottenFavourites:
            let cutoff = now.addingTimeInterval(-60 * 86_400)
            let byTrack = Dictionary(grouping: plays, by: \.trackID)
            return library.tracks.filter { track in
                let history = byTrack[track.id] ?? []
                let lastPlayed = history.map(\.start).max()
                let wasFavourite = track.isLiked || history.count >= 3
                return wasFavourite && (lastPlayed.map { $0 < cutoff } ?? track.isLiked)
                    && (track.likedAt ?? .distantPast) < cutoff
            }
            .sorted { (byTrack[$0.id]?.count ?? 0) > (byTrack[$1.id]?.count ?? 0) }

        case .recentlyAdded:
            return Array(library.tracks.sorted { $0.dateAdded > $1.dateAdded }.prefix(50))

        case .neverPlayed:
            let heard = Set(history.events.map(\.trackID))
            return library.tracks
                .filter { !heard.contains($0.id) }
                .sorted { $0.dateAdded > $1.dateAdded }
        }
    }
}

struct SmartPlaylistRow: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory
    let kind: SmartPlaylist

    var body: some View {
        let count = kind.tracks(library: library, history: history).count
        HStack(spacing: 12) {
            Image(systemName: kind.symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 54, height: 54)
                .background(
                    LinearGradient(colors: [Color.listenAccent.opacity(0.9), Color.listenAccent.opacity(0.35)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title).font(.body.weight(.semibold))
                Text("\(count) song\(count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct SmartPlaylistView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var ui: MusicUIState
    let kind: SmartPlaylist

    var body: some View {
        let tracks = kind.tracks(library: library, history: history)
        TrackListScreen(tracks: tracks) {
            VStack(spacing: 8) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(Color.listenAccent)
                Text(kind.title).font(.title2.bold())
                Text(kind.explanation)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if !tracks.isEmpty {
                    Button {
                        ui.addToPlaylist = TrackSelection(tracks: tracks)
                    } label: {
                        Label("Save as Playlist", systemImage: "plus.square.on.square")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .listRowSeparator(.hidden)

            if tracks.isEmpty {
                Text(kind == .onRepeat ? "Play some music and this fills up on its own."
                     : kind == .forgottenFavourites ? "Nothing forgotten yet."
                     : "Nothing here right now.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
            } else {
                PlayShuffleHeader(tracks: tracks)
            }
        }
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
