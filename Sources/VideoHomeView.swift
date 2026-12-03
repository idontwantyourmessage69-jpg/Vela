import SafariServices
import SwiftUI
import WebKit

/// Watch mode: mobile YouTube in an ad-blocking web view, with a slim browser toolbar.
struct VideoHomeView: View {
    let onExit: () -> Void
    @EnvironmentObject private var player: PlayerController
    @StateObject private var model = WatchModel()
    @State private var showBlockerInfo = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                WebViewContainer(webView: model.webView)
                    .background(Color.black)

                if model.isLoading {
                    ProgressView(value: model.progress)
                        .progressViewStyle(.linear)
                        .tint(.watchAccent)
                        .frame(height: 2)
                        .transition(.opacity)
                }
            }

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
        .sheet(isPresented: Binding(get: { model.externalURL != nil }, set: { if !$0 { model.externalURL = nil } })) {
            if let url = model.externalURL {
                SafariView(url: url).ignoresSafeArea()
            }
        }
        .alert("Ad blocking", isPresented: $showBlockerInfo) {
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
            barButton("chevron.forward", label: "Forward") { model.goForward() }
                .disabled(!model.canGoForward)
            barButton("house", label: "Home") { model.goHome() }
            barButton(model.isLoading ? "xmark" : "arrow.clockwise", label: model.isLoading ? "Stop" : "Reload") { model.reloadOrStop() }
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

    private func barButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .tint(.primary)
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

/// Hosts the model's WKWebView in SwiftUI.
private struct WebViewContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView.overrideUserInterfaceStyle = .dark
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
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
