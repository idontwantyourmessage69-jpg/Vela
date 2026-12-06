import SwiftUI

// Song tags: your own labels ("gym", "rainy", "drive"), each playable as a mix.

extension Track {
    var tagList: [String] { tags ?? [] }
}

extension MusicLibrary {
    /// Every tag in the library, most-used first.
    var allTags: [String] {
        var counts: [String: Int] = [:]
        for track in tracks { for tag in track.tagList { counts[tag, default: 0] += 1 } }
        return counts.keys.sorted { a, b in
            let countA: Int = counts[a] ?? 0
            let countB: Int = counts[b] ?? 0
            return countA != countB ? countA > countB : a < b
        }
    }

    func tracks(tagged tag: String) -> [Track] {
        tracks.filter { $0.tagList.contains(tag) }
    }

    /// Cleans what was typed into a tag: trimmed, lower-case, no commas.
    static func cleanTag(_ text: String) -> String? {
        let tag = text.replacingOccurrences(of: ",", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return tag.isEmpty ? nil : String(tag.prefix(30))
    }
}

/// The colour a tag always shows in (picked from its name).
enum TagColor {
    static func of(_ tag: String) -> Color {
        var hash: UInt64 = 1469598103934665603
        for byte in tag.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return Color(hue: Double(hash % 360) / 360, saturation: 0.6, brightness: 0.95)
    }
}

struct TagChip: View {
    let tag: String
    var selected = true

    var body: some View {
        Text(tag)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(selected ? Color.black : TagColor.of(tag))
            .background(Capsule().fill(selected ? TagColor.of(tag) : TagColor.of(tag).opacity(0.15)))
    }
}

/// Pick the tags for one or more songs, or make new ones.
struct TagSongsSheet: View {
    @EnvironmentObject private var library: MusicLibrary
    @Environment(\.dismiss) private var dismiss
    let tracks: [Track]
    @State private var newTag = ""
    @FocusState private var typing: Bool

    private static let suggestions = ["gym", "rainy", "drive", "chill", "focus", "party", "sleep", "summer"]

    var body: some View {
        let ids = Set(tracks.map(\.id))
        let current = library.tracks.filter { ids.contains($0.id) }
        let existing = library.allTags
        let ideas = Self.suggestions.filter { !existing.contains($0) }
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("New tag", text: $newTag)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($typing)
                            .submitLabel(.done)
                            .onSubmit(addNew)
                        Button("Add", action: addNew)
                            .disabled(MusicLibrary.cleanTag(newTag) == nil)
                    }
                } footer: {
                    Text(tracks.count == 1 ? "Tap a tag to add or remove it." : "Tap a tag to add it to all \(tracks.count) songs, or take it off them all.")
                }

                if !existing.isEmpty {
                    Section("Your Tags") {
                        ForEach(existing, id: \.self) { tag in
                            row(tag, current: current)
                        }
                    }
                }

                if !ideas.isEmpty {
                    Section("Ideas") {
                        ForEach(ideas, id: \.self) { tag in
                            row(tag, current: current)
                        }
                    }
                }
            }
            .navigationTitle(tracks.count == 1 ? tracks[0].title : "\(tracks.count) Songs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .tint(.listenAccent)
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
    }

    private func row(_ tag: String, current: [Track]) -> some View {
        let count = current.filter { $0.tagList.contains(tag) }.count
        let all = count == current.count && count > 0
        let symbol = all ? "checkmark.circle.fill" : (count > 0 ? "minus.circle.fill" : "circle")
        return Button {
            Haptics.tap()
            library.setTag(tag, on: Set(current.map(\.id)), !all)
        } label: {
            HStack {
                TagChip(tag: tag, selected: count > 0)
                Spacer()
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(count > 0 ? TagColor.of(tag) : Color.secondary)
            }
        }
        .buttonStyle(.plain)
    }

    private func addNew() {
        guard let tag = MusicLibrary.cleanTag(newTag) else { return }
        library.setTag(tag, on: Set(tracks.map(\.id)), true)
        newTag = ""
    }
}

/// Playlists › Tags: one row per tag.
struct TagRow: View {
    let tag: String
    let count: Int

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "tag.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.black)
                .frame(width: 54, height: 54)
                .background(
                    LinearGradient(colors: [TagColor.of(tag), TagColor.of(tag).opacity(0.45)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(tag.capitalized).font(.body.weight(.semibold))
                Text("\(count) song\(count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// A tag's songs, ready to play as a mix.
struct TagMixView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var ui: MusicUIState
    @Environment(\.dismiss) private var dismiss
    let tag: String
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false

    var body: some View {
        let tracks = library.tracks(tagged: tag)
        TrackListScreen(tracks: tracks) {
            VStack(spacing: 8) {
                Image(systemName: "tag.fill")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(TagColor.of(tag))
                Text(tag.capitalized).font(.title2.bold())
                Text("\(tracks.count) song\(tracks.count == 1 ? "" : "s"), shuffled into a mix")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .listRowSeparator(.hidden)

            PlayShuffleHeader(tracks: tracks)
        }
        .navigationTitle(tag.capitalized)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { newName = tag; renaming = true } label: { Label("Rename Tag", systemImage: "pencil") }
                    Button { ui.addToPlaylist = TrackSelection(tracks: tracks) } label: {
                        Label("Save as Playlist", systemImage: "plus.square.on.square")
                    }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete Tag", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .alert("Rename Tag", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                if let name = MusicLibrary.cleanTag(newName) {
                    library.renameTag(tag, to: name)
                    dismiss()
                }
            }
        }
        .confirmationDialog("Delete \u{201C}\(tag)\u{201D}?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Tag", role: .destructive) {
                library.renameTag(tag, to: nil)
                dismiss()
            }
        } message: {
            Text("The tag comes off every song. The songs stay.")
        }
    }
}
