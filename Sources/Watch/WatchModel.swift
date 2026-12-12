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
    @Published private(set) var sponsorsSkipped = 0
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
    /// The playlist / album open on screen, if any (offers "Save Whole Playlist").
    @Published private(set) var currentPlaylistID: String?
    /// YouTube's own search button was tapped on a video page: show Vela's search instead,
    /// so the video keeps playing.
    @Published var showSearch = false


    /// Called when a video starts playing (used to pause music).
    var onVideoPlay: (() -> Void)?

    /// Set when PiP was started automatically on leaving the app, so it can be undone on return.
    private var autoStartedPiP = false
    /// Auto-PiP waiting to see whether the app is going home or the screen is locking.
    private var pendingAutoPiP: Task<Void, Never>?
    /// Set after a screen lock with a video playing; the page is checked for stuck PiP / full screen on return.
    private var needsRecovery = false
    private var lockObserver: NSObjectProtocol?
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
        // SponsorBlock settings first, so the page script sees them.
        content.addUserScript(WKUserScript(source: SponsorCategory.pageSettingsScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.addUserScript(WKUserScript(source: AdBlocker.pageScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController = content

        configuration = config
        webView = Self.makeWebView(config)
        super.init()

        content.add(ScriptMessageProxy(self), name: "vela")
        attach(webView)

        LockMonitor.start()
        lockObserver = NotificationCenter.default.addObserver(forName: LockMonitor.didLock, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.deviceLocked() }
        }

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
            let listID = Self.playlistID(from: url)
            Task { @MainActor in
                self?.currentVideoID = videoID
                self?.currentPlaylistID = listID
            }
        }.store(in: &bindings)

        hasVideo = false
        videoPlaying = false
    }

    /// Pushes changed SponsorBlock settings into open pages (new pages get them at load).
    func applySponsorBlockSettings() {
        let js = SponsorCategory.pageSettingsScript + " if (window.__velaSBReset) window.__velaSBReset(); if (window.__velaApplyShorts) window.__velaApplyShorts(); 0"
        for view in [webView, parkedWebView].compactMap({ $0 }) {
            view.evaluateJavaScript(js, completionHandler: nil)
        }
        // New pages pick up the settings from a fresh copy of the start-of-page script.
        let content = configuration.userContentController
        let scripts = content.userScripts
        content.removeAllUserScripts()
        content.addUserScript(WKUserScript(source: SponsorCategory.pageSettingsScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        for script in scripts where !script.source.hasPrefix("window.__velaSponsorBlock") {
            content.addUserScript(script)
        }
    }

    /// Opens a page (e.g. a search from Listen) in the existing Watch page.
    func open(_ url: URL) {
        webView.load(URLRequest(url: url))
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
    /// Waits a moment first: if the screen is being *locked* (not swiped home), PiP isn't allowed
    /// and attempting it can leave the page stuck, so it's skipped.
    func appWillResign() {
        guard parkedWebView == nil, videoPlaying, !inPiP else { return }
        pendingAutoPiP?.cancel()
        pendingAutoPiP = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard let self, !Task.isCancelled else { return }
            if LockMonitor.lockedRecently {
                self.needsRecovery = true
                return
            }
            self.runPiP("enter", in: self.webView) { [weak self] result in
                if result == "pip" { self?.autoStartedPiP = true }
            }
        }
    }

    /// The screen locked: cancel any pending auto-PiP and undo one that already started.
    private func deviceLocked() {
        pendingAutoPiP?.cancel()
        pendingAutoPiP = nil
        if autoStartedPiP || videoPlaying {
            needsRecovery = true
            recoverPage()
        }
    }

    /// Back in the app: put an auto-started PiP back in the page, and clear any stuck PiP /
    /// full-screen state left over from locking the phone.
    func appDidBecomeActive() {
        pendingAutoPiP?.cancel()
        pendingAutoPiP = nil
        guard autoStartedPiP || needsRecovery else { return }
        autoStartedPiP = false
        needsRecovery = false
        recoverPage()
    }

    private func recoverPage() {
        webView.evaluateJavaScript("(window.__velaRecover ? window.__velaRecover() : 0)", completionHandler: nil)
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
        let fromParked = source != nil && source === parkedWebView
        let fromScreen = source == nil || source === webView

        switch type {
        case "adSkipped":
            adsSkipped += 1

        case "sponsorSkipped":
            guard fromScreen else { return }
            sponsorsSkipped += 1
            flash("Skipped \(SponsorCategory.name(for: message["category"] as? String ?? ""))")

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

        case "openSearch":
            guard fromScreen else { return }
            showSearch = true

        default:
            break
        }
    }

    /// `list=` from a watch or playlist link. Endless auto-generated mixes (RD…) and private
    /// lists (Watch Later, Liked) are left out.
    nonisolated static func playlistID(from url: URL?) -> String? {
        guard let url, let host = url.host?.lowercased(), host.hasSuffix("youtube.com"),
              let list = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "list" })?.value,
              !list.isEmpty, !list.hasPrefix("RD"), list != "WL", list != "LL" else { return nil }
        return list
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
    /// iOS can kill a page's process while the app is in the background; reload instead of showing a dead page.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Diagnostics.log("The Watch page stopped (iOS closed its process) and was reloaded", area: "Watch")
        webView.reload()
    }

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
