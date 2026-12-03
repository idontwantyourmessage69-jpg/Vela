import SwiftUI

@main
struct VelaApp: App {
    // Live for the whole app run, so music keeps its queue while you flip between modes.
    @StateObject private var library: MusicLibrary
    @StateObject private var player: PlayerController

    init() {
        let library = MusicLibrary()
        _library = StateObject(wrappedValue: library)
        _player = StateObject(wrappedValue: PlayerController(library: library))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(player)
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

    var body: some View {
        ZStack {
            switch mode {
            case .none:
                LauncherView { picked in
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { mode = picked }
                }
                .transition(.opacity)
            case .video?:
                VideoHomeView(onExit: backToLauncher)
                    .transition(.move(edge: .trailing))
            case .music?:
                MusicHomeView(onExit: backToLauncher)
                    .transition(.move(edge: .trailing))
            }
        }
        .onOpenURL { url in
            // An audio file shared to Vela ("Open in…" / Share sheet): add it and show Listen.
            Task {
                await library.importFiles([url])
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { mode = .music }
            }
        }
    }

    private func backToLauncher() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { mode = nil }
    }
}
