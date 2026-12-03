import Combine
import WebKit

/// Owns the Watch-mode web view: ad blocking, navigation rules, popup blocking, and
/// messages from the page script.
@MainActor
final class WatchModel: NSObject, ObservableObject {
    static let home = URL(string: "https://m.youtube.com/")!

    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var isLoading = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var adsSkipped = 0
    @Published private(set) var rulesActive = false
    /// A non-YouTube link the user tapped; shown in a Safari sheet instead of leaving the app's YouTube view.
    @Published var externalURL: URL?
    /// Video state reported by the page (drives the PiP button and auto-PiP).
    @Published private(set) var hasVideo = false
    @Published private(set) var videoPlaying = false
    @Published private(set) var inPiP = false
    /// Short message to flash on screen (e.g. "Start a video first").
    @Published var notice: String?

    /// Set when PiP was started automatically on leaving the app, so it can be undone on return.
    private var autoStartedPiP = false

    /// Called when a video starts playing (used to pause music).
    var onVideoPlay: (() -> Void)?

    let webView: WKWebView
    private let refreshControl = UIRefreshControl()

    override init() {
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

        webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        super.init()

        content.add(ScriptMessageProxy(self), name: "vela")
        webView.navigationDelegate = self
        webView.uiDelegate = self

        refreshControl.tintColor = .white
        refreshControl.addTarget(self, action: #selector(pulledToRefresh), for: .valueChanged)
        webView.scrollView.refreshControl = refreshControl

        webView.publisher(for: \.canGoBack).receive(on: RunLoop.main).assign(to: &$canGoBack)
        webView.publisher(for: \.canGoForward).receive(on: RunLoop.main).assign(to: &$canGoForward)
        webView.publisher(for: \.isLoading).receive(on: RunLoop.main).assign(to: &$isLoading)
        webView.publisher(for: \.estimatedProgress).receive(on: RunLoop.main).assign(to: &$progress)

        // Load YouTube only once the network rules are in place, so the first page is filtered too.
        AdBlocker.loadRules { [weak self] list in
            guard let self else { return }
            if let list {
                content.add(list)
                self.rulesActive = true
            }
            self.webView.load(URLRequest(url: Self.home))
        }
    }

    // MARK: - Toolbar actions

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func goHome() { webView.load(URLRequest(url: Self.home)) }

    func reloadOrStop() {
        if webView.isLoading { webView.stopLoading() } else { webView.reload() }
    }

    func pauseVideo() {
        webView.evaluateJavaScript("document.querySelectorAll('video').forEach(v => v.pause())", completionHandler: nil)
    }

    @objc private func pulledToRefresh() {
        webView.reload()
        refreshControl.endRefreshing()
    }

    // MARK: - Picture in Picture

    func togglePiP() {
        runPiP("toggle") { [weak self] result in
            switch result {
            case "no-video": self?.flash("Start a video first")
            case "unsupported", "error": self?.flash("Picture in Picture isn't available for this video")
            default: break
            }
        }
    }

    /// The app is about to leave the screen: float the playing video so it keeps going.
    func appWillResign() {
        guard videoPlaying, !inPiP else { return }
        runPiP("enter") { [weak self] result in
            if result == "pip" { self?.autoStartedPiP = true }
        }
    }

    /// Back in the app: if PiP was started automatically, put the video back in the page.
    func appDidBecomeActive() {
        guard autoStartedPiP else { return }
        autoStartedPiP = false
        runPiP("exit") { _ in }
    }

    private func runPiP(_ mode: String, completion: @escaping @MainActor (String) -> Void) {
        // evaluateJavaScript counts as a user gesture, which WebKit requires for PiP.
        webView.evaluateJavaScript("(window.__velaPiP ? window.__velaPiP('\(mode)') : 'no-video')") { result, _ in
            let text = result as? String ?? "error"
            Task { @MainActor in completion(text) }
        }
    }

    private func flash(_ text: String) {
        notice = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if self?.notice == text { self?.notice = nil }
        }
    }

    fileprivate func handle(_ body: Any) {
        guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
        switch type {
        case "adSkipped":
            adsSkipped += 1
        case "videoPlay":
            onVideoPlay?()
        case "videoState":
            hasVideo = message["present"] as? Bool ?? false
            videoPlaying = message["playing"] as? Bool ?? false
            inPiP = message["pip"] as? Bool ?? false
            if !inPiP { autoStartedPiP = false }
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
        model?.handle(message.body)
    }
}
