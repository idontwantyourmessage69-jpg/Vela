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

/// One open page.
@MainActor
final class BrowseTab: Identifiable {
    let id = UUID()
    let webView: WKWebView
    /// Private tabs keep no history, and their cookies and sign-ins vanish once the last one closes.
    let isPrivate: Bool
    /// Showing the start page (favourites) instead of a website.
    var showStart = true
    /// Picture of the page for the tab switcher.
    var snapshot: UIImage?

    init(webView: WKWebView, isPrivate: Bool) {
        self.webView = webView
        self.isPrivate = isPrivate
    }

    var title: String {
        if showStart { return "Start Page" }
        return webView.title.flatMap { $0.isEmpty ? nil : $0 } ?? webView.url?.host ?? "Loading…"
    }
}

/// Owns Browse: tabs, ad blocking, address bar, bookmarks and history.
/// Private by default: tabs share a throwaway data store, and every visit to Browse starts fresh.
@MainActor
final class BrowseModel: NSObject, ObservableObject {
    @Published private(set) var tabs: [BrowseTab] = []
    @Published private(set) var currentID: UUID?

    // State of the tab on screen.
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var isLoading = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var url: URL?
    @Published private(set) var title = ""
    @Published private(set) var desktopSite = false
    @Published var notice: String?
    /// Tap-to-hide mode is on.
    @Published private(set) var zapping = false
    @Published var showSwitcher = false

    // Blocking.
    @Published private(set) var rulesActive = false
    @Published private(set) var preparingRules = false
    @Published private(set) var summary = WebBlocker.Summary()
    @Published private(set) var stickyRemoved = 0
    @Published private(set) var allowedSites: [String] = []
    @Published private(set) var hiddenElements: [String: [String]] = [:]

    @Published var downloads: [DownloadItem] = []
    var downloadIDs: [ObjectIdentifier: UUID] = [:]
    var progressObservers: [UUID: NSKeyValueObservation] = [:]

    @Published private(set) var bookmarks: [WebBookmark] = []
    @Published private(set) var history: [WebVisit] = []

    /// A YouTube link was opened; Watch handles those.
    var onOpenYouTube: ((URL) -> Void)?

    /// Shared by every tab, so rules and scripts apply everywhere.
    private let content = WKUserContentController()
    /// Shared by the private tabs that are open; dropped (so wiped) when the last one closes.
    private var privateStore: WKWebsiteDataStore?
    private var rules: WKContentRuleList?
    private var bindings = Set<AnyCancellable>()
    private static let desktopAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// Whether new tabs start private (Browse Settings).
    var privateByDefault: Bool { UserDefaults.standard.object(forKey: "browsePrivate") as? Bool ?? true }
    /// Whether the tab on screen is private.
    var isPrivate: Bool { current?.isPrivate ?? privateByDefault }

    override init() {
        super.init()
        bookmarks = Self.load([WebBookmark].self, key: "browseBookmarks") ?? Self.starterBookmarks
        history = Self.load([WebVisit].self, key: "browseHistory") ?? []
        allowedSites = UserDefaults.standard.stringArray(forKey: "browseAllowed") ?? []
        hiddenElements = Self.load([String: [String]].self, key: "browseHidden") ?? [:]
        content.add(BrowseMessageProxy(self), name: "velaBrowse")
        refreshScripts()
        reset()
        reloadRules()
        Task { [weak self] in
            // Fresh ad lists once a week; the blocker is rebuilt when they arrive.
            if await WebBlocker.refreshFilters() != nil { self?.reloadRules() }
        }
    }

    static let starterBookmarks = [
        WebBookmark(title: "Wikipedia", url: URL(string: "https://en.m.wikipedia.org/")!),
        WebBookmark(title: "Reddit", url: URL(string: "https://www.reddit.com/")!),
        WebBookmark(title: "Hacker News", url: URL(string: "https://news.ycombinator.com/")!),
        WebBookmark(title: "Weather", url: URL(string: "https://weather.com/")!),
    ]

    // MARK: Tabs

    var current: BrowseTab? { tabs.first { $0.id == currentID } }
    var webView: WKWebView? { current?.webView }
    var showStart: Bool { current?.showStart ?? true }

    /// Closes every tab and starts again with one empty tab (and, when private, a clean slate).
    func reset() {
        for tab in tabs { tab.webView.stopLoading() }
        tabs = []
        privateStore = nil
        zapping = false
        showSwitcher = false
        newTab()
    }

    @discardableResult
    func newTab(_ url: URL? = nil, private wantsPrivate: Bool? = nil) -> BrowseTab {
        let isPrivate = wantsPrivate ?? privateByDefault
        let tab = BrowseTab(webView: makeWebView(private: isPrivate), isPrivate: isPrivate)
        tabs.append(tab)
        select(tab.id)
        if let url { open(url) }
        return tab
    }

    func select(_ id: UUID) {
        if let leaving = current, leaving.id != id { captureSnapshot(of: leaving) }
        currentID = id
        guard let tab = current else { return }
        attach(tab.webView)
        objectWillChange.send()
    }

