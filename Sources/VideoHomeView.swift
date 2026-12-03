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
                WebViewContainer(active: model.webView, parked: model.parkedWebView, capture: model.captureWebView)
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
                if let fraction = model.captureProgress {
                    Text("Saving audio\u{2026} \(Int(fraction * 100))%")
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 14)
                } else if let notice = model.notice {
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

    /// Gets the video's audio into Listen, then plays / queues it. Tries, in order:
    /// 1. the audio Watch's own player is streaming: downloaded, converted and saved as a real song;
    /// 2. the stream the video element plays (HLS), streamed in Listen;
    /// 3. asking YouTube directly (can hit "confirm you're not a bot" on some connections).
    private func send(_ action: SendAction) {
        guard let videoID = model.currentVideoID else { return }
        sending = true
        model.flash("Getting audio…")
        let watch = model
        Task {
            defer { sending = false }
            var track: Track?
            var how = ""
            var lastError: Error?
            let page = await watch.pageAudio()
            let pageMatches = page?.videoID == videoID

            // 1. Record the audio YouTube's own player feeds to the phone (hidden page, 16x, muted).
            do {
                let captured = try await watch.captureAudio(videoID: videoID)
                let audio = DashRemuxer.isFragmented(captured.data) ? try DashRemuxer.convert(captured.data) : captured.data
                track = try await library.addDownloaded(
                    audio, videoID: videoID,
                    title: captured.title.isEmpty ? (page?.title ?? "") : captured.title,
                    channel: captured.author.isEmpty ? (page?.author ?? "") : captured.author,
                    duration: captured.duration
                )
                how = "saved to your phone"
            } catch {
                lastError = error
            }

            if track == nil, pageMatches, let page, let stream = page.stream {
                let info = YouTubeAudio.Info(videoID: videoID, title: page.title, author: page.author,
                                             duration: page.duration, source: .hls(stream), userAgent: page.userAgent)
                player.useStream(stream, userAgent: page.userAgent, for: videoID)
                track = await library.addStream(info)
                how = "streams via Watch"
            }

            if track == nil {
                do {
                    let info = try await YouTubeAudio.resolve(videoID)
                    track = await library.addStream(info)
                    how = "streams from YouTube"
                } catch {
                    lastError = lastError ?? error
                }
            }

            guard let track else {
                watch.flash("Couldn't get audio: \(lastError?.localizedDescription ?? "unknown error")")
                return
            }
            switch action {
            case .play:
                watch.pauseVideo()
                player.play([track], startAt: 0, shuffled: false)
                onOpenListen()
            case .playNext:
                player.playNext([track])
                watch.flash("Plays next in Listen (\(how))")
            case .add:
                watch.flash("Added to Listen (\(how))")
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
