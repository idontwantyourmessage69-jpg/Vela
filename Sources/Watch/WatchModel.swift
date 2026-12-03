import Combine
import WebKit

/// Owns the Watch-mode web views: ad blocking, navigation rules, popup blocking, PiP, and
/// messages from the page script.
///
/// Usually there's one web view. When a playing video is dragged down, its page is *parked*:
/// it stays alive behind the scenes (so the video keeps playing in PiP) while a fresh page
/// shows YouTube home in front. Restoring from PiP brings the parked page back; closing the
/// PiP window throws it away.
@MainActor
final class WatchModel: NSObject, ObservableObject {
    static let home = URL(string: "https://m.youtube.com/")!

    /// The page on screen.
    @Published private(set) var webView: WKWebView
    /// The page whose video is floating in PiP after a drag-down, if any.
    @Published private(set) var parkedWebView: WKWebView?

    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var isLoading = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var adsSkipped = 0
    @Published private(set) var rulesActive = false
    /// A non-YouTube link the user tapped; shown in a Safari sheet instead of leaving the app's YouTube view.
    @Published var externalURL: URL?
    /// Video state of the on-screen page (drives the PiP button and auto-PiP).
    @Published private(set) var hasVideo = false
    @Published private(set) var videoPlaying = false
    /// True while any video (on-screen or parked) is in PiP.
    @Published private(set) var inPiP = false
    /// Short message to flash on screen (e.g. "Start a video first").
    @Published var notice: String?
    /// The YouTube video open on screen, if any (enables "Send to Listen").
    @Published private(set) var currentVideoID: String?
    /// Hidden page saving a video's audio (kept in the view hierarchy so its player runs).
    @Published private(set) var captureWebView: WKWebView?
    /// 0...1 while saving audio, nil otherwise.
    @Published private(set) var captureProgress: Double?

    private var captureChunks: [Int: Data] = [:]
    private var captureContinuation: CheckedContinuation<CapturedAudio, Error>?

    /// Called when a video starts playing (used to pause music).
    var onVideoPlay: (() -> Void)?

    /// Set when PiP was started automatically on leaving the app, so it can be undone on return.
    private var autoStartedPiP = false
    /// When the current parked page was set aside (to tell a user's ✕ from PiP failing to stick).
    private var parkedAt = Date.distantPast
    private let configuration: WKWebViewConfiguration
    private var bindings = Set<AnyCancellable>()

