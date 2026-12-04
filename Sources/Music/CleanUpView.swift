import SwiftUI

/// Library Clean Up: duplicates, songs missing details, and very short files.
struct CleanUpView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var player: PlayerController
    @State private var pendingKeep: (keep: Track, group: [Track])?
    @State private var lookupResult: String?
    @State private var editTarget: TrackSelection?
    @State private var deleteTarget: Track?

    var body: some View {
        let duplicates = library.duplicateGroups
        let untagged = library.tracks.filter { $0.album == "Unknown Album" || $0.artist == "Unknown Artist" }
        let short = library.tracks.filter { !$0.isStream && $0.duration < 30 }
        let plays = Dictionary(grouping: history.events.filter(\.countsAsPlay), by: \.trackID).mapValues(\.count)

        List {
            // Duplicates
            Section {
                if duplicates.isEmpty {
                    Label("No duplicates found", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(duplicates.enumerated()), id: \.offset) { _, group in
                    VStack(alignment: .leading, spacing: 10) {
                        Text("\(group[0].title) \u{2014} \(group[0].artist)")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        ForEach(group) { copy in
                            HStack(alignment: .center, spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(copySummary(copy))
                                        .font(.caption)
                                    Text("\(plays[copy.id] ?? 0) plays \u{00B7} added \(SongInfoSheet.dateFormatter.string(from: copy.dateAdded))"
                                         + (copy.isLiked ? " \u{00B7} \u{2665}\u{FE0E}" : ""))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Keep") {
                                    pendingKeep = (copy, group)
                                }
                                .buttonStyle(.bordered)
                                .font(.caption.weight(.semibold))
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("Duplicates (\(duplicates.count))")
            } footer: {
                Text("Same title and artist with a similar length, or the same YouTube video saved twice. Tap Keep on the copy to keep: the others are deleted, and their likes, playlist places and play history move to it.")
            }

            // Missing details
            Section {
                if untagged.isEmpty {
                    Label("Every song has an artist and album", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        Task {
                            let ids = untagged.map(\.id)
                            let updated = await library.fillDetails(for: ids, onlyMissing: false)
                            lookupResult = "Found details for \(updated) of \(ids.count)."
                        }
                    } label: {
                        HStack {
                            Label("Look Up All in Apple's Catalogue", systemImage: "wand.and.stars")
                            Spacer()
                            if let progress = library.detailsProgress {
                                Text("\(progress.done)/\(progress.total)").font(.footnote.monospacedDigit())
                                ProgressView()
                            }
                        }
                    }
                    .disabled(library.detailsProgress != nil)
                    ForEach(untagged.prefix(50)) { track in
                        Button {
                            editTarget = TrackSelection(tracks: [track])
                        } label: {
                            TrackRow(track: track)
                        }
                        .buttonStyle(.plain)
                    }
                    if untagged.count > 50 {
                        Text("and \(untagged.count - 50) more").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Missing Details (\(untagged.count))")
            } footer: {
                Text(lookupResult ?? "Songs with \u{201C}Unknown Artist\u{201D} or \u{201C}Unknown Album\u{201D}. Tap one to edit it by hand.")
            }

            // Very short files
            Section {
                if short.isEmpty {
                    Label("No very short files", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
                ForEach(short) { track in
                    HStack {
                        TrackRow(track: track)
                        Button(role: .destructive) {
                            deleteTarget = track
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            } header: {
                Text("Under 30 Seconds (\(short.count))")
            } footer: {
                Text("Often clips, intros or downloads that didn't finish. Files that couldn't be read show as 0:00.")
            }
        }
        .navigationTitle("Clean Up")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editTarget) { selection in
            EditTracksSheet(tracks: selection.tracks)
        }
        .confirmationDialog(
            "Delete \u{201C}\(deleteTarget?.title ?? "")\u{201D}?",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete from Phone", role: .destructive) {
                if let track = deleteTarget {
                    player.remove(trackIDs: [track.id])
                    library.delete([track.id])
                }
                deleteTarget = nil
            }
        } message: {
            Text("The file is removed from this iPhone. This can't be undone.")
        }
        .confirmationDialog(
            "Keep this copy?",
            isPresented: Binding(get: { pendingKeep != nil }, set: { if !$0 { pendingKeep = nil } }),
            titleVisibility: .visible
        ) {
            if let pending = pendingKeep {
                let others = Set(pending.group.map(\.id)).subtracting([pending.keep.id])
                Button("Keep It, Delete \(others.count) Other\(others.count == 1 ? "" : "s")", role: .destructive) {
                    player.remove(trackIDs: others)
                    history.reassign(from: others, to: pending.keep.id)
                    library.mergeDuplicates(keep: pending.keep.id, remove: others)
                    pendingKeep = nil
                }
            }
        } message: {
            Text("The other copies' files are deleted from this iPhone. Their likes, playlist places and play history move to the copy you keep.")
        }
    }

    private func copySummary(_ track: Track) -> String {
        let source = track.isStream ? "Streamed" : track.isFromYouTube ? "Saved from YouTube" : "Your file"
        var parts = [source, TimeFormat.clock(track.duration)]
        if !track.isStream {
            let url = library.fileURL(for: track)
            parts.append(url.pathExtension.uppercased())
            parts.append(SongInfoSheet.fileSize(url))
        }
        if track.album != "Unknown Album" { parts.append(track.album) }
        return parts.joined(separator: " \u{00B7} ")
    }
}
