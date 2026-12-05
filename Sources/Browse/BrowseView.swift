import SwiftUI
import UIKit
import WebKit

extension Color {
    /// Browse's colour: the theme's Listen colour turned a third of the way round the colour wheel.
    static var browseAccent: Color {
        let rgb = AppTheme.current.listenRGB
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(red: rgb.0 / 255, green: rgb.1 / 255, blue: rgb.2 / 255, alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        var shifted = Double(h) + 0.33
        shifted -= floor(shifted)
        return Color(hue: shifted, saturation: max(0.45, Double(s)), brightness: max(0.75, Double(b)))
    }
}

/// Browse mode: any website, with ads, trackers and (optionally) cookie banners blocked.
struct WebBrowseView: View {
    @ObservedObject var model: BrowseModel
    let onExit: () -> Void
    @State private var address = ""
    @FocusState private var editing: Bool
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 0) {
            addressBar
            ZStack(alignment: .top) {
                BrowseWebContainer(webView: model.webView)
                    .opacity(model.showStart ? 0 : 1)
                if model.showStart {
                    BrowseStartPage(model: model)
                        .transition(.opacity)
                }
                if model.isLoading && !model.showStart {
                    ProgressView(value: model.progress)
                        .progressViewStyle(.linear)
                        .tint(.browseAccent)
                        .frame(height: 2)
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
            .animation(.easeOut(duration: 0.2), value: model.showStart)
            toolbar
        }
        .background(Color.black.ignoresSafeArea())
        .sheet(isPresented: $showSettings) { BrowseSettingsView(model: model) }
        .onChange(of: editing) { isEditing in
            if isEditing { address = model.showStart ? "" : (model.url?.absoluteString ?? "") }
        }
    }

    // MARK: Address bar

    private var addressBar: some View {
        HStack(spacing: 10) {
            Button {
                Haptics.tap()
                onExit()
            } label: {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.browseAccent)
                    .frame(width: 34, height: 34)
            }
            .accessibilityLabel("Back to the Vela menu")

            HStack(spacing: 6) {
                Image(systemName: model.isPrivate ? "eye.slash.fill" : (model.rulesActive && model.blockingOnCurrentSite ? "lock.shield.fill" : "globe"))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(model.isPrivate ? Color.purple : Color.browseAccent)
                if editing {
                    TextField("Search or enter address", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.webSearch)
                        .submitLabel(.go)
                        .focused($editing)
                        .onSubmit {
                            model.go(address)
                            editing = false
                        }
                    if !address.isEmpty {
                        Button { address = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Button {
                        editing = true
                    } label: {
                        Text(displayAddress)
                            .font(.subheadline)
                            .foregroundStyle(model.showStart ? .secondary : .primary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if editing {
                Button("Cancel") { editing = false }
                    .foregroundStyle(Color.browseAccent)
            } else if !model.showStart {
                Button { model.reloadOrStop() } label: {
                    Image(systemName: model.isLoading ? "xmark" : "arrow.clockwise")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 30, height: 34)
                }
                .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .animation(.easeOut(duration: 0.15), value: editing)
    }

    private var displayAddress: String {
        if model.showStart { return model.isPrivate ? "Private · Search or enter address" : "Search or enter address" }
        return model.currentSite ?? model.url?.absoluteString ?? "Loading…"
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack {
            toolButton("chevron.backward", enabled: !model.showStart || model.canGoBack) { model.goBack() }
            Spacer()
            toolButton("chevron.forward", enabled: model.canGoForward || (model.showStart && model.url != nil)) { model.goForward() }
            Spacer()
            if let url = model.url, !model.showStart {
                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 19, weight: .medium))
                }
                .foregroundStyle(.white)
                .frame(width: 44, height: 40)
            } else {
                toolButton("square.and.arrow.up", enabled: false) {}
            }
            Spacer()
            toolButton(model.isBookmarked ? "star.fill" : "star", enabled: !model.showStart) {
                Haptics.tap()
                model.toggleBookmark()
            }
            Spacer()
            Menu {
                Button { model.goStart() } label: { Label("Start Page", systemImage: "house") }
                if !model.showStart {
                    Button { model.findInPage() } label: { Label("Find on Page", systemImage: "magnifyingglass") }
                    Button { model.toggleDesktopSite() } label: {
                        Label(model.desktopSite ? "Mobile Site" : "Desktop Site",
                              systemImage: model.desktopSite ? "iphone" : "desktopcomputer")
                    }
                    if let site = model.currentSite {
                        Button { model.toggleBlockingOnCurrentSite() } label: {
                            Label(model.blockingOnCurrentSite ? "Allow Ads on \(site)" : "Block Ads on \(site)",
                                  systemImage: model.blockingOnCurrentSite ? "shield.slash" : "shield")
                        }
                    }
                }
                Divider()
                Button { model.setPrivate(!model.isPrivate) } label: {
                    Label(model.isPrivate ? "Leave Private Browsing" : "Private Browsing",
                          systemImage: model.isPrivate ? "eye" : "eye.slash")
                }
                Button { showSettings = true } label: { Label("Browse Settings", systemImage: "gearshape") }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 19, weight: .medium))
                    .frame(width: 44, height: 40)
            }
            .foregroundStyle(.white)
        }
        .padding(.horizontal, 18)
        .padding(.top, 6)
        .background(Color.black)
    }

    private func toolButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 40)
        }
        .foregroundStyle(enabled ? Color.white : Color.white.opacity(0.3))
        .disabled(!enabled)
    }
}