    func close(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let wasPrivate = tabs[index].isPrivate
        tabs[index].webView.stopLoading()
        tabs.remove(at: index)
        if wasPrivate, !tabs.contains(where: \.isPrivate) {
            // Last private tab gone: its cookies, sign-ins and cache go with it.
            privateStore = nil
            flash("Private browsing data wiped")
        }
        if tabs.isEmpty {
            newTab()
        } else if currentID == id {
            select(tabs[min(index, tabs.count - 1)].id)
        }
    }

    func closeAll() {
        for tab in tabs { tab.webView.stopLoading() }
        tabs = []
        privateStore = nil
        newTab()
    }

    /// Opens the switcher with a fresh picture of the page on screen.
    func openSwitcher() {
        editingDone()
        guard let tab = current else { showSwitcher = true; return }
        if tab.showStart {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { showSwitcher = true }
            return
        }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = 360
        tab.webView.takeSnapshot(with: config) { [weak self] image, _ in
            Task { @MainActor in
                tab.snapshot = image ?? tab.snapshot
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { self?.showSwitcher = true }
            }
        }
    }

    private func captureSnapshot(of tab: BrowseTab) {
        guard !tab.showStart else { return }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = 360
        tab.webView.takeSnapshot(with: config) { image, _ in
            Task { @MainActor in
                if let image { tab.snapshot = image }
            }
        }
    }

    private func editingDone() {
        if zapping { setZapping(false) }
    }

    // MARK: Web views

    private func makeWebView(private isPrivate: Bool) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        if isPrivate {
            let store = privateStore ?? .nonPersistent()
            privateStore = store
            config.websiteDataStore = store
        } else {
            config.websiteDataStore = .default()
        }
        config.userContentController = content
        config.applicationNameForUserAgent = "Version/18.0 Mobile/15E148 Safari/604.1"
        let view = WKWebView(frame: .zero, configuration: config)
        view.allowsBackForwardNavigationGestures = true
        view.isFindInteractionEnabled = true
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.backgroundColor = .black
        // Sites with their own dark theme use it.
        view.overrideUserInterfaceStyle = .dark
        if desktopSite { view.customUserAgent = Self.desktopAgent }
        let refresh = UIRefreshControl()
        refresh.tintColor = .white
        view.scrollView.refreshControl = refresh
        view.navigationDelegate = self
        view.uiDelegate = self
        refresh.addTarget(self, action: #selector(pulledToRefresh(_:)), for: .valueChanged)
        return view
    }

    /// The tab on screen drives the address bar and toolbar.
    private func attach(_ view: WKWebView) {
        bindings.removeAll()
        view.publisher(for: \.canGoBack).sink { [weak self] v in Task { @MainActor in self?.canGoBack = v } }.store(in: &bindings)
        view.publisher(for: \.canGoForward).sink { [weak self] v in Task { @MainActor in self?.canGoForward = v } }.store(in: &bindings)
        view.publisher(for: \.isLoading).sink { [weak self] v in Task { @MainActor in self?.isLoading = v } }.store(in: &bindings)
        view.publisher(for: \.estimatedProgress).sink { [weak self] v in Task { @MainActor in self?.progress = v } }.store(in: &bindings)
        view.publisher(for: \.url).sink { [weak self] v in Task { @MainActor in self?.url = v } }.store(in: &bindings)
        view.publisher(for: \.title).sink { [weak self] v in Task { @MainActor in self?.title = v ?? "" } }.store(in: &bindings)
    }

    @objc private func pulledToRefresh(_ sender: UIRefreshControl) {
        webView?.reload()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { sender.endRefreshing() }
    }

