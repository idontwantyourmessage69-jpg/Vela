import SafariServices
import SwiftUI
import WebKit

/// Watch mode: mobile YouTube in an ad-blocking web view, with a slim browser toolbar.
struct VideoHomeView: View {
    let onExit: () -> Void
    /// Switches the app to Listen (after "Play in Listen").
    let onOpenListen: () -> Void
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var library: MusicLibrary
    @StateObject private var model: WatchModel
    @State private var showBlockerInfo = false
    @State private var showSendOptions = false
    @State private var sending = false
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("autoPiP") private var autoPiP = true

    /// `startURL`: open this page first (e.g. a YouTube search from Listen).
    init(startURL: URL? = nil, onExit: @escaping () -> Void, onOpenListen: @escaping () -> Void) {
        self.onExit = onExit
        self.onOpenListen = onOpenListen
        _model = StateObject(wrappedValue: WatchModel(start: startURL))
    }

    private enum SendAction { case play, playNext, add }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                WebViewContainer(active: model.webView, parked: model.parkedWebView)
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
        .confirmationDialog("Send to Listen", isPresented: $showSendOptions, titleVisibility: .visible) {
            Button("Play in Listen") { send(.play) }
            Button("Play Next in Listen") { send(.playNext) }
            Button("Add to Listen Library") { send(.add) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Plays this video's audio as a song. It's saved to your library as a streamed song.")
        }
        .alert("Ad blocking", isPresented: $showBlockerInfo) {
            Button(autoPiP ? "Turn Off Auto Picture in Picture" : "Turn On Auto Picture in Picture") { autoPiP.toggle() }
            Button("OK", role: .cancel) {}
        } message: {
            Text(blockerSummary)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            barButton("square.grid.2x2", label: "Switch mode") { onExit() }
            barButton("chevron.backward", label: "Back") { model.goBack() }
                .disabled(!model.canGoBack)
            barButton("house", label: "Home") { model.goHome() }
            barButton(sending ? "ellipsis" : "music.note.list", label: "Send to Listen",
                      tint: model.currentVideoID == nil ? .secondary : .listenAccent) {
                if model.currentVideoID == nil {
                    model.flash("Open a video to send it to Listen")
                } else {
                    showSendOptions = true
                }
            }
            .disabled(sending)
            barButton(model.isLoading ? "xmark" : "arrow.clockwise", label: model.isLoading ? "Stop" : "Reload") { model.reloadOrStop() }
            barButton(model.inPiP ? "pip.exit" : "pip.enter",
                      label: model.inPiP ? "Exit Picture in Picture" : "Picture in Picture",
                      tint: model.inPiP ? .watchAccent : (model.hasVideo ? .primary : .secondary)) { model.togglePiP() }
            Button { showBlockerInfo = true } label: {
                HStack(spacing: 3) {
                    Image(systemName: model.rulesActive ? "checkmark.shield.fill" : "shield")
                    if model.adsSkipped > 0 {
                        Text("\(model.adsSkipped)")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                    }
                }
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(model.rulesActive ? Color.watchAccent : Color.secondary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Ad blocking info")
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .background(.ultraThinMaterial)
    }

    /// Looks up the video's audio, links it into the library, then plays / queues it.
    private func send(_ action: SendAction) {
        guard let videoID = model.currentVideoID else { return }
        sending = true
        model.flash("Getting audio…")
        Task {
            defer { sending = false }
            do {
                let info = try await YouTubeAudio.resolve(videoID)
                let track = await library.addStream(info)
                switch action {
                case .play:
                    model.pauseVideo()
                    player.play([track], startAt: 0, shuffled: false)
                    onOpenListen()
                case .playNext:
                    player.playNext([track])
                    model.flash("Plays next in Listen")
                case .add:
                    model.flash("Added \u{201C}\(track.title)\u{201D} to Listen")
                }
            } catch {
                model.flash("Couldn't get audio: \(error.localizedDescription)")
            }
        }
    }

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

    private var blockerSummary: String {
        let rules = model.rulesActive
            ? "Ad and tracking requests are blocked before they load."
            : "The network filter didn't load, so only the in-page blocking is active."
        let skipped = model.adsSkipped == 0
            ? "No video ads have needed skipping this session."
            : "\(model.adsSkipped) video ad\(model.adsSkipped == 1 ? "" : "s") skipped this session."
        return "\(rules) Ad data is removed from videos before they play, promo cards and popups are hidden, and any ad that slips through is muted and skipped.\n\n\(skipped)"
    }
}

/// Hosts the on-screen page, plus the parked page (whose video is in PiP) hidden behind it.
/// The parked page has to stay in the view hierarchy or iOS would end its PiP.
private struct WebViewContainer: UIViewRepresentable {
    let active: WKWebView
    let parked: WKWebView?

    func makeUIView(context: Context) -> WebHostView {
        let host = WebHostView()
        host.backgroundColor = .black
        host.show(active: active, parked: parked)
        return host
    }

    func updateUIView(_ uiView: WebHostView, context: Context) {
        uiView.show(active: active, parked: parked)
    }
}

final class WebHostView: UIView {
    func show(active: WKWebView, parked: WKWebView?) {
        for view in subviews where view !== active && view !== parked {
            view.removeFromSuperview()
        }
        for view in [parked, active].compactMap({ $0 }) where view.superview !== self {
            view.frame = bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(view)
        }
        if let parked { sendSubviewToBack(parked) }
        bringSubviewToFront(active)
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
