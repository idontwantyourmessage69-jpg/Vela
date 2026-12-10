import SwiftUI
import UIKit
import WebKit

extension Color {
    /// Browse's colour: the theme's Listen colour turned a third of the way round the colour wheel.
    static var browseAccent: Color {
        if let mood = MoodTheme.browse { return mood }
        let rgb = AppTheme.current.listenRGB
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(red: rgb.0 / 255, green: rgb.1 / 255, blue: rgb.2 / 255, alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        var shifted = Double(h) + 0.33
        shifted -= floor(shifted)
        return Color(hue: shifted, saturation: max(0.45, Double(s)), brightness: max(0.75, Double(b)))
    }
}

/// Browse mode: any website, with ads, trackers and (optionally) cookie banners blocked.

/// Browse mode: any website in tabs, with ads, trackers and (optionally) cookie banners blocked.
struct WebBrowseView: View {
    @ObservedObject var model: BrowseModel
    @ObservedObject private var mood = MoodLive.shared
    @AppStorage("moodTheme") private var moodOn = false
    let onExit: () -> Void
    @State private var address = ""
    @FocusState private var editing: Bool
    @State private var showSettings = false
    @State private var showDownloads = false

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                addressBar
                ZStack(alignment: .top) {
                    if let webView = model.webView {
                        BrowseWebContainer(webView: webView)
                            .opacity(model.showStart ? 0 : 1)
                    }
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
                .overlay(alignment: .bottom) { bottomOverlay }
                .animation(.spring(response: 0.3, dampingFraction: 0.85), value: model.notice)
                .animation(.easeOut(duration: 0.2), value: model.showStart)
                toolbar
            }
            .background(Color.black.ignoresSafeArea())

