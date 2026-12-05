import SwiftUI

@main
struct VelaApp: App {
    // Live for the whole app run, so music keeps its queue while you flip between modes.
    @StateObject private var library: MusicLibrary
    @StateObject private var player: PlayerController
    @StateObject private var history: ListeningHistory

    init() {
        let library = MusicLibrary()
        let history = ListeningHistory()
        _library = StateObject(wrappedValue: library)
        _history = StateObject(wrappedValue: history)
        _player = StateObject(wrappedValue: PlayerController(library: library, history: history))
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
                    if phase != .active {
                        player.saveSession()
                        library.flush()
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
}

struct RootView: View {
    @EnvironmentObject private var library: MusicLibrary
    @State private var mode: AppMode?
    /// Watch's page, created the first time Watch opens and kept while switching modes.
    @State private var watchModel: WatchModel?
    @AppStorage("theme") private var theme: AppTheme = .vela

    var body: some View {
        ZStack {
            switch mode {
            case .none:
                LauncherView { picked in
                    if picked == .video { openWatch(nil) } else { switchTo(picked) }
                }
                .transition(.opacity)
            case .video?:
                if let watchModel {
                    VideoHomeView(model: watchModel, onExit: backToLauncher)
                        .transition(.move(edge: .trailing))
                }
            case .music?:
                MusicHomeView(onExit: backToLauncher, onSearchYouTube: { query in
                    openWatch(query.isEmpty ? nil : YouTubeAudio.searchURL(query))
                })
                .transition(.move(edge: .trailing))
            }
        }
        // A new theme redraws everything in its colours (Watch's page is kept).
        .id(theme)
        .onOpenURL { url in
            Task {
                if url.scheme?.lowercased() == "vela" {
                    // vela://listen: the "Save to Vela" shortcut finished; pick up the new song.
                    await library.refresh()
                } else {
                    // An audio file shared to Vela ("Open in…" / Share sheet): add it.
                    await library.importFiles([url])
                }
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { mode = .music }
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

    private func switchTo(_ target: AppMode) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { mode = target }
    }

    private func backToLauncher() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { mode = nil }
    }
}