    func refreshScripts() {
        content.removeAllUserScripts()
        content.addUserScript(WKUserScript(source: WebBlocker.hiddenElementsScript(hiddenElements), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.addUserScript(WKUserScript(source: WebBlocker.unlockScrollScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        content.addUserScript(WKUserScript(source: WebBlocker.zapperScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        if darkModeOn {
            content.addUserScript(WKUserScript(source: WebBlocker.darkModeScript(off: darkOffSites), injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        if UserDefaults.standard.object(forKey: "browseHideSticky") as? Bool ?? true {
            content.addUserScript(WKUserScript(source: WebBlocker.stickyAdScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
    }

    /// Rebuilds the blocker (after the lists, allowed sites or cookie setting change) and applies it.
    func reloadRules() {
        let hideCookies = UserDefaults.standard.object(forKey: "browseHideCookies") as? Bool ?? true
        preparingRules = true
        Task { [weak self] in
            guard let self else { return }
            let (list, summary) = await WebBlocker.ruleList(allowed: self.allowedSites, hideCookies: hideCookies)
            self.content.removeAllContentRuleLists()
            if let list { self.content.add(list) }
            self.rules = list
            self.rulesActive = list != nil
            self.summary = summary
            self.preparingRules = false
            if let view = self.webView, !self.showStart { view.reload() }
        }
    }

    /// Downloads the ad lists now (Browse Settings).
    func updateListsNow() {
        preparingRules = true
        Task { [weak self] in
            let fresh = await WebBlocker.refreshFilters(force: true)
            guard let self else { return }
            if fresh != nil {
                self.flash("Ad lists updated")
                self.reloadRules()
            } else {
                self.preparingRules = false
                self.flash("Couldn't download the lists")
            }
        }
    }

    func setHideSticky(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "browseHideSticky")
        refreshScripts()
        if !showStart { webView?.reload() }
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
        guard let tab = current else { return }
        tab.showStart = false
        tab.webView.load(URLRequest(url: url))
        objectWillChange.send()
    }

    func goBack() {
        guard let tab = current else { return }
        if tab.webView.canGoBack { tab.webView.goBack() } else { tab.showStart = true; objectWillChange.send() }
    }

    func goForward() {
        guard let tab = current else { return }
        if tab.showStart, tab.webView.url != nil {
            tab.showStart = false
            objectWillChange.send()
        } else {
            tab.webView.goForward()
        }
    }

    func reloadOrStop() {
        guard let view = webView else { return }
        if isLoading { view.stopLoading() } else { view.reload() }
    }

    func goStart() {
        current?.showStart = true
        objectWillChange.send()
    }

    func findInPage() {
        webView?.findInteraction?.presentFindNavigator(showingReplace: false)
    }

    func toggleDesktopSite() {
        desktopSite.toggle()
        for tab in tabs { tab.webView.customUserAgent = desktopSite ? Self.desktopAgent : nil }
        webView?.reload()
        flash(desktopSite ? "Desktop site" : "Mobile site")
    }

    /// Whether new tabs start private (Browse Settings). Open tabs stay as they are.
    func setPrivate(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "browsePrivate")
        flash(on ? "New tabs will be private" : "New tabs will be normal")
    }

    // MARK: Tap to hide

    func setZapping(_ on: Bool) {
        zapping = on
        webView?.evaluateJavaScript("window.__velaZap && window.__velaZap(\(on))")
        if on { flash("Tap anything to hide it") }
    }

    fileprivate func zapped(host: String, selector: String) {
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        guard !site.isEmpty, !selector.isEmpty else { return }
        var list = hiddenElements[site] ?? []
        if !list.contains(selector) { list.append(selector) }
        hiddenElements[site] = list
        save(hiddenElements, key: "browseHidden")
        refreshScripts()
        Haptics.tap()
    }

    func clearHidden(site: String) {
        hiddenElements[site] = nil
        save(hiddenElements, key: "browseHidden")
        refreshScripts()
    }

    fileprivate func stickyHidden(_ count: Int) {
        stickyRemoved += 1
        if stickyRemoved == 1 { flash("Ad bar removed") }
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

    /// Clears history, cookies, sign-ins and caches for every site (not private tabs, which keep nothing anyway).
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

    fileprivate func record(_ view: WKWebView) {
        let tabIsPrivate = tabs.first { $0.webView === view }?.isPrivate ?? true
        guard !tabIsPrivate, let url = view.url, ["http", "https"].contains(url.scheme ?? "") else { return }
        let visit = WebVisit(title: view.title ?? url.host ?? "", url: url, date: Date())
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

    fileprivate func handle(_ body: Any) {
        guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
        switch type {
        case "zap":
            if let host = message["host"] as? String, let selector = message["selector"] as? String {
                zapped(host: host, selector: selector)
            }
        case "sticky":
            stickyHidden(message["count"] as? Int ?? 1)
        default:
            break
        }
    }
}

extension BrowseModel: WKNavigationDelegate {
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Diagnostics.log("A Browse page stopped (iOS closed its process) and was reloaded", area: "Browse")
        webView.reload()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        if navigationAction.shouldPerformDownload { return .download }
        let scheme = url.scheme?.lowercased() ?? ""
        if ["http", "https", "about", "blob", "data"].contains(scheme) {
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

    /// Files the page can't show (and "download" links) are saved instead.
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if let http = navigationResponse.response as? HTTPURLResponse,
           let disposition = http.value(forHTTPHeaderField: "Content-Disposition"),
           disposition.lowercased().contains("attachment") {
            return .download
        }
        return navigationResponse.canShowMIMEType ? .allow : .download
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        track(download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        track(download)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        record(webView)
        if zapping, webView === self.webView { webView.evaluateJavaScript("window.__velaZap && window.__velaZap(true)") }
    }
}

extension BrowseModel: WKUIDelegate {
    /// Links that ask for a new window open in a new tab. (Pages can't open windows by
    /// themselves: WebKit only asks after a tap, so script pop-ups never appear.)
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            // A link from a private tab stays private.
            let fromPrivate = tabs.first { $0.webView === webView }?.isPrivate
            newTab(url, private: fromPrivate)
            flash("Opened in a new tab")
        }
        return nil
    }
}

/// WKUserContentController holds its handlers strongly; this proxy avoids a retain cycle.
@MainActor
private final class BrowseMessageProxy: NSObject, WKScriptMessageHandler {
    weak var model: BrowseModel?

    init(_ model: BrowseModel) {
        self.model = model
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        model?.handle(message.body)
    }
}