            if model.showSwitcher {
                TabSwitcherView(model: model)
                    .transition(.opacity.combined(with: .scale(scale: 1.08)))
                    .zIndex(1)
            }
        }
        .sheet(isPresented: $showSettings) { BrowseSettingsView(model: model) }
        .sheet(isPresented: $showDownloads) { DownloadsView(model: model) }
        .onChange(of: editing) { isEditing in
            // Start typing with the page's full address (easy to edit); clear it again when done.
            address = isEditing && !model.showStart ? (model.url?.absoluteString ?? "") : ""
        }
    }

    @ViewBuilder private var bottomOverlay: some View {
        if model.zapping {
            HStack(spacing: 12) {
                Image(systemName: "hand.tap.fill").foregroundStyle(Color.browseAccent)
                Text("Tap anything to hide it").font(.subheadline.weight(.medium))
                Button("Done") { model.setZapping(false) }
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.browseAccent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.bottom, 14)
            .transition(.move(edge: .bottom).combined(with: .opacity))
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

    // MARK: Address bar

    private var addressBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: shieldSymbol)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(model.isPrivate ? Color.purple : Color.browseAccent)
                // Always a real text field (it can only take focus if it exists). While not typing,
                // it's empty and its placeholder shows the site you're on.
                TextField("", text: $address, prompt: Text(displayAddress).foregroundColor(model.showStart ? .secondary : .white))
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.webSearch)
                    .submitLabel(.go)
                    .focused($editing)
                    .onSubmit {
                        model.go(address)
                        editing = false
                    }
                if editing && !address.isEmpty {
                    Button { address = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { editing = true }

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

    private var shieldSymbol: String {
        if model.isPrivate { return "eye.slash.fill" }
        return model.rulesActive && model.blockingOnCurrentSite ? "lock.shield.fill" : "globe"
    }

    private var displayAddress: String {
        if model.showStart { return model.isPrivate ? "Private · Search or enter address" : "Search or enter address" }
        return model.currentSite ?? model.url?.absoluteString ?? "Loading…"
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack {
            // Back to the Vela menu, bottom-left like Watch and Listen.
            toolButton("square.grid.2x2", enabled: true) {
                Haptics.tap()
                editing = false
                onExit()
            }
            .accessibilityLabel("Switch mode")
            Spacer()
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
            tabsButton
            Spacer()
            menu
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .background(Color.black)
    }

    /// Shows how many tabs are open; tap for the switcher, hold for quick actions.
    private var tabsButton: some View {
        Button {
            Haptics.tap()
            editing = false
            model.openSwitcher()
        } label: {
            Text("\(model.tabs.count)")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .monospacedDigit()
                .frame(width: 24, height: 24)
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.white, lineWidth: 1.8))
                .frame(width: 44, height: 40)
        }
        .foregroundStyle(.white)
        .accessibilityLabel("Tabs, \(model.tabs.count) open")
        .contextMenu {
            Button { model.newTab(private: false) } label: { Label("New Tab", systemImage: "plus.square.on.square") }
            Button { model.newTab(private: true) } label: { Label("New Private Tab", systemImage: "eye.slash") }
            if let id = model.currentID {
                Button(role: .destructive) { model.close(id) } label: { Label("Close This Tab", systemImage: "xmark.square") }
            }
        }
    }

    private var menu: some View {
        Menu {
            Button { model.newTab(private: false) } label: { Label("New Tab", systemImage: "plus.square.on.square") }
            Button { model.newTab(private: true) } label: { Label("New Private Tab", systemImage: "eye.slash") }
            Button { model.goStart() } label: { Label("Start Page", systemImage: "house") }
            if !model.showStart {
                Button { model.toggleBookmark() } label: {
                    Label(model.isBookmarked ? "Remove from Favourites" : "Add to Favourites",
                          systemImage: model.isBookmarked ? "star.slash" : "star")
                }
                Button { model.setZapping(true) } label: { Label("Hide Something on This Page", systemImage: "hand.tap") }
                Button { model.toggleTranslate() } label: {
                    Label(model.isTranslated ? "Show Original" : "Translate to English", systemImage: "character.bubble")
                }
                if model.darkModeOn {
                    Button { model.toggleDarkOnCurrentSite() } label: {
                        Label(model.darkOnCurrentSite ? "Dark Mode Off Here" : "Dark Mode On Here",
                              systemImage: model.darkOnCurrentSite ? "sun.max" : "moon")
                    }
                }
                Button { model.saveVideo() } label: { Label("Save Video", systemImage: "arrow.down.to.line") }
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
            Button { showDownloads = true } label: {
                Label(model.downloads.contains { !$0.finished && !$0.failed } ? "Downloads (in progress)" : "Downloads",
                      systemImage: "arrow.down.circle")
            }
            Button { showSettings = true } label: { Label("Browse Settings", systemImage: "gearshape") }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 40)
        }
        .foregroundStyle(.white)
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

// MARK: - Tab switcher

/// Cards side by side like the iPhone app switcher: swipe sideways to look through them,
/// flick a card up to close it, tap one to open it.
struct TabSwitcherView: View {
    @ObservedObject var model: BrowseModel
    /// Horizontal scroll position, in cards (0 = first card centred).
    @State private var position: CGFloat = 0
    @State private var dragStart: CGFloat?
    @State private var axis: Axis?
    @State private var liftedID: UUID?
    @State private var lift: CGFloat = 0
    @State private var closingID: UUID?

    var body: some View {
        GeometryReader { geo in
            let cardWidth = geo.size.width * 0.66
            let cardHeight = min(geo.size.height * 0.62, cardWidth * 1.9)
            let step = cardWidth * 0.82
            ZStack {
                LinearGradient(colors: [Color.browseAccent.opacity(0.22), Color.black], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                    .background(Color.black.ignoresSafeArea())

                VStack(spacing: 0) {
                    header
                    Spacer(minLength: 0)
                    ZStack {
                        ForEach(Array(model.tabs.enumerated()), id: \.element.id) { index, tab in
                            card(tab, index: index, width: cardWidth, height: cardHeight, step: step, screen: geo.size.width)
                        }
                    }
                    .frame(width: geo.size.width, height: cardHeight + 40)
                    .contentShape(Rectangle())
                    .gesture(drag(step: step))
                    Spacer(minLength: 0)
                    footer
                }
            }
        }
        .onAppear {
            let index = model.tabs.firstIndex { $0.id == model.currentID } ?? 0
            position = CGFloat(index)
        }
    }

    private var header: some View {
        HStack {
            Image(systemName: model.isPrivate ? "eye.slash.fill" : "square.on.square")
                .foregroundStyle(model.isPrivate ? Color.purple : Color.browseAccent)
            Text(headerTitle)
                .font(.headline)
            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.top, 12)
    }

    private var headerTitle: String {
        let count = model.tabs.count
        let tabs = count == 1 ? "1 Tab" : "\(count) Tabs"
        let privateCount = model.tabs.filter(\.isPrivate).count
        if privateCount == 0 { return tabs }
        return privateCount == count ? "Private · " + tabs : "\(tabs) · \(privateCount) Private"
    }

    private var footer: some View {
        HStack {
            Button("Close All") {
                Haptics.tap()
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    model.closeAll()
                    model.showSwitcher = false
                }
            }
            .foregroundStyle(.red)
            Spacer()
            Button {
                Haptics.tap()
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    model.newTab()
                    model.showSwitcher = false
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .bold))
                    .frame(width: 54, height: 54)
                    .background(Circle().fill(Color.browseAccent))
                    .foregroundStyle(.black)
            }
            .contextMenu {
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        model.newTab(private: false)
                        model.showSwitcher = false
                    }
                } label: { Label("New Tab", systemImage: "plus.square.on.square") }
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        model.newTab(private: true)
                        model.showSwitcher = false
                    }
                } label: { Label("New Private Tab", systemImage: "eye.slash") }
            }
            .accessibilityLabel("New tab. Hold for a private or normal tab.")
            Spacer()
            Button("Done") {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { model.showSwitcher = false }
            }
            .font(.body.weight(.bold))
            .foregroundStyle(Color.browseAccent)
        }
        .padding(.horizontal, 26)
        .padding(.bottom, 14)
    }

    private func card(_ tab: BrowseTab, index: Int, width: CGFloat, height: CGFloat, step: CGFloat, screen: CGFloat) -> some View {
        let offset = CGFloat(index) - position
        let x = offset * step
        // Cards further from the middle sit a little smaller, like the app switcher.
        let scale = 1 - min(abs(offset), 2) * 0.06
        let isLifted = liftedID == tab.id
        let y: CGFloat = closingID == tab.id ? -1200 : (isLifted ? min(0, lift) : 0)
        let fade = isLifted ? max(0.2, 1 + Double(min(0, lift)) / 500) : 1
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if tab.isPrivate {
                    Image(systemName: "eye.slash.fill")
                        .font(.caption)
                        .foregroundStyle(.purple)
                        .accessibilityLabel("Private")
                }
                SiteTile(title: tab.title, url: tab.webView.url ?? URL(string: "about:blank")!, size: 22, showsTitle: false)
                Text(tab.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .opacity(abs(offset) < 0.6 ? 1 : 0.6)
            cardFace(tab)
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder(tab.id == model.currentID ? (tab.isPrivate ? Color.purple : Color.browseAccent)
                                      : (tab.isPrivate ? Color.purple.opacity(0.45) : Color.white.opacity(0.12)),
                                      lineWidth: tab.id == model.currentID ? 2.5 : 1)
                )
                .shadow(color: .black.opacity(0.5), radius: 18, y: 10)
        }
        .frame(width: width)
        .scaleEffect(scale)
        .offset(x: x, y: y)
        .opacity(fade)
        .zIndex(-Double(abs(offset)))
        .onTapGesture {
            Haptics.tap()
            model.select(tab.id)
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { model.showSwitcher = false }
        }
    }

    @ViewBuilder private func cardFace(_ tab: BrowseTab) -> some View {
        if !tab.showStart, let snapshot = tab.snapshot {
            Image(uiImage: snapshot)
                .resizable()
                .scaledToFill()
                .frame(maxHeight: .infinity, alignment: .top)
                .background(Color.white)
        } else {
            ZStack {
                LinearGradient(colors: [Color.browseAccent.opacity(0.35), Color(white: 0.08)], startPoint: .top, endPoint: .bottom)
                VStack(spacing: 10) {
                    Image(systemName: tab.showStart ? "star.fill" : "globe")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(Color.browseAccent)
                    Text(tab.showStart ? "Start Page" : tab.title)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                }
            }
        }
    }

    /// One drag does either job: sideways scrolls the cards, upward lifts the middle card away.
    private func drag(step: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                if axis == nil {
                    axis = abs(value.translation.width) > abs(value.translation.height) ? .horizontal : .vertical
                    dragStart = position
                    if axis == .vertical {
                        let index = Int(position.rounded())
                        liftedID = model.tabs.indices.contains(index) ? model.tabs[index].id : nil
                    }
                }
                if axis == .horizontal, let start = dragStart {
                    let raw = start - value.translation.width / step
                    let last = CGFloat(max(model.tabs.count - 1, 0))
                    // Rubber-band past the ends.
                    if raw < 0 { position = raw * 0.35 } else if raw > last { position = last + (raw - last) * 0.35 } else { position = raw }
                } else if axis == .vertical {
                    lift = value.translation.height
                }
            }
            .onEnded { value in
                defer {
                    axis = nil
                    dragStart = nil
                }
                if axis == .horizontal {
                    let predicted = (dragStart ?? position) - value.predictedEndTranslation.width / step
                    let last = CGFloat(max(model.tabs.count - 1, 0))
                    let target = min(max(predicted.rounded(), 0), last)
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { position = target }
                } else if axis == .vertical, let id = liftedID {
                    let flung = value.translation.height < -140 || value.predictedEndTranslation.height < -320
                    if flung {
                        Haptics.tap()
                        withAnimation(.easeIn(duration: 0.22)) { closingID = id }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                                model.close(id)
                                closingID = nil
                                liftedID = nil
                                lift = 0
                                let last = CGFloat(max(model.tabs.count - 1, 0))
                                position = min(position, last)
                            }
                        }
                    } else {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { lift = 0 }
                        liftedID = nil
                    }
                }
            }
    }
}