private struct BrowseWebContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WebHostView {
        let host = WebHostView()
        host.backgroundColor = .black
        host.show(active: webView, parked: nil, capture: nil)
        return host
    }

    func updateUIView(_ uiView: WebHostView, context: Context) {
        uiView.show(active: webView, parked: nil, capture: nil)
    }
}

// MARK: - Start page

/// Favourites as glowing letter tiles, then recently visited sites.
struct BrowseStartPage: View {
    @ObservedObject var model: BrowseModel
    private let columns = [GridItem(.adaptive(minimum: 72), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 8) {
                    Image(systemName: model.isPrivate ? "eye.slash.fill" : "lock.shield.fill")
                        .foregroundStyle(model.isPrivate ? Color.purple : Color.browseAccent)
                    Text(model.isPrivate
                         ? "Private browsing: nothing is saved when you leave."
                         : (model.rulesActive ? "Ads and trackers are blocked." : "Getting the blocker ready…"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 8)

                if !model.bookmarks.isEmpty {
                    Text("Favourites").font(.title3.weight(.bold))
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(model.bookmarks) { bookmark in
                            Button { model.open(bookmark.url) } label: {
                                SiteTile(title: bookmark.title, url: bookmark.url)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) { model.removeBookmark(bookmark) } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                        }
                    }
                }

                if !model.isPrivate, !model.recentSites.isEmpty {
                    Text("Recently visited").font(.title3.weight(.bold))
                    VStack(spacing: 0) {
                        ForEach(model.recentSites) { visit in
                            Button { model.open(visit.url) } label: {
                                HStack(spacing: 12) {
                                    SiteTile(title: visit.title, url: visit.url, size: 34, showsTitle: false)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(visit.title.isEmpty ? (visit.url.host ?? "") : visit.title)
                                            .lineLimit(1)
                                        Text(visit.url.host ?? visit.url.absoluteString)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(
            LinearGradient(colors: [Color.browseAccent.opacity(0.16), Color.black], startPoint: .top, endPoint: .center)
                .ignoresSafeArea()
        )
    }
}

/// A site pictured by its first letter on a gradient in a colour picked from its name.
struct SiteTile: View {
    let title: String
    let url: URL
    var size: CGFloat = 60
    var showsTitle = true

    private var name: String {
        let host = (url.host ?? "").replacingOccurrences(of: "www.", with: "").replacingOccurrences(of: "m.", with: "")
        return host.isEmpty ? title : host
    }

    var body: some View {
        let hue = Double(ArtSeed.of(name) % 360) / 360
        VStack(spacing: 6) {
            Text(String((title.isEmpty ? name : title).prefix(1)).uppercased())
                .font(.system(size: size * 0.42, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(
                    LinearGradient(colors: [Color(hue: hue, saturation: 0.65, brightness: 0.95),
                                            Color(hue: hue + 0.08 > 1 ? hue - 0.92 : hue + 0.08, saturation: 0.75, brightness: 0.55)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
                .shadow(color: Color(hue: hue, saturation: 0.7, brightness: 1).opacity(0.35), radius: 8, y: 3)
            if showsTitle {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: size + 14)
            }
        }
    }
}

// MARK: - Settings

struct BrowseSettingsView: View {
    @ObservedObject var model: BrowseModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("browseEngine") private var engine: SearchEngine = .duckDuckGo
    @AppStorage("browseHideCookies") private var hideCookies = true
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Search") {
                    Picker("Search Engine", selection: $engine) {
                        ForEach(SearchEngine.allCases) { Text($0.label).tag($0) }
                    }
                }
                Section {
                    LabeledContent("Ad and tracker blocking", value: model.rulesActive ? "On" : "Not available")
                    Toggle("Hide Cookie Banners", isOn: $hideCookies)
                        .onChange(of: hideCookies) { _ in model.reloadRules() }
                } header: {
                    Text("Blocking")
                } footer: {
                    Text("Vela blocks \(WebBlocker.blockedDomains.count) ad and tracking services on every site. Hiding cookie banners skips the pop-up without accepting anything.")
                }
                if !model.allowedSites.isEmpty {
                    Section {
                        ForEach(model.allowedSites, id: \.self) { site in
                            Text(site)
                        }
                        .onDelete { offsets in
                            for i in offsets { model.removeAllowed(model.allowedSites[i]) }
                        }
                    } header: {
                        Text("Ads allowed on")
                    } footer: {
                        Text("Swipe to block ads on a site again.")
                    }
                }
                Section {
                    Button("Clear History") { model.clearHistory() }
                    Button("Clear All Browsing Data", role: .destructive) { confirmClear = true }
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("Clearing all data also signs you out of websites, including YouTube in Watch.")
                }
            }
            .navigationTitle("Browse")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .confirmationDialog("Clear all browsing data?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear Everything", role: .destructive) { model.clearAllData() }
            } message: {
                Text("History, cookies, sign-ins and cached pages for every site.")
            }
        }
        .preferredColorScheme(.dark)
    }
}
