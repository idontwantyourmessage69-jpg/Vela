import SwiftUI

/// Everything about one song: details, your listening of it, and the file.
struct SongInfoSheet: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory
    @Environment(\.dismiss) private var dismiss
    let track: Track

    var body: some View {
        let song = library.track(track.id) ?? track
        let events = history.events.filter { $0.trackID == song.id }
        let plays = events.filter(\.countsAsPlay).count
        let skips = events.filter(\.skipped).count
        let seconds = events.reduce(0) { $0 + $1.seconds }
        let lastPlayed = events.map(\.start).max()

        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        ArtworkView(track: song, size: 72, corner: 10)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(song.title).font(.headline).lineLimit(2)
                            Text(song.artist).foregroundStyle(.secondary).lineLimit(1)
                            if song.album != "Unknown Album" {
                                Text(song.album).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Your listening") {
                    row("Plays", "\(plays)")
                    row("Listening time", StatsFormat.duration(seconds))
                    row("Skipped", "\(skips) time\(skips == 1 ? "" : "s")")
                    row("Last played", lastPlayed.map(Self.relative) ?? "Never")
                    row("Liked", song.likedAt.map { Self.dateFormatter.string(from: $0) } ?? "No")
                }

                SongStorySection(events: events)

                if !song.tagList.isEmpty {
                    Section("Tags") {
                        HStack(spacing: 6) {
                            ForEach(song.tagList, id: \.self) { TagChip(tag: $0) }
                        }
                    }
                }

                Section("Details") {
                    row("Album", song.album)
                    if let number = song.trackNumber { row("Track", "\(number)") }
                    if let year = song.year { row("Year", String(year)) }
                    row("Length", TimeFormat.clock(song.duration))
                    row("Added", Self.dateFormatter.string(from: song.dateAdded))
                }

                Section {
                    if let a = song.analysis {
                        row("Tempo", a.tempoText + (a.hasSteadyBeat ? "" : " (loose beat)"))
                        row("Key", "\(MusicalKey.name(a.key)) · \(MusicalKey.camelotName(a.key))")
                        row("Energy", "\(Int((a.energy * 100).rounded()))%")
                    } else if song.analysisFailed == true {
                        Text("Vela couldn't work out this song's tempo and key.").foregroundStyle(.secondary)
                    } else if library.analysisURL(for: song) == nil {
                        Text("Tempo and key are worked out once this song has played.").foregroundStyle(.secondary)
                    } else {
                        Text("Tempo and key haven't been worked out yet.").foregroundStyle(.secondary)
                    }
                    if library.analysisURL(for: song) != nil {
                        Button(song.analysis == nil ? "Analyse Now" : "Analyse Again") { library.reanalyse([song.id]) }
                    }
                } header: {
                    Text("Sound")
                }

                Section("File") {
                    row("Source", song.isStream ? "Streams from YouTube" : song.isFromYouTube ? "Saved from YouTube" : "Your file")
                    if !song.isStream {
                        let url = library.fileURL(for: song)
                        row("Format", url.pathExtension.uppercased())
                        row("Size", Self.fileSize(url))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Name").foregroundStyle(.secondary).font(.caption)
                            Text(url.lastPathComponent).font(.footnote).textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle("Song Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(.listenAccent)
        .presentationDetents([.medium, .large])
    }

    private func row(_ label: String, _ value: String) -> some View {
        LabeledContent(label) {
            Text(value).foregroundStyle(.primary).multilineTextAlignment(.trailing)
        }
    }

    static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        return f
    }()

    static func relative(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f.localizedString(for: date, relativeTo: Date())
    }

    static func fileSize(_ url: URL) -> String {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let bytes = (attrs[.size] as? NSNumber)?.int64Value else { return "\u{2013}" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Long-press menu for an album.
struct AlbumMenu: View {
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var ui: MusicUIState
    let album: Album

    var body: some View {
        let allLiked = album.tracks.allSatisfy(\.isLiked)
        Button { player.play(album.tracks, startAt: 0, shuffled: false) } label: {
            Label("Play", systemImage: "play")
        }
        Button { player.play(album.tracks, shuffled: true) } label: {
            Label("Shuffle", systemImage: "shuffle")
        }
        Button { player.playNext(album.tracks) } label: {
            Label("Play Next", systemImage: "text.insert")
        }
        Button { player.addToQueue(album.tracks) } label: {
            Label("Add to Queue", systemImage: "text.append")
        }
        Button { ui.addToPlaylist = TrackSelection(tracks: album.tracks) } label: {
            Label("Add to Playlist…", systemImage: "music.note.list")
        }
        Button { library.toggleLike(album.tracks.map(\.id)) } label: {
            Label(allLiked ? "Unlike All" : "Like All", systemImage: allLiked ? "heart.slash" : "heart")
        }
        Button { ui.tagTracks = TrackSelection(tracks: album.tracks) } label: {
            Label("Tag Album…", systemImage: "tag")
        }
        SongColourMenu(tracks: album.tracks)
        Button { ui.editTracks = TrackSelection(tracks: album.tracks) } label: {
            Label("Edit Album Info…", systemImage: "pencil")
        }
        Button { Task { await library.fillDetails(for: album.tracks.map(\.id), onlyMissing: false) } } label: {
            Label("Look Up Details", systemImage: "wand.and.stars")
        }
    }
}