// MARK: - Start page

/// Favourites as glowing letter tiles, then recently visited sites.
struct BrowseStartPage: View {
    @ObservedObject var model: BrowseModel
    @ObservedObject private var mood = MoodLive.shared
    @AppStorage("moodTheme") private var moodOn = false
    private let columns = [GridItem(.adaptive(minimum: 72), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 8) {
                    Image(systemName: model.isPrivate ? "eye.slash.fill" : "lock.shield.fill")
                        .foregroundStyle(model.isPrivate ? Color.purple : Color.browseAccent)
                    Text(model.isPrivate
                         ? "Private tab: no history, and its cookies vanish when you close the last private tab."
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
    @AppStorage("browseHideSticky") private var hideSticky = true
    @AppStorage("browsePrivate") private var privateBrowsing = true
    @AppStorage("browseDark") private var darkMode = true
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("New Tabs Are Private", isOn: $privateBrowsing)
                        .onChange(of: privateBrowsing) { on in model.setPrivate(on) }
                    Picker("Search Engine", selection: $engine) {
                        ForEach(SearchEngine.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Dark Mode for Every Site", isOn: $darkMode)
                        .onChange(of: darkMode) { on in model.setDarkMode(on) }
                } footer: {
                    Text("Private tabs (purple) keep no history, and their cookies and sign-ins are wiped when you close the last one; normal tabs remember sign-ins. Open either kind from the \u{2022}\u{2022}\u{2022} menu or by holding the tabs or + button. Browse starts with fresh tabs every time you open it. Dark mode darkens sites that only come in white; switch it off for one site from the \u{2022}\u{2022}\u{2022} menu.")
                }

                blockingSection

                if !model.hiddenElements.isEmpty {
                    Section {
                        ForEach(model.hiddenElements.keys.sorted(), id: \.self) { site in
                            LabeledContent(site, value: "\(model.hiddenElements[site]?.count ?? 0) hidden")
                        }
                        .onDelete { offsets in
                            let sites = model.hiddenElements.keys.sorted()
                            for i in offsets { model.clearHidden(site: sites[i]) }
                        }
                    } header: {
                        Text("Hidden with a tap")
                    } footer: {
                        Text("Swipe a site to show its hidden parts again.")
                    }
                }

                if !model.allowedSites.isEmpty {
                    Section {
                        ForEach(model.allowedSites, id: \.self) { site in
                            Text(site)
                        }
                        .onDelete { offsets in
                            let sites = model.allowedSites
                            for i in offsets { model.removeAllowed(sites[i]) }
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

    private var blockingSection: some View {
        let summary = model.summary
        return Section {
            if model.preparingRules {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Updating the blocker…").foregroundStyle(.secondary)
                }
            }
            LabeledContent("Ad and tracking servers", value: model.rulesActive ? summary.serversBlocked.formatted() : "Off")
            LabeledContent("Ad hiding rules", value: model.rulesActive ? summary.hidingRules.formatted() : "Off")
            LabeledContent("Ad bars removed", value: "\(model.stickyRemoved) this visit")
            if let updated = summary.listsUpdated {
                LabeledContent("Lists updated", value: updated.formatted(date: .abbreviated, time: .omitted))
            }
            Button("Update Lists Now") { model.updateListsNow() }
                .disabled(model.preparingRules)
            Toggle("Remove Sticky Ad Bars", isOn: $hideSticky)
                .onChange(of: hideSticky) { on in model.setHideSticky(on) }
            Toggle("Hide Cookie Banners", isOn: $hideCookies)
                .onChange(of: hideCookies) { _ in model.reloadRules() }
        } header: {
            Text("Blocking")
        } footer: {
            Text(blockingFooter(summary))
        }
    }

    private func blockingFooter(_ summary: WebBlocker.Summary) -> String {
        var text = "Uses EasyList and Peter Lowe's list, downloaded once a week. Something still getting through? Choose \u{201C}Hide Something on This Page\u{201D} in the \u{2022}\u{2022}\u{2022} menu and tap it; it stays hidden on that site."
        if let note = summary.note { text = note + " " + text }
        return text
    }
}
