import Combine
import SwiftUI
import WebKit

struct WebBookmark: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var url: URL
}

struct WebVisit: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var url: URL
    var date: Date
}

enum SearchEngine: String, CaseIterable, Identifiable {
    case duckDuckGo, google, bing, brave, startpage

    var id: String { rawValue }
    var label: String {
        switch self {
        case .duckDuckGo: return "DuckDuckGo"
        case .google: return "Google"
        case .bing: return "Bing"
        case .brave: return "Brave"
        case .startpage: return "Startpage"
        }
    }

    func url(for query: String) -> URL? {
        var parts: URLComponents?
        switch self {
        case .duckDuckGo: parts = URLComponents(string: "https://duckduckgo.com/")
        case .google: parts = URLComponents(string: "https://www.google.com/search")
        case .bing: parts = URLComponents(string: "https://www.bing.com/search")
        case .brave: parts = URLComponents(string: "https://search.brave.com/search")
        case .startpage: parts = URLComponents(string: "https://www.startpage.com/do/search")
        }
        parts?.queryItems = [URLQueryItem(name: "q", value: query)]
        return parts?.url
    }

    static var current: SearchEngine {
        SearchEngine(rawValue: UserDefaults.standard.string(forKey: "browseEngine") ?? "") ?? .duckDuckGo
    }
}

/// Owns Browse's web page: ad blocking, address bar, bookmarks, history and private browsing.
@MainActor
final class BrowseModel: NSObject, ObservableObject {
    @Published private(set) var webView: WKWebView
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var isLoading = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var url: URL?
    @Published private(set) var title = ""
    @Published private(set) var rulesActive = false
    @Published private(set) var isPrivate = false
    @Published private(set) var desktopSite = false
    /// The start page (favourites and recent sites) is showing instead of a website.
    @Published var showStart = true
    @Published var notice: String?

    @Published private(set) var bookmarks: [WebBookmark] = []
    @Published private(set) var history: [WebVisit] = []
    @Published private(set) var allowedSites: [String] = []

    /// A YouTube link was opened; Watch handles those.
    var onOpenYouTube: ((URL) -> Void)?

    private var rules: WKContentRuleList?
    private var bindings = Set<AnyCancellable>()
    private static let desktopAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    override init() {
        webView = Self.makeWebView(privately: false)
        super.init()
        bookmarks = Self.load([WebBookmark].self, key: "browseBookmarks") ?? Self.starterBookmarks
        history = Self.load([WebVisit].self, key: "browseHistory") ?? []
        allowedSites = UserDefaults.standard.stringArray(forKey: "browseAllowed") ?? []
        attach(webView)
        reloadRules()
    }

    static let starterBookmarks = [
        WebBookmark(title: "Wikipedia", url: URL(string: "https://en.m.wikipedia.org/")!),
        WebBookmark(title: "Reddit", url: URL(string: "https://www.reddit.com/")!),
        WebBookmark(title: "Hacker News", url: URL(string: "https://news.ycombinator.com/")!),
        WebBookmark(title: "Weather", url: URL(string: "https://weather.com/")!),
    ]

    // MARK: Web view

