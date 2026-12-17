import SwiftUI

struct LauncherView: View {
    let onPick: (AppMode) -> Void
    /// Search results and shortcuts that open somewhere specific.
    var onAction: (LauncherAction) -> Void = { _ in }
    @State private var showSearch = false
    @ObservedObject private var mood = MoodLive.shared
    @AppStorage("moodTheme") private var moodOn = false
    @AppStorage("orbEnabled") private var orbEnabled = true
    @AppStorage("launcherOrder") private var orderRaw = ""
    @AppStorage("launcherHidden") private var hiddenRaw = ""
    @AppStorage("launcherBackground") private var background: LauncherBackground = .plain
    @AppStorage("lockedModes") private var lockedRaw = ""
    @State private var showSettings = false
    @AppStorage(LauncherHome.key) private var homeOn = true
    @EnvironmentObject private var player: PlayerController

    var body: some View {
        ZStack {
            LauncherBackdrop(style: background)
            if homeOn {
                ScrollView(showsIndicators: false) { column }
            } else {
                column
            }
        }
        .sheet(isPresented: $showSettings) { LauncherSettingsView() }
        .sheet(isPresented: $showSearch) { GlobalSearchView(onAction: onAction) }
    }

    private var column: some View {
        let hidden = LauncherPrefs.set(hiddenRaw)
        let modes = LauncherPrefs.order(orderRaw).filter { !hidden.contains($0) }
        let locked = LauncherPrefs.set(lockedRaw)
        return VStack(alignment: .leading, spacing: homeOn ? 14 : 16) {
                Spacer(minLength: 24)

                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Vela")
                            .font(.system(size: 44, weight: .heavy, design: .rounded))
                        if orbEnabled {
                            OrbStatusLine()
                        } else {
                            Text("What are we doing?")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if orbEnabled {
                        LauncherOrb()
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: orbEnabled)
                .padding(.bottom, 8)

                LauncherSearchBar { showSearch = true }

                if homeOn {
                    LauncherNowPlaying { onAction(.listen) }
                    LauncherTodayLine()
                    LauncherHabitsRow()
                }

                RefreshedBanner()
                ExpiryBanner()

                ForEach(modes) { mode in
                    ModeCard(
                        title: mode.title,
                        subtitle: mode.subtitle,
                        symbol: mode.symbol,
                        colors: [mode.accent, mode.accent.opacity(0.55)],
                        locked: locked.contains(mode),
                        compact: homeOn
                    ) { onPick(mode) }
                }

                if homeOn {
                    LauncherShortcuts(onAction: onAction)
                        .padding(.top, 2)
                }

                Spacer(minLength: homeOn ? 8 : nil)

                ZStack {
                    Text(Self.versionLabel)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.tertiary)
                    HStack {
                        Spacer()
                        Button {
                            Haptics.tap()
                            showSettings = true
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 40, height: 32)
                        }
                        .accessibilityLabel("Customise the launcher")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: player.current?.id)
    }

    /// Shown at the bottom so you can tell which build is installed.
    static var versionLabel: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "v\(version) · build \(build)"
    }
}

/// The launcher's background: plain, breathing in the orb's colour, or the visualizer.
private struct LauncherBackdrop: View {
    let style: LauncherBackground
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var library: MusicLibrary
    @AppStorage("visualizerStyle") private var visualizerStyle: VisualizerStyle = .sphere
    @State private var orbHue = 0.75
    @ObservedObject private var power = PowerState.shared

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.07, green: 0.06, blue: 0.12), Color(red: 0.02, green: 0.02, blue: 0.04)],
                startPoint: .top, endPoint: .bottom
            )
            switch style {
            case .plain:
                EmptyView()
            case .orbGlow:
                TimelineView(.animation(minimumInterval: 1.0 / 20, paused: power.isLow)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    let breathe: Double = 0.5 + 0.5 * sin(t * 0.9)
                    let x: Double = 0.75 + 0.06 * sin(t * 0.31)
                    RadialGradient(colors: [Color(hue: OrbSongColour.hue(player: player) ?? orbHue, saturation: 0.7, brightness: 1).opacity(0.28 + 0.14 * breathe), .clear],
                                   center: UnitPoint(x: x, y: 0.16), startRadius: 10, endRadius: 520)
                }
            case .visualizer:
                LiveVisualizer(style: visualizerStyle, seed: player.current.map { ArtSeed.of($0.id) } ?? 0, detailed: true)
                    .opacity(0.32)
                    .blur(radius: 2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
            }
        }
        .ignoresSafeArea()
        .onAppear {
            if style == .orbGlow { orbHue = OrbStats.compute(history: history, library: library).hue }
        }
        .onChange(of: style) { newStyle in
            if newStyle == .orbGlow { orbHue = OrbStats.compute(history: history, library: library).hue }
        }
        // History loads just after launch; pick up its colour when it arrives.
        .onChange(of: history.events.count) { _ in
            if style == .orbGlow { orbHue = OrbStats.compute(history: history, library: library).hue }
        }
    }
}

private struct ModeCard: View {
    let title: String
    let subtitle: String
    let symbol: String
    let colors: [Color]
    var locked = false
    /// Smaller, for the home-screen launcher where more sits around the cards.
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 14 : 18) {
                Image(systemName: symbol)
                    .font(.system(size: compact ? 24 : 34, weight: .semibold))
                    .frame(width: compact ? 46 : 64, height: compact ? 46 : 64)
                    .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: compact ? 12 : 16, style: .continuous))

                VStack(alignment: .leading, spacing: compact ? 2 : 4) {
                    Text(title)
                        .font(compact ? .title3.weight(.bold) : .title2.weight(.bold))
                    Text(subtitle)
                        .font(compact ? .footnote : .subheadline)
                        .opacity(0.85)
                        .lineLimit(compact ? 1 : nil)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 0)

                Image(systemName: locked ? "lock.fill" : "chevron.right")
                    .font(.headline)
                    .opacity(0.7)
            }
            .foregroundStyle(.white)
            .padding(compact ? 14 : 20)
            .frame(maxWidth: .infinity, minHeight: compact ? 76 : 104)
            .background(
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 26, style: .continuous)
            )
            .shadow(color: colors[0].opacity(0.35), radius: 18, y: 8)
        }
        .buttonStyle(PressableStyle())
    }
}

/// The launcher's search box (opens the search sheet).
struct LauncherSearchBar: View {
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                Text("Search songs, playlists, tags, sites")
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(Color.white.opacity(0.08), in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Search")
    }
}

private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}