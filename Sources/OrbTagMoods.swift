import SwiftUI

/// Orb › Tag Moods: choose which mood each tag (or any word) gives the orb.
struct OrbTagMoodsView: View {
    @EnvironmentObject private var library: MusicLibrary
    @State private var custom: [String: OrbWeather] = OrbWeather.custom
    @State private var newWord = ""
    @State private var newMood: OrbWeather = .fire
    @State private var previewMood: OrbWeather = .none

    private static let moods: [OrbWeather] = [.fire, .rain, .sun, .snow, .hearts, .stars, .none]
    private static let previewMoods: [OrbWeather] = [.none, .fire, .rain, .sun, .snow, .hearts, .stars]

    var body: some View {
        let tags = library.allTags
        let others = custom.keys.filter { !tags.contains($0) }.sorted()
        List {
            Section {
                HStack {
                    Spacer()
                    OrbView(stats: previewStats, look: .spark, playing: true, weather: previewMood)
                        .frame(width: 130, height: 130)
                    Spacer()
                }
                .listRowBackground(Color.clear)
                Picker("Preview", selection: $previewMood) {
                    ForEach(Self.previewMoods, id: \.self) { mood in
                        Text(mood.emoji).tag(mood)
                    }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("While a tagged song plays, the orb takes on that tag\u{2019}s mood. Your picks here win over the built-in ones.")
            }

            Section {
                HStack {
                    TextField("Word or tag", text: $newWord)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(addWord)
                    moodMenu(selection: newMood) { newMood = $0 }
                    Button("Add", action: addWord)
                        .disabled(MusicLibrary.cleanTag(newWord) == nil)
                }
            } header: {
                Text("Add a Word")
            } footer: {
                Text("Add words before you use them as tags, or tags you haven\u{2019}t made yet.")
            }

            if !tags.isEmpty {
                Section("Your Tags") {
                    ForEach(tags, id: \.self) { tag in row(tag) }
                }
            }

            if !others.isEmpty {
                Section("Other Words") {
                    ForEach(others, id: \.self) { tag in row(tag) }
                        .onDelete { offsets in
                            for index in offsets { set(nil, for: others[index]) }
                        }
                }
            }
        }
        .navigationTitle("Tag Moods")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { custom = OrbWeather.custom }
    }

    private var previewStats: OrbStats {
        var stats = OrbStats()
        stats.asleep = false
        stats.streak = 4
        return stats
    }

    private func row(_ tag: String) -> some View {
        let picked = custom[tag]
        let auto = OrbWeather.automatic(for: tag)
        let shown = picked ?? auto
        return HStack {
            TagChip(tag: tag)
            Spacer()
            Menu {
                Button {
                    set(nil, for: tag)
                } label: {
                    if picked == nil {
                        Label("Automatic (\(auto.emoji) \(auto.title))", systemImage: "checkmark")
                    } else {
                        Text("Automatic (\(auto.emoji) \(auto.title))")
                    }
                }
                Divider()
                ForEach(Self.moods, id: \.self) { mood in
                    Button {
                        set(mood, for: tag)
                    } label: {
                        if picked == mood {
                            Label("\(mood.emoji) \(mood.title)", systemImage: "checkmark")
                        } else {
                            Text("\(mood.emoji) \(mood.title)")
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text("\(shown.emoji) \(shown.title)")
                    if picked == nil {
                        Text("auto").font(.caption2).foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.up.chevron.down").font(.caption2)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { previewMood = shown }
    }

    private func moodMenu(selection: OrbWeather, choose: @escaping (OrbWeather) -> Void) -> some View {
        Menu {
            ForEach(Self.moods, id: \.self) { mood in
                Button("\(mood.emoji) \(mood.title)") { choose(mood) }
            }
        } label: {
            Text(selection.emoji)
                .font(.title3)
        }
    }

    private func set(_ mood: OrbWeather?, for tag: String) {
        Haptics.tap()
        OrbWeather.setCustom(mood, for: tag)
        custom = OrbWeather.custom
        if let mood { previewMood = mood }
    }

    private func addWord() {
        guard let word = MusicLibrary.cleanTag(newWord) else { return }
        set(newMood, for: word)
        newWord = ""
    }
}