    private static func makeWebView(privately: Bool) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.websiteDataStore = privately ? .nonPersistent() : .default()
        config.applicationNameForUserAgent = "Version/18.0 Mobile/15E148 Safari/604.1"
        config.userContentController.addUserScript(
            WKUserScript(source: WebBlocker.unlockScrollScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let view = WKWebView(frame: .zero, configuration: config)
        view.allowsBackForwardNavigationGestures = true
        view.isFindInteractionEnabled = true
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.backgroundColor = .black
        let refresh = UIRefreshControl()
        refresh.tintColor = .white
        view.scrollView.refreshControl = refresh
        return view
    }

    private func attach(_ view: WKWebView) {
        view.navigationDelegate = self
        view.uiDelegate = self
        view.scrollView.refreshControl?.addTarget(self, action: #selector(pulledToRefresh), for: .valueChanged)
        if let rules { view.configuration.userContentController.add(rules) }
        if desktopSite { view.customUserAgent = Self.desktopAgent }

        bindings.removeAll()
        view.publisher(for: \.canGoBack).sink { [weak self] v in Task { @MainActor in self?.canGoBack = v } }.store(in: &bindings)
        view.publisher(for: \.canGoForward).sink { [weak self] v in Task { @MainActor in self?.canGoForward = v } }.store(in: &bindings)
        view.publisher(for: \.isLoading).sink { [weak self] v in Task { @MainActor in self?.isLoading = v } }.store(in: &bindings)
        view.publisher(for: \.estimatedProgress).sink { [weak self] v in Task { @MainActor in self?.progress = v } }.store(in: &bindings)
        view.publisher(for: \.url).sink { [weak self] v in Task { @MainActor in self?.url = v } }.store(in: &bindings)
        view.publisher(for: \.title).sink { [weak self] v in Task { @MainActor in self?.title = v ?? "" } }.store(in: &bindings)
    }

    @objc private func pulledToRefresh() {
        webView.reload()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.webView.scrollView.refreshControl?.endRefreshing()
        }
    }

    /// Recompiles the blocker (after the allowed list or cookie setting changes) and applies it.
    func reloadRules() {
        let hideCookies = UserDefaults.standard.object(forKey: "browseHideCookies") as? Bool ?? true
        WebBlocker.loadRules(allowed: allowedSites, hideCookieBanners: hideCookies) { [weak self] list in
            guard let self else { return }
            let content = self.webView.configuration.userContentController
            content.removeAllContentRuleLists()
            if let list {
                content.add(list)
                self.rules = list
            }
            self.rulesActive = list != nil
            if !self.showStart { self.webView.reload() }
        }
    }

    // MARK: Navigation

    /// Address bar input: a web address, or words to search for.
    func go(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let url = Self.address(from: text) {
            open(url)
        } else if let url = SearchEngine.current.url(for: text) {
            open(url)
        }
    }

    static func isYouTube(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com")
    }

    static func address(from text: String) -> URL? {
        if text.contains(" ") { return nil }
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil {
            return url
        }
        // "example.com" or "example.com/page": looks like a site name.
        let host = text.split(separator: "/").first.map(String.init) ?? text
        guard host.contains("."), let last = host.split(separator: ".").last, last.count >= 2 else { return nil }
        let isName = last.allSatisfy { $0.isLetter }
        let isNumbers = host.allSatisfy { $0.isNumber || $0 == "." || $0 == ":" }
        guard isName || isNumbers else { return nil }
        return URL(string: "https://" + text)
    }

    func open(_ url: URL) {
        if Self.isYouTube(url), let onOpenYouTube {
            onOpenYouTube(url)
            return
        }
        showStart = false
        webView.load(URLRequest(url: url))
    }

    func goBack() {
        if webView.canGoBack { webView.goBack() } else { showStart = true }
    }
    func goForward() {
        if showStart, webView.url != nil { showStart = false } else { webView.goForward() }
    }
    func reloadOrStop() {
        if isLoading { webView.stopLoading() } else { webView.reload() }
    }
    func goStart() { showStart = true }

    func findInPage() {
        webView.findInteraction?.presentFindNavigator(showingReplace: false)
    }

    func toggleDesktopSite() {
        desktopSite.toggle()
        webView.customUserAgent = desktopSite ? Self.desktopAgent : nil
        webView.reload()
        flash(desktopSite ? "Desktop site" : "Mobile site")
    }

    /// Private browsing: a fresh page with nothing saved (no cookies, no history).
    func setPrivate(_ on: Bool) {
        guard on != isPrivate else { return }
        let current = showStart ? nil : webView.url
        webView.stopLoading()
        isPrivate = on
        webView = Self.makeWebView(privately: on)
        attach(webView)
        if let current, !on { webView.load(URLRequest(url: current)) } else { showStart = true }
        flash(on ? "Private browsing on" : "Private browsing off")
    }

    // MARK: Site blocking

    var currentSite: String? {
        guard let host = url?.host?.lowercased() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    var blockingOnCurrentSite: Bool {
        guard let site = currentSite else { return true }
        return !allowedSites.contains { site == $0 || site.hasSuffix("." + $0) }
    }

    func toggleBlockingOnCurrentSite() {
        guard let site = currentSite else { return }
        if blockingOnCurrentSite {
            allowedSites.append(site)
            flash("Ads allowed on \(site)")
        } else {
            allowedSites.removeAll { site == $0 || site.hasSuffix("." + $0) }
            flash("Blocking ads on \(site)")
        }
        UserDefaults.standard.set(allowedSites, forKey: "browseAllowed")
        reloadRules()
    }

    func removeAllowed(_ site: String) {
        allowedSites.removeAll { $0 == site }
        UserDefaults.standard.set(allowedSites, forKey: "browseAllowed")
        reloadRules()
    }

    // MARK: Bookmarks and history

    var isBookmarked: Bool {
        guard let url else { return false }
        return bookmarks.contains { $0.url == url }
    }

    func toggleBookmark() {
        guard let url, !showStart else { return }
        if let i = bookmarks.firstIndex(where: { $0.url == url }) {
            bookmarks.remove(at: i)
            flash("Removed from Favourites")
        } else {
            bookmarks.append(WebBookmark(title: title.isEmpty ? (url.host ?? url.absoluteString) : title, url: url))
            flash("Added to Favourites")
        }
        save(bookmarks, key: "browseBookmarks")
    }

    func removeBookmark(_ bookmark: WebBookmark) {
        bookmarks.removeAll { $0.id == bookmark.id }
        save(bookmarks, key: "browseBookmarks")
    }

    func clearHistory() {
        history = []
        save(history, key: "browseHistory")
    }

    /// Clears history, cookies, sign-ins and caches for every site.
    func clearAllData() {
        clearHistory()
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                modifiedSince: .distantPast) {}
        flash("Browsing data cleared")
    }

    /// Recent sites for the start page: newest first, one entry per address.
    var recentSites: [WebVisit] {
        var seen = Set<String>()
        return history.filter { seen.insert($0.url.host ?? $0.url.absoluteString).inserted }.prefix(12).map { $0 }
    }

    fileprivate func record() {
        guard !isPrivate, let url = webView.url, ["http", "https"].contains(url.scheme ?? "") else { return }
        let visit = WebVisit(title: webView.title ?? url.host ?? "", url: url, date: Date())
        if history.first?.url == url {
            history[0] = visit
        } else {
            history.insert(visit, at: 0)
            if history.count > 300 { history.removeLast(history.count - 300) }
        }
        save(history, key: "browseHistory")
    }

    func flash(_ text: String) {
        notice = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if self?.notice == text { self?.notice = nil }
        }
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }
}

extension BrowseModel: WKNavigationDelegate {
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        let scheme = url.scheme?.lowercased() ?? ""
        if ["http", "https", "about", "blob", "data", "file"].contains(scheme) {
            if navigationAction.targetFrame?.isMainFrame ?? true,
               navigationAction.navigationType == .linkActivated,
               Self.isYouTube(url), let onOpenYouTube {
                onOpenYouTube(url)
                return .cancel
            }
            return .allow
        }
        // mailto:, tel:, maps and app links: hand to iOS, but only when tapped.
        if navigationAction.navigationType == .linkActivated {
            await UIApplication.shared.open(url)
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        record()
    }
}

extension BrowseModel: WKUIDelegate {
    /// New-window links open in the same page. (Pages can't open windows by themselves:
    /// WebKit only asks here after a tap, so script pop-ups never appear.)
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }
}
