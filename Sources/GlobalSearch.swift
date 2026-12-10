import SwiftUI

/// Something the launcher asks the app to open.
enum LauncherAction {
    case listen
    /// Watch, optionally at a page (e.g. a YouTube search).
    case watch(URL?)
    /// Browse with an address or words to search for.
    case browse(String)
}

/// One search box for everything: songs, artists, albums, playlists, tags, Browse bookmarks and history,
/// plus "search YouTube" / "search the web" for whatever was typed.
struct GlobalSearchView: View {
    let onAction: (LauncherAction) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var player: PlayerController
    @State private var query = ""
    @FocusState private var focused: Bool

    private struct Site: Identifiable {
        let id: String
        let title: String
        let url: URL
        let isBookmark: Bool
    }

    var body: some View {
        NavigationStack {
            List {
                let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if q.isEmpty {
                    Section {
                        Text("Songs, artists, albums, playlists, tags, and Browse bookmarks and history.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    results(for: q)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search Vela", text: $query)
                        .focused($focused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
                .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(.bar)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
            .onAppear { focused = true }
        }
    }

    @ViewBuilder
    private func results(for q: String) -> some View {
        let songs = matchingSongs(q)
        let artists = matchingArtists(q)
        let albums = library.albums.filter { matches($0.name, q) }.prefix(5)
        let playlists = library.playlists.filter { matches($0.name, q) }.prefix(5)
        let tags = library.allTags.filter { matches($0, q) }.prefix(6)
        let sites = matchingSites(q)

        if !songs.isEmpty {
            Section("Songs") {
                ForEach(songs) { track in
                    Button {
                        Haptics.tap()
                        player.play([track])
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(track: track, size: 40, corner: 6)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title).lineLimit(1)
                                Text("\(track.artist) \u{00B7} \(track.album)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "play.fill").font(.caption).foregroundStyle(Color.listenAccent)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button { player.playNext([track]) } label: { Label("Play Next", systemImage: "text.insert") }
                        Button { player.addToQueue([track]) } label: { Label("Add to Queue", systemImage: "text.append") }
                    }
                }
            }
        }
        if !artists.isEmpty {
            Section("Artists") {
                ForEach(artists, id: \.self) { artist in
                    playRow(artist, symbol: "music.mic", detail: "Shuffle their songs") {
                        player.play(library.tracks.filter { $0.artist == artist }, shuffled: true)
                    }
                }
            }
        }
        if !albums.isEmpty {
            Section("Albums") {
                ForEach(Array(albums)) { album in
                    playRow(album.name, symbol: "square.stack", detail: album.artist) {
                        player.play(album.tracks, startAt: 0, shuffled: false)
                    }
                }
            }
        }
        if !playlists.isEmpty {
            Section("Playlists") {
                ForEach(Array(playlists)) { playlist in
                    playRow(playlist.name, symbol: "music.note.list", detail: "\(playlist.trackIDs.count) songs") {
                        player.play(library.tracks(in: playlist), startAt: 0, shuffled: false)
                    }
                }
            }
        }
        if !tags.isEmpty {
            Section("Tags") {
                ForEach(Array(tags), id: \.self) { tag in
                    playRow("#\(tag)", symbol: "tag", detail: "\(library.tracks(tagged: tag).count) songs, shuffled") {
                        player.play(library.tracks(tagged: tag), shuffled: true)
                    }
                }
            }
        }
        if !sites.isEmpty {
            Section("Browse") {
                ForEach(sites) { site in
                    Button {
                        Haptics.tap()
                        dismiss()
                        onAction(.browse(site.url.absoluteString))
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: site.isBookmark ? "bookmark.fill" : "clock")
                                .foregroundStyle(Color.browseAccent)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(site.title.isEmpty ? (site.url.host ?? site.url.absoluteString) : site.title).lineLimit(1)
                                Text(site.url.host ?? site.url.absoluteString)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        Section("Elsewhere") {
            Button {
                Haptics.tap()
                dismiss()
                onAction(.watch(YouTubeAudio.searchURL(q)))
            } label: {
                Label("Search YouTube in Watch for \u{201C}\(q)\u{201D}", systemImage: "play.rectangle")
            }
            Button {
                Haptics.tap()
                dismiss()
                onAction(.browse(q))
            } label: {
                Label("Search the web in Browse for \u{201C}\(q)\u{201D}", systemImage: "globe")
            }
        }
    }

    private func playRow(_ title: String, symbol: String, detail: String, play: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            play()
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .foregroundStyle(Color.listenAccent)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).lineLimit(1)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "play.fill").font(.caption).foregroundStyle(Color.listenAccent)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: Matching

    private func matches(_ text: String, _ q: String) -> Bool {
        text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    private func matchingSongs(_ q: String) -> [Track] {
        // Title matches first, then artist / album matches.
        let byTitle = library.tracks.filter { matches($0.title, q) }
        let titleIDs = Set(byTitle.map(\.id))
        let others = library.tracks.filter { !titleIDs.contains($0.id) && (matches($0.artist, q) || matches($0.album, q)) }
        return Array((byTitle + others).prefix(12))
    }

    private func matchingArtists(_ q: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for track in library.tracks where matches(track.artist, q) && !seen.contains(track.artist) {
            seen.insert(track.artist)
            result.append(track.artist)
            if result.count == 5 { break }
        }
        return result
    }

    /// Bookmarks and recent pages, read the same way Browse saves them.
    private func matchingSites(_ q: String) -> [Site] {
        let defaults = UserDefaults.standard
        let bookmarks = defaults.data(forKey: "browseBookmarks").flatMap { try? JSONDecoder().decode([WebBookmark].self, from: $0) }
            ?? BrowseModel.starterBookmarks
        let visits = defaults.data(forKey: "browseHistory").flatMap { try? JSONDecoder().decode([WebVisit].self, from: $0) } ?? []
        var seen = Set<String>()
        var result: [Site] = []
        for b in bookmarks where matches(b.title, q) || matches(b.url.absoluteString, q) {
            guard seen.insert(b.url.absoluteString).inserted else { continue }
            result.append(Site(id: "b" + b.url.absoluteString, title: b.title, url: b.url, isBookmark: true))
        }
        for v in visits.sorted(by: { $0.date > $1.date }) where matches(v.title, q) || matches(v.url.absoluteString, q) {
            guard seen.insert(v.url.absoluteString).inserted else { continue }
            result.append(Site(id: "h" + v.url.absoluteString, title: v.title, url: v.url, isBookmark: false))
            if result.count >= 8 { break }
        }
        return result
    }
}
