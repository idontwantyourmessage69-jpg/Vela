import SafariServices
import SwiftUI
import WebKit

/// Watch mode: mobile YouTube in an ad-blocking web view, with a slim browser toolbar.
struct VideoHomeView: View {
    /// Kept by the app between mode switches, so Watch reopens on the same page.
    @ObservedObject var model: WatchModel
    @ObservedObject private var mood = MoodLive.shared
    @AppStorage("moodTheme") private var moodOn = false
    let onExit: () -> Void
    @EnvironmentObject private var player: PlayerController
    @State private var showSettings = false
    @State private var showSaveChoice = false
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("autoPiP") private var autoPiP = true

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                WebViewContainer(active: model.webView, parked: model.parkedWebView, capture: nil)
                    .background(Color.black)

                if model.isLoading {
                    ProgressView(value: model.progress)
                        .progressViewStyle(.linear)
                        .tint(.watchAccent)
                        .frame(height: 2)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottom) {
                if let notice = model.notice {
                    Text(notice)
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.85), value: model.notice)

            toolbar
        }
        .background(Color.black.ignoresSafeArea())
        .animation(.easeOut(duration: 0.2), value: model.isLoading)
        .sheet(isPresented: $model.showSearch) {
            WatchSearchSheet { url in model.open(url) }
        }
        .onAppear {
            // A video starting pauses whatever music is playing.
            let music: PlayerController = player
            model.onVideoPlay = { [weak music] in music?.pause() }
        }
        .onDisappear { model.pauseVideo() }
        .onChange(of: scenePhase) { phase in
            // Leaving the app with a video playing floats it in PiP (like the YouTube app); coming back docks it.
            switch phase {
            case .inactive, .background:
                if autoPiP { model.appWillResign() }
            case .active:
                model.appDidBecomeActive()
            @unknown default:
                break
            }
        }
        .sheet(isPresented: Binding(get: { model.externalURL != nil }, set: { if !$0 { model.externalURL = nil } })) {
            if let url = model.externalURL {
                SafariView(url: url).ignoresSafeArea()
            }
        }
        .sheet(isPresented: $showSettings) {
            WatchSettingsSheet(model: model)
        }
        .confirmationDialog("Save to Phone", isPresented: $showSaveChoice, titleVisibility: .visible) {
            if let videoID = model.currentVideoID {
                Button("This Song") { saveWithShortcut(link: "https://www.youtube.com/watch?v=\(videoID)") }
            }
            if let listID = model.currentPlaylistID {
                Button("Whole Playlist / Album") { saveWithShortcut(link: "https://www.youtube.com/playlist?list=\(listID)") }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A whole playlist saves every song in it, one after another; long ones take a while.")
        }
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            barButton("square.grid.2x2", label: "Switch mode") { onExit() }
            barButton("chevron.backward", label: "Back") { model.goBack() }
                .disabled(!model.canGoBack)
            barButton("house", label: "Home") { model.goHome() }
            barButton("magnifyingglass", label: "Search") { model.showSearch = true }
            barButton("arrow.down.circle", label: "Save to Phone",
                      tint: model.currentVideoID == nil && model.currentPlaylistID == nil ? .secondary : .listenAccent) {
                if let listID = model.currentPlaylistID {
                    if model.currentVideoID == nil {
                        saveWithShortcut(link: "https://www.youtube.com/playlist?list=\(listID)")
                    } else {
                        showSaveChoice = true
                    }
                } else if let videoID = model.currentVideoID {
                    saveWithShortcut(link: "https://www.youtube.com/watch?v=\(videoID)")
                } else {
                    model.flash("Open a video or playlist to save it")
                }
            }
            barButton(model.isLoading ? "xmark" : "arrow.clockwise", label: model.isLoading ? "Stop" : "Reload") { model.reloadOrStop() }
            barButton(model.inPiP ? "pip.exit" : "pip.enter",
                      label: model.inPiP ? "Exit Picture in Picture" : "Picture in Picture",
                      tint: model.inPiP ? .watchAccent : (model.hasVideo ? .primary : .secondary)) { model.togglePiP() }
            Button { showSettings = true } label: {
                HStack(spacing: 3) {
                    Image(systemName: model.rulesActive ? "checkmark.shield.fill" : "shield")
                    if model.adsSkipped + model.sponsorsSkipped > 0 {
                        Text("\(model.adsSkipped + model.sponsorsSkipped)")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                    }
                }
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(model.rulesActive ? Color.watchAccent : Color.secondary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Watch settings")
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .background(.ultraThinMaterial)
    }

    /// Runs the "Save to Vela" shortcut (a-Shell + yt-dlp) with a video or playlist link. The shortcut saves
    /// the audio into Vela's Music folder and reopens Vela (vela://), where Listen picks the new songs up.
    private func saveWithShortcut(link: String) {
        let encode: (String) -> String = { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0 }
        let address = "shortcuts://run-shortcut?name=\(encode(Self.shortcutName))&input=text&text=\(encode(link))"
        guard let url = URL(string: address) else { return }
        model.pauseVideo()
        UIApplication.shared.open(url) { opened in
            if !opened { model.flash("Couldn't open Shortcuts") }
        }
    }

    /// Name the shortcut must have (see docs/save-to-vela.md).
    static let shortcutName = "Save to Vela"

    private func barButton(_ symbol: String, label: String, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .tint(tint)
    }

}

/// Hosts the on-screen page, plus the parked page (whose video is in PiP) hidden behind it.
/// The parked page has to stay in the view hierarchy or iOS would end its PiP.
private struct WebViewContainer: UIViewRepresentable {
    let active: WKWebView
    let parked: WKWebView?
    let capture: WKWebView?

    func makeUIView(context: Context) -> WebHostView {
        let host = WebHostView()
        host.backgroundColor = .black
        host.show(active: active, parked: parked, capture: capture)
        return host
    }

    func updateUIView(_ uiView: WebHostView, context: Context) {
        uiView.show(active: active, parked: parked, capture: capture)
    }
}

/// Stacks the pages: hidden save-audio page at the back, parked PiP page, on-screen page in front.
/// Hidden pages stay in the hierarchy (covered) so iOS keeps their players running.
final class WebHostView: UIView {
    func show(active: WKWebView, parked: WKWebView?, capture: WKWebView?) {
        let keep = [capture, parked, active].compactMap { $0 }
        for view in subviews where !keep.contains(where: { $0 === view }) {
            view.removeFromSuperview()
        }
        for view in keep where view.superview !== self {
            view.frame = bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(view)
        }
        for view in keep { bringSubviewToFront(view) }   // back to front: capture, parked, active
    }
}

/// In-app Safari for links that leave YouTube.
private struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.preferredControlTintColor = UIColor(Color.watchAccent)
        return controller
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

/// Shared button used by both modes to go back to the launcher.
struct SwitchModeButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Switch mode", systemImage: "square.grid.2x2")
        }
    }
}
