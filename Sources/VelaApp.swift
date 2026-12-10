import SwiftUI
import UserNotifications

@main
struct VelaApp: App {
    // Live for the whole app run, so music keeps its queue while you flip between modes.
    @StateObject private var library: MusicLibrary
    @StateObject private var player: PlayerController
    @StateObject private var history: ListeningHistory

    init() {
        CrashLog.start()
        // Shared with the widget buttons (see AppServices), so both drive the same player.
        _library = StateObject(wrappedValue: AppServices.library)
        _history = StateObject(wrappedValue: AppServices.history)
        _player = StateObject(wrappedValue: AppServices.player)
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
        Task { @MainActor in LiveActivityBridge.startWatchingForClose() }
        AppExpiry.scheduleReminder()
    }

    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(history)
                .onChange(of: scenePhase) { phase in
                    // Remember the queue and position whenever Vela leaves the screen.
                    // Coming back cancels the tidy-up; leaving with nothing playing starts it.
                    LiveActivityBridge.appLeftScreen(isPlaying: player.isPlaying || phase == .active)
                    CrashLog.setRunning(phase == .active)
                    if phase != .active {
                        player.saveSession()
                        library.flush()
                        RecapReminder.refresh(history: history, library: library)
                        AppExpiry.scheduleReminder()
                        CupReminder.refresh()
                        WidgetBridge.shared.update(player: player, library: library)
                        OrbWidgetBridge.update(history: history, library: library)
                    }
                }
                .preferredColorScheme(.dark)
        }
    }
}

/// The two halves of the app. The launcher picks one each time Vela opens.
enum AppMode: String {
    case video
    case music
    case browse
}

struct RootView: View {
    @EnvironmentObject private var library: MusicLibrary
    @State private var mode: AppMode?
    /// Watch's page, created the first time Watch opens and kept while switching modes.
    @State private var watchModel: WatchModel?
    /// Browse's page, kept the same way.
    @State private var browseModel: BrowseModel?
    @AppStorage("theme") private var theme: AppTheme = .vela
    @ObservedObject private var router = NotificationRouter.shared
    /// A locked section is open and waiting for Face ID.
    @State private var needsUnlock = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            switch mode {
            case .none:
                LauncherView(onPick: { picked in
                    switch picked {
                    case .video: openWatch(nil)
                    case .browse: openBrowse()
                    case .music: switchTo(.music)
                    }
                }, onAction: { action in
                    switch action {
                    case .listen: switchTo(.music)
                    case .watch(let url): openWatch(url)
                    case .browse(let input):
                        openBrowse()
                        // Just after the fresh tab is made.
                        DispatchQueue.main.async { browseModel?.go(input) }
                    }
                })
                .transition(.opacity)
            case .video?:
                if let watchModel {
                    VideoHomeView(model: watchModel, onExit: backToLauncher)
                        .transition(.move(edge: .trailing))
                }
            case .browse?:
                if let browseModel {
                    WebBrowseView(model: browseModel, onExit: backToLauncher)
                        .transition(.move(edge: .trailing))
                }
            case .music?:
                MusicHomeView(onExit: backToLauncher, onSearchYouTube: { query in
                    openWatch(query.isEmpty ? nil : YouTubeAudio.searchURL(query))
                })
                .transition(.move(edge: .trailing))
            }
        }
        // Wisp floats over Browse and Watch with play / pause / skip for the song playing.
        .overlay {
            if mode == .video || mode == .browse {
                WispBubble(onOpenListen: { switchTo(.music) })
                    .transition(.opacity)
            }
        }
        // Locked sections stay covered until Face ID says yes (and in the app switcher).
        .overlay {
            if let mode, LauncherPrefs.isLocked(mode), needsUnlock || scenePhase != .active {
                SectionLockView(mode: mode, onUnlocked: {
                    withAnimation(.easeOut(duration: 0.2)) { needsUnlock = false }
                }, onBack: {
                    needsUnlock = false
                    backToLauncher()
                })
                .transition(.opacity)
            }
        }
        .onChange(of: scenePhase) { phase in
            // Leaving Vela locks the section again.
            if phase == .background, let mode, LauncherPrefs.isLocked(mode) { needsUnlock = true }
        }
        // A new theme redraws everything in its colours (Watch's page is kept).
        .id(theme)
        // The monthly recap notification was tapped: go to Listen (which opens Stats and the recap).
        .onChange(of: router.openMonthlyRecap) { open in
            if open { switchTo(.music) }
        }
        .onOpenURL { url in
            Task {
                if url.scheme?.lowercased() == "vela", url.host == "home" {
                    // The orb widget: just open the launcher.
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { mode = nil }
                    return
                } else if url.scheme?.lowercased() == "vela" {
                    // vela://listen: the "Save to Vela" shortcut finished; pick up the new song.
                    await library.refresh()
                } else {
                    // An audio file shared to Vela ("Open in…" / Share sheet): add it.
                    await library.importFiles([url])
                }
                switchTo(.music)
            }
        }
    }

    /// Shows Watch, creating its page the first time; `url` opens a specific page (e.g. a search).
    private func openWatch(_ url: URL?) {
        if let existing = watchModel {
            if let url { existing.open(url) }
        } else {
            watchModel = WatchModel(start: url)
        }
        switchTo(.video)
    }

    private func openBrowse() {
        if let browseModel {
            // Every visit to Browse starts with fresh tabs.
            browseModel.reset()
        } else {
            let model = BrowseModel()
            // YouTube links from Browse open in Watch.
            model.onOpenYouTube = { url in openWatch(url) }
            browseModel = model
        }
        switchTo(.browse)
    }

    private func switchTo(_ target: AppMode) {
        if LauncherPrefs.isLocked(target) && mode != target { needsUnlock = true }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { mode = target }
    }

    private func backToLauncher() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { mode = nil }
    }
}