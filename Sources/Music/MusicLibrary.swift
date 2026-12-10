import SwiftUI
import UIKit

/// Owns the audio files and playlists.
///
/// Files live in the app's Documents folder (visible in the Files app as
/// "On My iPhone › Vela"), so music can be added either through the in-app
/// importer or by dropping files there. The index (tags, playlists) is kept in
/// Application Support, out of the user's sight.
final class MusicLibrary: ObservableObject {
    @Published private(set) var tracks: [Track] = [] {
        didSet {
            byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            albumsCache = nil
            SongHues.rebuild(from: tracks)
        }
    }
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var isScanning = false

    static let audioExtensions: Set<String> = ["mp3", "m4a", "m4b", "aac", "wav", "aif", "aiff", "aifc", "caf", "flac", "alac"]

    let documents: URL
    let musicFolder: URL
    let artworkFolder: URL
    private let indexFile: URL
    private let artworkCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 40
        return cache
    }()
    /// Small covers for lists, decoded from little files instead of full-size art.
    private let thumbnailCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 600
        return cache
    }()
    let thumbnailFolder: URL
    private var rescanRequested = false
    private var fillingColours = false
    private var byID: [UUID: Track] = [:]
    /// Albums are grouped once per change to the library, not on every screen redraw.
    private var albumsCache: [Album]?
    private var saveWork: DispatchWorkItem?
    private static let saveQueue = DispatchQueue(label: "vela.library.save", qos: .utility)

    init() {
        let fm = FileManager.default
        documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        musicFolder = documents.appendingPathComponent("Music", isDirectory: true)
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vela", isDirectory: true)
        artworkFolder = support.appendingPathComponent("Artwork", isDirectory: true)
        indexFile = support.appendingPathComponent("library.json")
        thumbnailFolder = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ArtThumbs", isDirectory: true)
        try? fm.createDirectory(at: thumbnailFolder, withIntermediateDirectories: true)
        for dir in [musicFolder, artworkFolder] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        load()
    }

    // MARK: - Lookups

    func fileURL(for track: Track) -> URL {
        documents.appendingPathComponent(track.fileName)
    }

    func artwork(for track: Track) -> UIImage? {
        guard track.hasArtwork else { return nil }
        let key = track.id.uuidString as NSString
        if let cached = artworkCache.object(forKey: key) { return cached }
        guard let image = UIImage(contentsOfFile: artworkURL(track.id).path) else { return nil }
        artworkCache.setObject(image, forKey: key)
        return image
    }

    /// The cover at list size (up to 200 px), kept as a small file in Caches so long lists scroll
    /// without decoding full-size covers. Rebuilt whenever the cover is newer than its thumbnail.
    func thumbnail(for track: Track) -> UIImage? {
        guard track.hasArtwork else { return nil }
        let key = track.id.uuidString as NSString
        if let cached = thumbnailCache.object(forKey: key) { return cached }
        let full = artworkURL(track.id)
        let small = thumbnailFolder.appendingPathComponent("\(track.id.uuidString).jpg")
        let fm = FileManager.default
        let fullDate = (try? fm.attributesOfItem(atPath: full.path)[.modificationDate]) as? Date
        let smallDate = (try? fm.attributesOfItem(atPath: small.path)[.modificationDate]) as? Date
        if let smallDate, let fullDate, smallDate >= fullDate, let image = UIImage(contentsOfFile: small.path) {
            thumbnailCache.setObject(image, forKey: key)
            return image
        }
        guard fullDate != nil, let made = ArtColour.downsample(full, maxPixels: 200) else { return artwork(for: track) }
        let image = UIImage(cgImage: made)
        if let data = image.jpegData(compressionQuality: 0.8) { try? data.write(to: small, options: .atomic) }
        thumbnailCache.setObject(image, forKey: key)
        return image
    }

    /// A cover changed or went away: drop it from memory (thumbnails notice by date).
    private func forgetArtwork(_ id: UUID) {
        artworkCache.removeObject(forKey: id.uuidString as NSString)
        thumbnailCache.removeObject(forKey: id.uuidString as NSString)
    }

    var albums: [Album] {
        if let albumsCache { return albumsCache }
        let built = buildAlbums()
        albumsCache = built
        return built
    }

    private func buildAlbums() -> [Album] {
        let named = tracks.filter { $0.album != "Unknown Album" }
        let groups = Dictionary(grouping: named) { $0.albumKey }
        return groups.map { key, items in
            let sorted = items.sorted {
                ($0.trackNumber ?? Int.max, $0.title) < ($1.trackNumber ?? Int.max, $1.title)
            }
            return Album(id: key, name: sorted[0].album, artist: sorted[0].artist, tracks: sorted)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func playlist(_ id: UUID) -> Playlist? {
        playlists.first { $0.id == id }
    }

    func tracks(in playlist: Playlist) -> [Track] {
        playlist.trackIDs.compactMap { byID[$0] }
    }

    /// The library's current copy of a track (picks up edits and likes made after it was queued).
    func track(_ id: UUID) -> Track? {
        byID[id]
    }

    var likedTracks: [Track] {
        tracks.filter(\.isLiked).sorted { ($0.likedAt ?? .distantPast) > ($1.likedAt ?? .distantPast) }
    }

    // MARK: - Files moved in Vela's file manager

    /// A file or folder inside Documents was renamed: point its songs at the new path, so they keep
    /// their likes, tags, colours and play history instead of being re-added as new songs.
    @MainActor func pathRenamed(from old: String, to new: String) {
        var copy = tracks
        var changed = false
        for i in copy.indices {
            let name = copy[i].fileName
            if name == old {
                copy[i].fileName = new
                changed = true
            } else if name.hasPrefix(old + "/") {
                copy[i].fileName = new + name.dropFirst(old.count)
                changed = true
            }
        }
        guard changed else { return }
        tracks = copy
        save()
    }

    // MARK: - Editing and likes

    func update(_ ids: Set<UUID>, with edits: TrackEdits) {
        for i in tracks.indices where ids.contains(tracks[i].id) {
            if let title = edits.title.nonEmpty { tracks[i].title = title }
            if let artist = edits.artist.nonEmpty { tracks[i].artist = artist }
            if let album = edits.album.nonEmpty { tracks[i].album = album }
            if edits.setTrackNumber { tracks[i].trackNumber = edits.trackNumber }
            if edits.setYear { tracks[i].year = edits.year }
        }
        save()
    }

    /// Likes all of them, or unlikes all of them if every one is already liked.
    func toggleLike(_ ids: [UUID]) {
        let targets = Set(ids)
        let allLiked = tracks.filter { targets.contains($0.id) }.allSatisfy(\.isLiked)
        let now = Date()
        for i in tracks.indices where targets.contains(tracks[i].id) {
            tracks[i].likedAt = allLiked ? nil : (tracks[i].likedAt ?? now)
        }
        save()
    }

    /// Adds a tag to these songs, or takes it off them.
    func setTag(_ tag: String, on ids: Set<UUID>, _ on: Bool) {
        for i in tracks.indices where ids.contains(tracks[i].id) {
            var list = tracks[i].tags ?? []
            if on {
                if !list.contains(tag) { list.append(tag) }
            } else {
                list.removeAll { $0 == tag }
            }
            tracks[i].tags = list.isEmpty ? nil : list
        }
        save()
    }

    /// Picks a colour for these songs (nil goes back to automatic).
    @MainActor func setCustomHue(_ hue: Double?, on ids: Set<UUID>) {
        var copy = tracks
        for i in copy.indices where ids.contains(copy[i].id) { copy[i].customHue = hue }
        tracks = copy
        save()
        if let current = AppServices.player.current, ids.contains(current.id) {
            MoodTheme.hue = VisualizerPalette(seed: ArtSeed.of(current.id)).hue
        }
    }

    /// Works out the cover colour of songs that don't have one yet (once per cover).
    @MainActor
    func fillArtColours() async {
        guard !fillingColours, !PowerState.shared.isLow else { return }
        let todo = tracks.filter { $0.hasArtwork && $0.artHue == nil }.map(\.id)
        guard !todo.isEmpty else { return }
        fillingColours = true
        let folder = artworkFolder
        let found: [UUID: Double] = await Task.detached(priority: .utility) {
            var result: [UUID: Double] = [:]
            for id in todo {
                autoreleasepool {
                    let url = folder.appendingPathComponent("\(id.uuidString).jpg")
                    guard let image = ArtColour.thumbnail(url) else { return }
                    result[id] = ArtColour.hue(of: image)
                }
            }
            return result
        }.value
        var copy = tracks
        for i in copy.indices {
            if let hue = found[copy[i].id] { copy[i].artHue = hue }
        }
        tracks = copy
        fillingColours = false
        save()
        if let current = AppServices.player.current, found[current.id] != nil {
            MoodTheme.hue = VisualizerPalette(seed: ArtSeed.of(current.id)).hue
        }
    }

    /// Renames a tag on every song (nil deletes it).
    func renameTag(_ tag: String, to newName: String?) {
        for i in tracks.indices where tracks[i].tags?.contains(tag) == true {
            var list = tracks[i].tags ?? []
            list.removeAll { $0 == tag }
            if let newName, !list.contains(newName) { list.append(newName) }
            tracks[i].tags = list.isEmpty ? nil : list
        }
        save()
    }

    // MARK: - Scanning and importing

    /// Syncs the index with what's on disk: adds new files, drops missing ones.
    @MainActor
    func refresh() async {
        if isScanning {
            rescanRequested = true
            return
        }
        isScanning = true
        repeat {
            rescanRequested = false
            await scanOnce()
        } while rescanRequested
        isScanning = false
        await fillArtColours()
    }

    @MainActor
    private func scanOnce() async {
        // Walking the folders can take a while with thousands of files: keep it off the main thread.
        let documents = self.documents
        let found = await Task.detached(priority: .userInitiated) { Self.scanAudioFiles(in: documents) }.value
        let foundSet = Set(found)

        let missing = tracks.filter { !$0.isStream && !foundSet.contains($0.fileName) }
        if !missing.isEmpty { removeEntries(Set(missing.map(\.id))) }

        let known = Set(tracks.map(\.fileName))
        var added: [Track] = []
        var pending: [Track] = []
        for relativePath in found where !known.contains(relativePath) {
            let track = await makeTrack(relativePath: relativePath)
            pending.append(track)
            added.append(track)
            // New songs appear in batches rather than one screen update per file.
            if pending.count >= 50 {
                tracks.append(contentsOf: pending)
                pending.removeAll()
            }
        }
        if !pending.isEmpty { tracks.append(contentsOf: pending) }
        if !missing.isEmpty || !added.isEmpty { save() }

        // Tempo / key / energy for new songs, in the background.
        startAnalysis()

        // Songs saved from YouTube usually lack album details: look them up in the background.
        let autoDetails = UserDefaults.standard.object(forKey: "autoDetails") as? Bool ?? true
        let needDetails = added.filter { $0.isFromYouTube && $0.album == "Unknown Album" }.map(\.id)
        if autoDetails && !needDetails.isEmpty {
            Task { await self.fillDetails(for: needDetails, onlyMissing: true) }
        }
    }

    // MARK: - Song details lookup

    /// Progress of a details lookup in progress (for the Settings screen).
    @Published private(set) var detailsProgress: (done: Int, total: Int)?

    /// Looks songs up in Apple's catalogue and fills in title, artist, album, track number, year and
    /// cover art. `onlyMissing` skips songs that already have an album or were already checked.
    /// Returns how many songs were updated.
    @MainActor
    @discardableResult
    func fillDetails(for ids: [UUID], onlyMissing: Bool) async -> Int {
        guard detailsProgress == nil else { return 0 }
        var updated = 0
        detailsProgress = (0, ids.count)
        for (n, id) in ids.enumerated() {
            detailsProgress = (n, ids.count)
            guard let track = byID[id] else { continue }
            if onlyMissing && (track.detailsChecked == true || track.album != "Unknown Album") { continue }

            if let match = await MetadataLookup.find(title: track.title, artist: track.artist, duration: track.duration),
               let i = tracks.firstIndex(where: { $0.id == id }) {
                tracks[i].title = match.title
                tracks[i].artist = match.artist
                tracks[i].album = match.album
                tracks[i].trackNumber = match.trackNumber
                tracks[i].year = match.year
                if let art = match.artworkURL,
                   let data = try? await URLSession.shared.data(from: art).0,
                   let jpeg = MetadataReader.thumbnail(from: data),
                   (try? jpeg.write(to: artworkURL(id), options: .atomic)) != nil,
                   let j = tracks.firstIndex(where: { $0.id == id }) {
                    tracks[j].hasArtwork = true
                    tracks[j].artHue = nil
                    forgetArtwork(id)
                }
                updated += 1
            }
            if let i = tracks.firstIndex(where: { $0.id == id }) { tracks[i].detailsChecked = true }
        }
        detailsProgress = nil
        save()
        return updated
    }

    // MARK: - Clean up

    /// Songs that look like the same recording saved more than once: same title and artist
    /// (ignoring case, brackets and "feat."), similar length; or the same YouTube video.
    var duplicateGroups: [[Track]] {
        var groups: [[Track]] = []
        let byName = Dictionary(grouping: tracks) {
            MetadataLookup.normalize($0.title) + "|" + MetadataLookup.normalize($0.artist)
        }
        for (_, group) in byName where group.count > 1 {
            // Split by length so a live version and the studio version aren't lumped together.
            var remaining = group.sorted { $0.duration < $1.duration }
            while let first = remaining.first {
                let match = remaining.filter { abs($0.duration - first.duration) <= 4 || $0.duration == 0 || first.duration == 0 }
                if match.count > 1 { groups.append(match.sorted { $0.dateAdded < $1.dateAdded }) }
                remaining.removeAll { candidate in match.contains { $0.id == candidate.id } }
            }
        }
        // Same YouTube video saved twice under different names.
        let byVideo = Dictionary(grouping: tracks.compactMap { track -> (String, Track)? in
            if let id = track.remoteVideoID { return (id, track) }
            let stem = ((track.fileName as NSString).lastPathComponent as NSString).deletingPathExtension
            return Self.parseShortcutName(stem).map { ($0.videoID, track) }
        }, by: { $0.0 })
        for (_, pairs) in byVideo where pairs.count > 1 {
            let group = pairs.map { $0.1 }
            let alreadyListed = groups.contains { existing in group.allSatisfy { t in existing.contains { $0.id == t.id } } }
            if !alreadyListed { groups.append(group.sorted { $0.dateAdded < $1.dateAdded }) }
        }
        return groups.sorted { $0[0].title.localizedCaseInsensitiveCompare($1[0].title) == .orderedAscending }
    }

    /// Keeps one copy: the others' likes and playlist places move to it, then they're deleted.
    func mergeDuplicates(keep keptID: UUID, remove ids: Set<UUID>) {
        let removedIDs = ids.subtracting([keptID])
        guard !removedIDs.isEmpty, let keepIndex = tracks.firstIndex(where: { $0.id == keptID }) else { return }
        if tracks.contains(where: { removedIDs.contains($0.id) && $0.isLiked }), tracks[keepIndex].likedAt == nil {
            tracks[keepIndex].likedAt = tracks.filter { removedIDs.contains($0.id) }.compactMap(\.likedAt).min()
        }
        for i in playlists.indices {
            playlists[i].trackIDs = playlists[i].trackIDs.map { removedIDs.contains($0) ? keptID : $0 }
        }
        delete(removedIDs)
    }

    /// Stores a song's measured volume-levelling gain.
    func setLevelGain(_ db: Double, for id: UUID) {
        guard let i = tracks.firstIndex(where: { $0.id == id }) else { return }
        tracks[i].levelGainDB = db
        save()
    }

    /// Downloads cover art and makes it the song's artwork.
    @MainActor
    func setArtwork(from url: URL, for id: UUID) async {
        guard let data = try? await URLSession.shared.data(from: url).0,
              let jpeg = MetadataReader.thumbnail(from: data),
              (try? jpeg.write(to: artworkURL(id), options: .atomic)) != nil,
              let i = tracks.firstIndex(where: { $0.id == id }) else { return }
        forgetArtwork(id)
        tracks[i].hasArtwork = true
        tracks[i].artHue = nil
        save()
        await fillArtColours()
    }

    /// One song's best match, without changing anything (for Edit Info's "Look Up" button).
    func lookUpDetails(for track: Track) async -> MetadataLookup.Match? {
        await MetadataLookup.find(title: track.title, artist: track.artist, duration: track.duration)
    }

    /// Copies picked files into Documents/Music, then rescans.
    @MainActor
    @discardableResult
    func importFiles(_ urls: [URL]) async -> Int {
        let fm = FileManager.default
        let base = documents.resolvingSymlinksInPath().path
        var added = 0

        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }

            let path = url.resolvingSymlinksInPath().path
            if path.hasPrefix(base + "/") {
                // Already ours. Files shared via "Open in" land in Documents/Inbox: tidy them into Music.
                if path.contains("/Inbox/") {
                    if (try? fm.moveItem(at: url, to: uniqueDestination(for: url.lastPathComponent))) != nil { added += 1 }
                }
                continue
            }
            if (try? fm.copyItem(at: url, to: uniqueDestination(for: url.lastPathComponent))) != nil { added += 1 }
        }

        await refresh()
        return added
    }

    @MainActor
    private func makeTrack(relativePath: String) async -> Track {
        let url = documents.appendingPathComponent(relativePath)
        let meta = await MetadataReader.read(url)
        let id = UUID()

        var hasArtwork = false
        if let art = meta.artwork, let jpeg = MetadataReader.thumbnail(from: art) {
            hasArtwork = (try? jpeg.write(to: artworkURL(id), options: .atomic)) != nil
        }

        let stem = url.deletingPathExtension().lastPathComponent
        var guess = Self.guessFromFileName(stem)
        // Saved by the "Save to Vela" shortcut: "Channel ~~ Video title [videoID]".
        if let saved = Self.parseShortcutName(stem) {
            let song = YouTubeAudio.songInfo(title: saved.title, channel: saved.channel)
            guess = (artist: Optional(song.artist), title: song.title)
            if !hasArtwork { hasArtwork = await saveThumbnail(videoID: saved.videoID, as: id) }
        }
        return Track(
            id: id,
            fileName: relativePath,
            title: meta.title.nonEmpty ?? guess.title,
            artist: meta.artist.nonEmpty ?? guess.artist ?? "Unknown Artist",
            album: meta.album.nonEmpty ?? "Unknown Album",
            trackNumber: meta.trackNumber,
            duration: meta.duration,
            hasArtwork: hasArtwork,
            dateAdded: Date()
        )
    }

    /// Adds a YouTube video as a streamed song (or returns the one already linked).
    /// Uses the video thumbnail as its cover art.
    @MainActor
    func addStream(_ info: YouTubeAudio.Info) async -> Track {
        if let existing = tracks.first(where: { $0.remoteVideoID == info.videoID }) { return existing }

        let id = UUID()
        var hasArtwork = false
        if let thumbURL = URL(string: "https://i.ytimg.com/vi/\(info.videoID)/hqdefault.jpg"),
           let data = try? await URLSession.shared.data(from: thumbURL).0,
           let jpeg = MetadataReader.thumbnail(from: Self.squareCrop(data) ?? data) {
            hasArtwork = (try? jpeg.write(to: artworkURL(id), options: .atomic)) != nil
        }

        let song = YouTubeAudio.songInfo(title: info.title, channel: info.author)
        let track = Track(
            id: id,
            fileName: "",
            title: song.title,
            artist: song.artist,
            album: "Unknown Album",
            trackNumber: nil,
            duration: info.duration,
            hasArtwork: hasArtwork,
            dateAdded: Date(),
            likedAt: nil,
            remoteVideoID: info.videoID
        )
        tracks.append(track)
        save()
        return track
    }

    /// Saves audio from YouTube as a real song file (Files › On My iPhone › Vela › Music).
    /// If the video was already linked as a streamed song, that entry becomes the saved song
    /// (keeping its likes, playlists and edits).
    @MainActor
    func addDownloaded(_ audio: Data, videoID: String, title: String, channel: String, duration: Double) async throws -> Track {
        let song = YouTubeAudio.songInfo(title: title, channel: channel)
        let safeName = "\(song.artist) - \(song.title)"
            .components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        let destination = uniqueDestination(for: String(safeName.prefix(120)) + ".m4a")
        try audio.write(to: destination, options: .atomic)
        let relative = "Music/" + destination.lastPathComponent

        // Real length from the file beats the page's estimate.
        let measured = await MetadataReader.read(destination).duration

        if let i = tracks.firstIndex(where: { $0.remoteVideoID == videoID }) {
            tracks[i].fileName = relative
            tracks[i].remoteVideoID = nil
            if measured > 0 { tracks[i].duration = measured }
            save()
            return tracks[i]
        }

        let id = UUID()
        let hasArtwork = await saveThumbnail(videoID: videoID, as: id)
        let track = Track(
            id: id,
            fileName: relative,
            title: song.title,
            artist: song.artist,
            album: "Unknown Album",
            trackNumber: nil,
            duration: measured > 0 ? measured : duration,
            hasArtwork: hasArtwork,
            dateAdded: Date(),
            likedAt: nil,
            remoteVideoID: nil
        )
        tracks.append(track)
        save()
        return track
    }

    private func saveThumbnail(videoID: String, as id: UUID) async -> Bool {
        guard let thumbURL = URL(string: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg"),
              let data = try? await URLSession.shared.data(from: thumbURL).0,
              let jpeg = MetadataReader.thumbnail(from: Self.squareCrop(data) ?? data) else { return false }
        return (try? jpeg.write(to: artworkURL(id), options: .atomic)) != nil
    }

    /// YouTube thumbnails are 4:3 with black bars; crop the middle square for cover art.
    private static func squareCrop(_ data: Data) -> Data? {
        guard let image = UIImage(data: data), let cg = image.cgImage else { return nil }
        let side = min(cg.width, cg.height * 3 / 4)
        let rect = CGRect(x: (cg.width - side) / 2, y: (cg.height - side) / 2, width: side, height: side)
        guard let cropped = cg.cropping(to: rect) else { return nil }
        return UIImage(cgImage: cropped).jpegData(compressionQuality: 0.9)
    }

    /// Reads the file name the "Save to Vela" shortcut gives songs: "Channel ~~ Video title [videoID]".
    static func parseShortcutName(_ name: String) -> (channel: String, title: String, videoID: String)? {
        guard let regex = try? NSRegularExpression(pattern: #"^(.*?) ~~ (.*) \[([A-Za-z0-9_-]{11})\]$"#),
              let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
              match.numberOfRanges == 4,
              let channel = Range(match.range(at: 1), in: name),
              let title = Range(match.range(at: 2), in: name),
              let videoID = Range(match.range(at: 3), in: name) else { return nil }
        return (String(name[channel]), String(name[title]), String(name[videoID]))
    }

    /// "Artist - Title.mp3" is the common untagged naming, so use it when tags are missing.
    static func guessFromFileName(_ name: String) -> (artist: String?, title: String) {
        let parts = name.components(separatedBy: " - ")
        guard parts.count >= 2 else { return (nil, name) }
        let artist = parts[0].trimmingCharacters(in: .whitespaces)
        let title = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
        return (artist.isEmpty ? nil : artist, title.isEmpty ? name : title)
    }

    private static func scanAudioFiles(in documents: URL) -> [String] {
        let base = documents.resolvingSymlinksInPath().path
        // The enumerator may hand back /var/... or /private/var/...: accept either without
        // resolving every file (that's the slow part with big libraries).
        let plain = documents.standardizedFileURL.path
        let prefixes = Array(Set([base + "/", plain + "/", "/private" + plain + "/"]))
        guard let enumerator = FileManager.default.enumerator(
            at: documents,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var result: [String] = []
        while let url = enumerator.nextObject() as? URL {
            guard audioExtensions.contains(url.pathExtension.lowercased()) else { continue }
            var path = url.path
            var prefix = prefixes.first { path.hasPrefix($0) }
            if prefix == nil {
                path = url.resolvingSymlinksInPath().path
                prefix = path.hasPrefix(base + "/") ? base + "/" : nil
            }
            guard let prefix else { continue }
            result.append(String(path.dropFirst(prefix.count)))
        }
        return result.sorted()
    }

    private func uniqueDestination(for name: String) -> URL {
        let fm = FileManager.default
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var destination = musicFolder.appendingPathComponent(name)
        var n = 2
        while fm.fileExists(atPath: destination.path) {
            destination = musicFolder.appendingPathComponent("\(stem) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
            n += 1
        }
        return destination
    }

    // MARK: - Deleting

    /// Deletes the audio files themselves, not just the index entries.
    func delete(_ ids: Set<UUID>) {
        for track in tracks where ids.contains(track.id) && !track.isStream {
            try? FileManager.default.removeItem(at: fileURL(for: track))
        }
        removeEntries(ids)
        save()
    }

    private func removeEntries(_ ids: Set<UUID>) {
        for id in ids {
            try? FileManager.default.removeItem(at: artworkURL(id))
            forgetArtwork(id)
        }
        tracks.removeAll { ids.contains($0.id) }
        for i in playlists.indices {
            playlists[i].trackIDs.removeAll { ids.contains($0) }
        }
    }

    // MARK: - Playlists

    @discardableResult
    func createPlaylist(named name: String, with trackIDs: [UUID] = []) -> Playlist {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let playlist = Playlist(id: UUID(), name: clean.isEmpty ? "New Playlist" : clean, trackIDs: trackIDs, created: Date())
        playlists.append(playlist)
        save()
        return playlist
    }

    func renamePlaylist(_ id: UUID, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].name = clean
        save()
    }

    func deletePlaylist(_ id: UUID) {
        playlists.removeAll { $0.id == id }
        save()
    }

    func deletePlaylists(at offsets: IndexSet) {
        playlists.remove(atOffsets: offsets)
        save()
    }

    func add(_ trackIDs: [UUID], to playlistID: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[i].trackIDs.append(contentsOf: trackIDs)
        save()
    }

    func removeFromPlaylist(_ playlistID: UUID, at offsets: IndexSet) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[i].trackIDs.remove(atOffsets: offsets)
        save()
    }

    func moveToEdge(_ playlistID: UUID, offsets: IndexSet, top: Bool) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        let count = playlists[i].trackIDs.count
        playlists[i].trackIDs.move(fromOffsets: offsets, toOffset: top ? 0 : count)
        save()
    }

    func movePlaylistItems(_ playlistID: UUID, from source: IndexSet, to destination: Int) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[i].trackIDs.move(fromOffsets: source, toOffset: destination)
        save()
    }

    // MARK: - Persistence

    private struct Index: Codable {
        var tracks: [Track]
        var playlists: [Playlist]
    }

    private func artworkURL(_ id: UUID) -> URL {
        artworkFolder.appendingPathComponent("\(id.uuidString).jpg")
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexFile),
              let index = try? JSONDecoder().decode(Index.self, from: data) else { return }
        tracks = index.tracks
        playlists = index.playlists
    }

    /// Saves shortly after the last change, encoding off the main thread, so a burst of edits
    /// (or background analysis of a big library) doesn't write the whole index every time.
    private func save() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.write(wait: false) }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// Writes any pending changes now (when the app goes to the background).
    func flush() {
        guard let work = saveWork else { return }
        work.cancel()
        saveWork = nil
        write(wait: true)
    }

    private func write(wait: Bool) {
        saveWork = nil
        let index = Index(tracks: tracks, playlists: playlists)
        let file = indexFile
        let job = {
            if let data = try? JSONEncoder().encode(index) {
                try? data.write(to: file, options: .atomic)
            }
        }
        if wait { Self.saveQueue.sync(execute: job) } else { Self.saveQueue.async(execute: job) }
    }

    // MARK: - Backup and restore

    /// Everything the index holds, for a backup.
    var snapshot: (tracks: [Track], playlists: [Playlist]) { (tracks, playlists) }

    func artworkData(_ id: UUID) -> Data? {
        try? Data(contentsOf: artworkURL(id))
    }

    /// Replaces the index with a backup's. Songs whose files aren't on this phone drop out at the next scan.
    @MainActor
    func restore(tracks restored: [Track], playlists restoredPlaylists: [Playlist], artwork: [UUID: Data]) async {
        for (id, data) in artwork {
            try? data.write(to: artworkURL(id), options: .atomic)
        }
        artworkCache.removeAllObjects()
        thumbnailCache.removeAllObjects()
        try? FileManager.default.removeItem(at: thumbnailFolder)
        try? FileManager.default.createDirectory(at: thumbnailFolder, withIntermediateDirectories: true)
        tracks = restored
        playlists = restoredPlaylists
        write(wait: true)
        await refresh()
    }

    /// Empties the list-cover cache (it fills again as you scroll).
    func clearThumbnails() {
        thumbnailCache.removeAllObjects()
        try? FileManager.default.removeItem(at: thumbnailFolder)
        try? FileManager.default.createDirectory(at: thumbnailFolder, withIntermediateDirectories: true)
    }

    /// Deletes cover art left behind by songs that are gone. Returns the bytes freed.
    @discardableResult
    func removeUnusedArtwork() -> Int64 {
        let known = Set(tracks.map { $0.id.uuidString })
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: artworkFolder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var freed: Int64 = 0
        for file in files where !known.contains(file.deletingPathExtension().lastPathComponent) {
            freed += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            try? fm.removeItem(at: file)
        }
        return freed
    }

    // MARK: - Song analysis (tempo, key, energy)

    /// Progress while songs are being listened to in the background.
    @Published private(set) var analysisProgress: (done: Int, total: Int)?
    private var analysisTask: Task<Void, Never>?
    /// Songs to do before the rest (the one playing).
    private var analysisFirst: [UUID] = []

    static var analysisEnabled: Bool { UserDefaults.standard.object(forKey: "analyzeSongs") as? Bool ?? true }

    /// The file to listen to: the song itself, or a streamed song's cached copy.
    func analysisURL(for track: Track) -> URL? {
        if let videoID = track.remoteVideoID {
            let file = StreamCache.file(for: videoID)
            return FileManager.default.fileExists(atPath: file.path) ? file : nil
        }
        return fileURL(for: track)
    }

    var pendingAnalysis: [Track] {
        tracks.filter { $0.analysis == nil && $0.analysisFailed != true && analysisURL(for: $0) != nil }
    }

    /// Analyses this song next (works even in Low Power Mode, for the song playing).
    func analyseSoon(_ id: UUID) {
        guard Self.analysisEnabled, byID[id]?.analysis == nil else { return }
        analysisFirst.removeAll { $0 == id }
        analysisFirst.insert(id, at: 0)
        startAnalysis()
    }

    /// Forgets a song's analysis and listens again.
    func reanalyse(_ ids: [UUID]) {
        for i in tracks.indices where ids.contains(tracks[i].id) {
            tracks[i].analysis = nil
            tracks[i].analysisFailed = nil
        }
        analysisFirst.insert(contentsOf: ids, at: 0)
        save()
        startAnalysis(force: true)
    }

    func startAnalysis(force: Bool = false) {
        guard analysisTask == nil, Self.analysisEnabled || force else { return }
        analysisTask = Task { @MainActor [weak self] in
            await self?.runAnalysis(force: force)
            self?.analysisTask = nil
            self?.analysisProgress = nil
        }
    }

    func stopAnalysis() {
        analysisTask?.cancel()
    }

    @MainActor
    private func runAnalysis(force: Bool) async {
        var done = 0
        while !Task.isCancelled {
            let pending = pendingAnalysis
            guard !pending.isEmpty else { break }
            var next: Track?
            while next == nil, let id = analysisFirst.first {
                analysisFirst.removeFirst()
                next = pending.first { $0.id == id }
            }
            // Low Power Mode: only the song you're playing; the rest waits.
            if next == nil, force || !ProcessInfo.processInfo.isLowPowerModeEnabled { next = pending.first }
            guard let track = next, let url = analysisURL(for: track) else { break }
            analysisProgress = (done, done + pending.count)
            let result = await Task.detached(priority: .utility) { await AudioAnalyzer.analyze(url) }.value
            if let i = tracks.firstIndex(where: { $0.id == track.id }) {
                if let result {
                    tracks[i].analysis = result
                } else {
                    tracks[i].analysisFailed = true
                    Diagnostics.log("Couldn't analyse \u{201C}\(track.title)\u{201D}", area: "Analysis")
                }
                save()
            }
            done += 1
        }
    }
}
