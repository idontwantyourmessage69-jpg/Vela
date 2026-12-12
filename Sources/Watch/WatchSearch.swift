import SwiftUI
import WebKit

// Searching YouTube without stopping the video: results open in their own page in a sheet
// (half height, so the video keeps playing above it). Picking a result opens it in Watch.

struct WatchSearchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("watchLastSearch") private var lastSearch = ""
    @State private var query = ""
    @State private var submitted: String?
    @FocusState private var focused: Bool
    let onPick: (URL) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search YouTube", text: $query)
                        .focused($focused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .onSubmit(search)
                    if !query.isEmpty {
                        Button { query = ""; focused = true } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("Clear")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.1)))
                Button("Cancel") { dismiss() }
            }
            .padding(14)

            if let submitted {
                SearchResultsWeb(query: submitted) { url in
                    onPick(url)
                    dismiss()
                }
                .id(submitted)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "play.rectangle.on.rectangle")
                        .font(.system(size: 38))
                        .foregroundStyle(Color.watchAccent)
                    Text("Your video keeps playing while you search.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if !lastSearch.isEmpty {
                        Button {
                            query = lastSearch
                            search()
                        } label: {
                            Label(lastSearch, systemImage: "clock.arrow.circlepath")
                        }
                        .buttonStyle(.bordered)
                        .padding(.top, 6)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(.watchAccent)
        .presentationDetents([.medium, .large])
        .modifier(VideoStaysTappable())
        .onAppear { focused = true }
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        lastSearch = text
        focused = false
        submitted = text
    }
}

/// Lets you still tap the video above the half-height sheet (iOS 16.4 and later).
private struct VideoStaysTappable: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content.presentationBackgroundInteraction(.enabled(upThrough: .medium))
        } else {
            content
        }
    }
}

/// The YouTube results page. Taps on a video are caught and handed back instead of opening here.
private struct SearchResultsWeb: UIViewRepresentable {
    let query: String
    let onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        // Nothing plays in here: the video on screen keeps the sound.
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.applicationNameForUserAgent = "Version/18.0 Mobile/15E148 Safari/604.1"
        let content = WKUserContentController()
        content.addUserScript(WKUserScript(source: Self.catchTaps, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.add(WeakPickHandler(context.coordinator), name: "velaPick")
        config.userContentController = content

        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.backgroundColor = .black
        view.overrideUserInterfaceStyle = .dark
        view.navigationDelegate = context.coordinator
        context.coordinator.watch(view)

        var components = URLComponents(string: "https://m.youtube.com/results")!
        components.queryItems = [URLQueryItem(name: "search_query", value: query)]
        let url = components.url!
        AdBlocker.loadRules { list in
            if let list { content.add(list) }
            view.load(URLRequest(url: url))
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.stopLoading()
        view.configuration.userContentController.removeScriptMessageHandler(forName: "velaPick")
    }

    /// Catches taps on video links before YouTube's own page navigation runs.
    private static let catchTaps = #"""
    (() => {
      const pick = (href) => { try { window.webkit.messageHandlers.velaPick.postMessage(href); } catch (e) {} };
      document.addEventListener('click', (e) => {
        const a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
        if (!a) return;
        const href = a.href || '';
        if (/\/watch\?|\/shorts\/|\/playlist\?/.test(href)) {
          e.preventDefault();
          e.stopPropagation();
          e.stopImmediatePropagation();
          pick(href);
        }
      }, true);
    })();
    """#

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onPick: (URL) -> Void
        private var picked = false
        private var observation: NSKeyValueObservation?

        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }

        func pick(_ url: URL) {
            guard !picked else { return }
            picked = true
            DispatchQueue.main.async { self.onPick(url) }
        }

        /// Backup: if YouTube moves this page to a video anyway, hand that over.
        func watch(_ view: WKWebView) {
            observation = view.observe(\.url, options: [.new]) { [weak self] view, _ in
                guard let url = view.url, Self.isVideo(url) else { return }
                view.stopLoading()
                self?.pick(url)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url, navigationAction.targetFrame?.isMainFrame != false, Self.isVideo(url) {
                decisionHandler(.cancel)
                pick(url)
                return
            }
            decisionHandler(.allow)
        }

        static func isVideo(_ url: URL) -> Bool {
            let path = url.path
            return path == "/watch" || path.hasPrefix("/shorts/") || path == "/playlist"
        }
    }

    private final class WeakPickHandler: NSObject, WKScriptMessageHandler {
        weak var coordinator: Coordinator?
        init(_ coordinator: Coordinator) { self.coordinator = coordinator }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let text = message.body as? String, let url = URL(string: text) else { return }
            coordinator?.pick(url)
        }
    }
}
