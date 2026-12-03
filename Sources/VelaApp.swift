import SwiftUI

@main
struct VelaApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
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
    }

    private func backToLauncher() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { mode = nil }
    }
}
