import SwiftUI

// Listen's settings, grouped: Look, Sound, Wisp, Notifications, and Library & Data, with a search
// box that finds any setting by name and opens its group.

private enum SettingsGroup: String, CaseIterable, Identifiable {
    case look, sound, wisp, notifications, library

    var id: String { rawValue }

    var title: String {
        switch self {
        case .look: return "Look"
        case .sound: return "Sound"
        case .wisp: return "Wisp"
        case .notifications: return "Notifications"
        case .library: return "Library & Data"
        }
    }

    var symbol: String {
        switch self {
        case .look: return "paintpalette"
        case .sound: return "speaker.wave.2"
        case .wisp: return "sparkles"
        case .notifications: return "bell"
        case .library: return "externaldrive"
        }
    }

    var subtitle: String {
        switch self {
        case .look: return "Artwork, visualizer, theme, widget, albums per row"
        case .sound: return "Speed, reverb, bass, haptics, equalizer, shuffle, crossfade"
        case .wisp: return "Pet orb, song colour, floating bubble, tag moods, habits"
        case .notifications: return "Live Activity, Wisp Cup and recap reminders"
        case .library: return "Wi-Fi transfer, clean up, details, tempo, backup"
        }
    }

    /// Every setting's name, for search.
    var settings: [String] {
        switch self {
        case .look:
            return ["Artwork", "Visualizer Shape", "Pulse on the Beat", "Battery Saver", "Widget Picture",
                    "Albums per Row", "Theme", "Colours Follow the Song", "App Colours"]
        case .sound:
            return ["Speed", "Slowed + Reverb", "Reverb", "Bass Boost", "Keep Original Pitch", "Reset to Original",
                    "Equalizer", "Shuffle", "Smart Shuffle", "Volume Levelling", "Crossfade",
                    "Vibrate With the Music", "Haptics", "Haptic Visualizer", "Beat Haptics"]
        case .wisp:
            return ["Pet Orb on the Launcher", "Pet Orb in Now Playing", "Pet Orb Glows in the Song's Colour",
                    "Floating Pet Orb in Browse & Watch", "Pet Orb Tag Moods", "Wisp", "Habits", "Daily Habits", "Breathe", "Breathing", "Calm"]
        case .notifications:
            return ["Live Activity on Lock Screen", "Wisp Cup Reminder on Fridays", "Monthly Recap Reminder",
                    "Refresh Reminder", "SideStore", "Refresh Vela", "Refresh Now", "7 Days", "Expiry", "Shortcut"]
        case .library:
            return ["Wi-Fi Transfer", "Computer", "Vela Files", "File Manager", "Zip", "Unzip", "Folders", "Storage", "Space", "Cache", "Clear", "Clean Up Library", "Duplicates", "Fill In Details Automatically", "Fill In Missing Details Now",
                    "Work Out Tempo and Key", "Backup and Restore", "Diagnostics and Storage", "Crash Log",
                    "Copy Report", "Sources", "Lyrics"]
        }
    }
}