    /// `start`: page to open first (e.g. search results from Listen); YouTube home if nil.
    init(start: URL? = nil) {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .default()   // keeps you signed in between launches
        // Identify as Safari so Google sign-in and YouTube treat this like the real browser.
        config.applicationNameForUserAgent = "Version/18.0 Mobile/15E148 Safari/604.1"

        let content = WKUserContentController()
        content.addUserScript(WKUserScript(source: AdBlocker.pageScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController = content

        configuration = config
        webView = Self.makeWebView(config)
        super.init()

        content.add(ScriptMessageProxy(self), name: "vela")
        attach(webView)

        // Load YouTube only once the network rules are in place, so the first page is filtered too.
        AdBlocker.loadRules { [weak self] list in
            guard let self else { return }
            if let list {
                content.add(list)
                self.rulesActive = true
            }
            self.webView.load(URLRequest(url: start ?? Self.home))
        }
    }

    private static func makeWebView(_ configuration: WKWebViewConfiguration) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.allowsBackForwardNavigationGestures = true
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.backgroundColor = .black
        view.overrideUserInterfaceStyle = .dark
        let refresh = UIRefreshControl()
        refresh.tintColor = .white
        view.scrollView.refreshControl = refresh
        return view
    }

    /// Makes `view` the on-screen page: delegates, pull-to-refresh, and toolbar state follow it.
    private func attach(_ view: WKWebView) {
        view.navigationDelegate = self
        view.uiDelegate = self
        view.scrollView.refreshControl?.addTarget(self, action: #selector(pulledToRefresh), for: .valueChanged)

        bindings.removeAll()
        view.publisher(for: \.canGoBack).sink { [weak self] value in
            Task { @MainActor in self?.canGoBack = value }
        }.store(in: &bindings)
        view.publisher(for: \.canGoForward).sink { [weak self] value in
            Task { @MainActor in self?.canGoForward = value }
        }.store(in: &bindings)
        view.publisher(for: \.isLoading).sink { [weak self] value in
            Task { @MainActor in self?.isLoading = value }
        }.store(in: &bindings)
        view.publisher(for: \.estimatedProgress).sink { [weak self] value in
            Task { @MainActor in self?.progress = value }
        }.store(in: &bindings)
        view.publisher(for: \.url).sink { [weak self] url in
            let videoID = YouTubeAudio.videoID(from: url)
            Task { @MainActor in self?.currentVideoID = videoID }
        }.store(in: &bindings)

        hasVideo = false
        videoPlaying = false
    }

    // MARK: - Toolbar actions

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func goHome() { webView.load(URLRequest(url: Self.home)) }

    func reloadOrStop() {
        if webView.isLoading { webView.stopLoading() } else { webView.reload() }
    }

    func pauseVideo() {
        for view in [webView, parkedWebView].compactMap({ $0 }) {
            pauseAll(in: view)
        }
    }

    private func pauseAll(in view: WKWebView) {
        view.evaluateJavaScript("document.querySelectorAll('video').forEach(v => v.pause()); 0", completionHandler: nil)
    }

    @objc private func pulledToRefresh() {
        webView.reload()
        webView.scrollView.refreshControl?.endRefreshing()
    }

    // MARK: - Audio for Send to Listen

    /// What the page's own player is using for the open video.
    struct PageAudio {
        let videoID: String
        /// Audio-only DASH URL the player fetched (download + convert to save it).
        let capture: URL?
        /// Direct stream (HLS / progressive) the video element plays, if not a blob.
        let stream: URL?
        let title: String
        let author: String
        let duration: Double
        let userAgent: String
    }

    func pageAudio() async -> PageAudio? {
        let js = "(window.__velaAudioSource ? window.__velaAudioSource() : '')"
        let text: String = await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(js) { result, _ in
                continuation.resume(returning: result as? String ?? "")
            }
        }
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let videoID = json["videoId"] as? String, !videoID.isEmpty else { return nil }
        func url(_ key: String) -> URL? {
            guard let s = json[key] as? String, !s.isEmpty else { return nil }
            return URL(string: s)
        }
        return PageAudio(
            videoID: videoID,
            capture: url("capture"),
            stream: url("stream"),
            title: json["title"] as? String ?? "",
            author: json["author"] as? String ?? "",
            duration: Double(json["length"] as? String ?? "") ?? 0,
            userAgent: json["userAgent"] as? String ?? ""
        )
    }

    // MARK: - Saving audio through YouTube's own player

    struct CapturedAudio {
        let data: Data
        let title: String
        let author: String
        let duration: Double
    }

    enum CaptureFailure: LocalizedError {
        case failed(String)
        var errorDescription: String? {
            if case .failed(let reason) = self { return reason }
            return nil
        }
    }

    /// Opens the video in a hidden page that plays it muted at 16x and records the audio the
    /// player feeds to the phone. Uses your normal YouTube session, so it passes YouTube's checks.
    func captureAudio(videoID: String) async throws -> CapturedAudio {
        guard captureWebView == nil else { throw CaptureFailure.failed("Already saving another song.") }
        let view = Self.makeWebView(configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        captureChunks = [:]
        captureProgress = 0
        captureWebView = view

        return try await withCheckedThrowingContinuation { continuation in
            captureContinuation = continuation
            view.load(URLRequest(url: URL(string: "https://m.youtube.com/watch?v=\(videoID)#vela-capture")!))
            // Safety net in case the page never reports back (only for this save).
            Task { @MainActor [weak self, weak view] in
                try? await Task.sleep(nanoseconds: 330_000_000_000)
                guard let self, let view, self.captureWebView === view else { return }
                self.finishCapture(.failure(CaptureFailure.failed("Saving took too long.")))
            }
        }
    }

    private func finishCapture(_ result: Result<CapturedAudio, Error>) {
        guard let continuation = captureContinuation else { return }
        captureContinuation = nil
        if let view = captureWebView {
            pauseAll(in: view)
            view.stopLoading()
        }
        captureWebView = nil
        captureProgress = nil
        captureChunks = [:]
        continuation.resume(with: result)
    }

    private func handleCapture(_ message: [String: Any], type: String) {
        switch type {
        case "captureProgress":
            if let fraction = message["fraction"] as? Double { captureProgress = fraction }
        case "captureChunk":
            if let index = message["index"] as? Int, let text = message["data"] as? String,
               let data = Data(base64Encoded: text) {
                captureChunks[index] = data
            }
        case "captureDone":
            let count = message["chunks"] as? Int ?? 0
            var audio = Data()
            for i in 0..<count {
                guard let part = captureChunks[i] else {
                    finishCapture(.failure(CaptureFailure.failed("Part of the audio went missing.")))
                    return
                }
                audio.append(part)
            }
            guard !audio.isEmpty else {
                finishCapture(.failure(CaptureFailure.failed("YouTube's player didn't load any audio.")))
                return
            }
            finishCapture(.success(CapturedAudio(
                data: audio,
                title: message["title"] as? String ?? "",
                author: message["author"] as? String ?? "",
                duration: Double(message["length"] as? String ?? "") ?? 0
            )))
        case "captureFailed":
            finishCapture(.failure(CaptureFailure.failed(message["reason"] as? String ?? "Saving failed.")))
        default:
            break   // the hidden page's other chatter (video state, ads) is ignored
        }
    }

    // MARK: - Picture in Picture

    func togglePiP() {
        if let parked = parkedWebView {
            // Leaving PiP from the parked page brings it back on screen (see parkedLeftPiP).
            runPiP("exit", in: parked) { _ in }
            return
        }
        runPiP("toggle", in: webView) { [weak self] result in
            switch result {
            case "no-video": self?.flash("Start a video first")
            case "unsupported", "error": self?.flash("Picture in Picture isn't available for this video")
            default: break
            }
        }
    }

    /// Drag-down on a playing video: float it in PiP and show YouTube home in a fresh page.
    func minimizeToPiP() {
        guard parkedWebView == nil else { return }
        let videoPage = webView
        runPiP("enter", in: videoPage) { [weak self] result in
            guard let self else { return }
            guard result == "pip" else {
                if result != "no-video" { self.flash("Picture in Picture isn't available for this video") }
                return
            }
            self.autoStartedPiP = false
            self.parkedWebView = videoPage
            self.parkedAt = Date()
            self.inPiP = true
            let fresh = Self.makeWebView(self.configuration)
            self.webView = fresh
            self.attach(fresh)
            fresh.load(URLRequest(url: Self.home))
        }
    }

    /// The app is about to leave the screen: float the playing video so it keeps going.
    func appWillResign() {
        guard parkedWebView == nil, videoPlaying, !inPiP else { return }
        runPiP("enter", in: webView) { [weak self] result in
            if result == "pip" { self?.autoStartedPiP = true }
        }
    }

    /// Back in the app: if PiP was started automatically, put the video back in the page.
    func appDidBecomeActive() {
        guard autoStartedPiP else { return }
        autoStartedPiP = false
        runPiP("exit", in: webView) { _ in }
    }

    private func runPiP(_ mode: String, in view: WKWebView, completion: @escaping @MainActor (String) -> Void) {
        // evaluateJavaScript counts as a user gesture, which WebKit requires for PiP.
        view.evaluateJavaScript("(window.__velaPiP ? window.__velaPiP('\(mode)') : 'no-video')") { result, _ in
            let text = result as? String ?? "error"
            Task { @MainActor in completion(text) }
        }
    }

    /// The parked video left PiP: the restore button (still playing) brings its page back;
    /// the close button (paused) discards it. Wait a moment so the pause has registered.
    private func parkedLeftPiP() {
        guard let parked = parkedWebView else { return }
        // PiP ending within a couple of seconds wasn't the user closing it; never lose the video.
        if Date().timeIntervalSince(parkedAt) < 2.5 {
            restoreParked()
            webView.evaluateJavaScript("(() => { const v = document.querySelector('video'); if (v) v.play(); return 0; })()", completionHandler: nil)
            flash("Picture in Picture was interrupted")
            return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            parked.evaluateJavaScript("(window.__velaVideoState ? window.__velaVideoState() : 'none')") { result, _ in
                let state = result as? String ?? "none"
                Task { @MainActor in
                    guard let self, self.parkedWebView === parked else { return }
                    if state == "playing" { self.restoreParked() } else { self.discardParked() }
                }
            }
        }
    }

    private func restoreParked() {
        guard let parked = parkedWebView else { return }
        let browsing = webView
        parkedWebView = nil
        inPiP = false
        pauseAll(in: browsing)
        browsing.stopLoading()
        webView = parked
        attach(parked)
        hasVideo = true
        videoPlaying = true
    }

    private func discardParked() {
        guard let parked = parkedWebView else { return }
        pauseAll(in: parked)
        parkedWebView = nil
        inPiP = false
    }

    func flash(_ text: String) {
        notice = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if self?.notice == text { self?.notice = nil }
        }
    }

    // MARK: - Messages from the page script

    fileprivate func handle(_ body: Any, from source: WKWebView?) {
        guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
        if let capture = captureWebView, source === capture {
            handleCapture(message, type: type)
            return
        }
        let fromParked = source != nil && source === parkedWebView
        let fromScreen = source == nil || source === webView

        switch type {
        case "adSkipped":
            adsSkipped += 1

        case "videoPlay":
            guard fromScreen else { return }
            // Muted previews in the feed don't count; only a real video you opened does.
            let muted = message["muted"] as? Bool ?? false
            let mainVideo = message["main"] as? Bool ?? true
            guard !muted, mainVideo else { return }
            // Starting something new replaces the floating video.
            if parkedWebView != nil { discardParked() }
            onVideoPlay?()

        case "videoState":
            let pip = message["pip"] as? Bool ?? false
            if fromParked {
                if !pip { parkedLeftPiP() }
                return
            }
            guard fromScreen else { return }
            hasVideo = message["present"] as? Bool ?? false
            videoPlaying = message["playing"] as? Bool ?? false
            if parkedWebView == nil { inPiP = pip }
            if !pip { autoStartedPiP = false }

        case "dragDown":
            guard fromScreen else { return }
            minimizeToPiP()

        default:
            break
        }
    }

    // MARK: - Which sites stay in the YouTube view

    static func isYouTubeOrGoogle(_ host: String) -> Bool {
        let host = host.lowercased()
        let suffixes = ["youtube.com", "youtu.be", "youtube-nocookie.com", "ytimg.com", "ggpht.com",
                        "googlevideo.com", "gstatic.com", "googleusercontent.com", "googleapis.com"]
        if suffixes.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        // google.com, google.co.uk, accounts.google.de … (sign-in and consent pages)
        return host == "google.com" || host.hasSuffix(".google.com") || host.contains("google.")
    }
}

extension WatchModel: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        let scheme = url.scheme?.lowercased() ?? ""

        // "Open in the YouTube app" links (vnd.youtube://, intent://, youtube://): stay here.
        guard ["http", "https", "about", "blob", "data"].contains(scheme) else { return .cancel }

        // Tapped links to other websites open in a Safari sheet, so the YouTube view stays put.
        if navigationAction.targetFrame?.isMainFrame ?? true,
           navigationAction.navigationType == .linkActivated,
           let host = url.host, !Self.isYouTubeOrGoogle(host) {
            externalURL = url
            return .cancel
        }
        return .allow
    }
}

extension WatchModel: WKUIDelegate {
    /// Pop-up windows: YouTube links load in place, anything else is blocked.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, let host = url.host, Self.isYouTubeOrGoogle(host),
           navigationAction.navigationType == .linkActivated {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}

/// WKUserContentController holds its handlers strongly; this proxy avoids a retain cycle with the model.
@MainActor
private final class ScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var model: WatchModel?

    init(_ model: WatchModel) {
        self.model = model
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        model?.handle(message.body, from: message.webView)
    }
}