/// Listen's settings: five groups and a search.
struct ListenSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private struct Hit: Identifiable {
        let name: String
        let group: SettingsGroup
        var id: String { group.rawValue + name }
    }

    var body: some View {
        NavigationStack {
            List {
                let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if q.isEmpty {
                    Section {
                        ForEach(SettingsGroup.allCases) { group in
                            NavigationLink {
                                Self.page(group)
                            } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: group.symbol)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(Color.listenAccent)
                                        .frame(width: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(group.title)
                                        Text(group.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                } else {
                    let hits = Self.search(q)
                    if hits.isEmpty {
                        Text("No settings match \u{201C}\(q)\u{201D}.").foregroundStyle(.secondary)
                    } else {
                        ForEach(hits) { hit in
                            NavigationLink {
                                Self.page(hit.group)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(hit.name)
                                    Text("in \(hit.group.title)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search settings")
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(.listenAccent)
    }

    private static func search(_ q: String) -> [Hit] {
        var hits: [Hit] = []
        for group in SettingsGroup.allCases {
            if group.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                hits.append(Hit(name: group.title, group: group))
            }
            for name in group.settings where name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                hits.append(Hit(name: name, group: group))
            }
        }
        return hits
    }

    @ViewBuilder
    private static func page(_ group: SettingsGroup) -> some View {
        switch group {
        case .look: LookSettingsPage()
        case .sound: SoundSettingsPage()
        case .wisp: WispSettingsPage()
        case .notifications: NotificationSettingsPage()
        case .library: LibrarySettingsPage()
        }
    }
}

// MARK: - Look

private struct LookSettingsPage: View {
    @EnvironmentObject private var library: MusicLibrary
    @AppStorage("artMode") private var artMode: ArtMode = .visualizer
    @AppStorage("visualizerStyle") private var visualizerStyle: VisualizerStyle = .sphere
    @AppStorage("visualizerSaver") private var visualizerSaver: VisualizerSaver = .auto
    @AppStorage("beatPulse") private var beatPulse = true
    @AppStorage("widgetArt") private var widgetArt: WidgetPicture = .icon
    @AppStorage("albumColumns") private var albumColumns = 2

    var body: some View {
        Form {
            Section {
                Picker("Artwork", selection: $artMode) {
                    ForEach(ArtMode.allCases) { Text($0.label).tag($0) }
                }
                Picker("Visualizer Shape", selection: $visualizerStyle) {
                    ForEach(VisualizerStyle.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Pulse on the Beat", isOn: $beatPulse)
                Picker("Battery Saver", selection: $visualizerSaver) {
                    ForEach(VisualizerSaver.allCases) { Text($0.label).tag($0) }
                }
                Picker("Albums per Row", selection: $albumColumns) {
                    ForEach(1...4, id: \.self) { Text("\($0)").tag($0) }
                }
            } header: {
                Text("Visualizer and Library")
            } footer: {
                Text("Pulse on the Beat locks the visualizer to the song's beat once its tempo is known. "
                     + "Battery Saver draws the visualizer more simply at a lower frame rate; \u{201C}When Battery Is Low\u{201D} means Low Power Mode or under 20% and not charging.")
            }

            Section {
                Picker("Widget Picture", selection: $widgetArt) {
                    ForEach(WidgetPicture.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: widgetArt) { _ in
                    WidgetBridge.shared.update(player: AppServices.player, library: library)
                }
            } header: {
                Text("Widget")
            } footer: {
                Text("What sits in the Home Screen widget's circle: your app icon (greys out when paused), the song's visualizer, or its cover.")
            }

            ThemeSection()
        }
        .navigationTitle("Look")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Sound

private struct SoundSettingsPage: View {
    @EnvironmentObject private var player: PlayerController
    @AppStorage(HapticMode.key) private var hapticModeRaw = HapticMode.saved.rawValue

    var body: some View {
        Form {
            if BeatHaptics.isSupported {
                Section {
                    Picker("Vibrate With the Music", selection: Binding(get: { HapticMode(rawValue: hapticModeRaw) ?? .off }, set: { mode in
                        hapticModeRaw = mode.rawValue
                        player.setHapticMode(mode)
                    })) {
                        ForEach(HapticMode.allCases) { Text($0.label).tag($0) }
                    }
                } footer: {
                    Text("Beat taps on each bass hit. Whole Song is a haptic visualizer: the phone buzzes along with the entire song, stronger when it's loud and crisper when it's bright. Only while Vela is on screen; Whole Song uses more battery.")
                }
            }
            Section {
                NavigationLink {
                    ScrollView { SpeedSheet(embedded: true) }
                        .navigationTitle("Speed, Reverb and Bass")
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label("Speed, Reverb and Bass", systemImage: "speedometer")
                }
            } footer: {
                Text("Also from the speed button at the top of Now Playing.")
            }
            PlaybackSettingsSection()
        }
        .navigationTitle("Sound")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Wisp

private struct WispSettingsPage: View {
    @AppStorage("orbEnabled") private var orbEnabled = true
    @AppStorage("orbNowPlaying") private var orbNowPlaying = true
    @AppStorage("orbFollowsSong") private var orbFollowsSong = true
    @AppStorage(WispBubble.enabledKey) private var wispBubble = true
    @State private var showHabits = false
    @State private var showBreathing = false

    var body: some View {
        Form {
            Section {
                Toggle("Pet Orb on the Launcher", isOn: $orbEnabled)
                if orbEnabled {
                    Toggle("Pet Orb in Now Playing", isOn: $orbNowPlaying)
                    Toggle("Pet Orb Glows in the Song's Colour", isOn: $orbFollowsSong)
                    Toggle("Floating Pet Orb in Browse & Watch", isOn: $wispBubble)
                    NavigationLink("Pet Orb Tag Moods") { OrbTagMoodsView() }
                }
                Button("Daily Habits\u{2026}") { showHabits = true }
                Button("Breathe with Wisp\u{2026}") { showBreathing = true }
            } footer: {
                Text("The pet orb lives on your listening: it grows with your streak and sleeps when you're away. Tap it on the launcher to rename it or change its look.")
            }
        }
        .sheet(isPresented: $showHabits) { HabitsView() }
        .fullScreenCover(isPresented: $showBreathing) { BreathingView() }
        .navigationTitle("Wisp")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Notifications

private struct NotificationSettingsPage: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory
    @AppStorage("liveActivity") private var liveActivity = true
    @AppStorage("cupReminder") private var cupReminder = true
    @AppStorage("monthlyReminder") private var monthlyReminder = false

    var body: some View {
        Form {
            Section {
                Toggle("Live Activity on Lock Screen", isOn: $liveActivity)
                    .onChange(of: liveActivity) { on in
                        if on {
                            WidgetBridge.shared.update(player: AppServices.player, library: AppServices.library)
                        } else {
                            LiveActivityBridge.endAll()
                        }
                    }
                Toggle("Wisp Cup Reminder on Fridays", isOn: $cupReminder)
                    .onChange(of: cupReminder) { _ in CupReminder.refresh() }
                Toggle("Monthly Recap Reminder", isOn: Binding(get: { monthlyReminder }, set: { on in
                    if on {
                        Task {
                            monthlyReminder = await RecapReminder.enable()
                            RecapReminder.refresh(history: history, library: library)
                        }
                    } else {
                        RecapReminder.disable()
                        monthlyReminder = false
                    }
                }))
            } footer: {
                Text("The SideStore refresh reminder is always on: a notification one day before Vela needs refreshing, and a countdown on the launcher in the last three days.")
            }
            Section {
                NavigationLink {
                    RefreshSetupView()
                } label: {
                    Label("Refresh Vela From Inside Vela", systemImage: "arrow.clockwise.circle")
                }
            }
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Library & Data

private struct LibrarySettingsPage: View {
    @EnvironmentObject private var library: MusicLibrary
    @AppStorage("autoDetails") private var autoDetails = true
    @AppStorage("analyzeSongs") private var analyzeSongs = true
    @State private var lastResult: String?

    var body: some View {
        let missing = library.tracks.filter { $0.album == "Unknown Album" && $0.detailsChecked != true }
        Form {
            Section {
                NavigationLink {
                    WifiTransferView(inSheet: false)
                } label: {
                    Label("Wi-Fi Transfer", systemImage: "wifi")
                }
                NavigationLink {
                    VelaFilesView(inSheet: false)
                } label: {
                    Label("Vela Files", systemImage: "folder.badge.gearshape")
                }
                NavigationLink {
                    StorageView()
                } label: {
                    Label("Storage", systemImage: "internaldrive")
                }
            } footer: {
                Text("Wi-Fi Transfer sends songs from a computer on the same Wi-Fi through its web browser. Vela Files browses Vela's folder: make folders, rename, share, delete, zip and unzip.")
            }

            Section {
                NavigationLink {
                    CleanUpView()
                } label: {
                    Label("Clean Up Library", systemImage: "sparkles.rectangle.stack")
                }
            } footer: {
                Text("Find duplicate songs, songs missing details, and very short files.")
            }

            Section {
                Toggle("Fill In Details Automatically", isOn: $autoDetails)
                Button {
                    Task {
                        let ids = library.tracks.filter { $0.album == "Unknown Album" }.map(\.id)
                        let updated = await library.fillDetails(for: ids, onlyMissing: false)
                        lastResult = "Updated \(updated) of \(ids.count) song\(ids.count == 1 ? "" : "s")."
                    }
                } label: {
                    HStack {
                        Label("Fill In Missing Details Now", systemImage: "wand.and.stars")
                        Spacer()
                        if let progress = library.detailsProgress {
                            Text("\(progress.done)/\(progress.total)")
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.secondary)
                            ProgressView()
                        }
                    }
                }
                .disabled(library.detailsProgress != nil)
            } header: {
                Text("Song Details")
            } footer: {
                Text((lastResult.map { $0 + " " } ?? "")
                     + "Looks songs without an album up in Apple's music catalogue and fills in album, artist, track number, year and cover art. "
                     + "\(missing.count) song\(missing.count == 1 ? " hasn't" : "s haven't") been looked up yet. "
                     + "Songs that aren't found keep their details; long-press an album or use Edit Info to try again.")
            }

            Section {
                Toggle("Work Out Tempo and Key", isOn: $analyzeSongs)
                    .onChange(of: analyzeSongs) { on in
                        if on { library.startAnalysis() } else { library.stopAnalysis() }
                    }
                if let progress = library.analysisProgress {
                    HStack {
                        Text("Listening to songs\u{2026}")
                        Spacer()
                        Text("\(progress.done)/\(progress.total)")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                        ProgressView()
                    }
                } else if analyzeSongs, !library.pendingAnalysis.isEmpty {
                    Button("Analyse \(library.pendingAnalysis.count) Songs Now") { library.startAnalysis(force: true) }
                }
            } header: {
                Text("Tempo and Key")
            } footer: {
                Text("Vela listens to each song once, on the phone, to find its tempo, key and energy. "
                     + "They power tempo sorting, Harmonic Mixing, Energy Flow and the beat pulse. "
                     + "In Low Power Mode only the song playing is analysed.")
            }

            Section {
                NavigationLink {
                    BackupView()
                } label: {
                    Label("Backup and Restore", systemImage: "externaldrive")
                }
                NavigationLink {
                    DiagnosticsView()
                } label: {
                    Label("Diagnostics and Storage", systemImage: "stethoscope")
                }
            } footer: {
                Text("Diagnostics has the crash log and Copy Report.")
            }

            Section {
                LabeledContent("Lyrics", value: "LRCLIB")
                LabeledContent("Song details", value: "Apple iTunes Search")
            } header: {
                Text("Sources")
            } footer: {
                Text("Lyrics and details are fetched when needed and kept on your phone.")
            }
        }
        .navigationTitle("Library & Data")
        .navigationBarTitleDisplayMode(.inline)
    }
}
