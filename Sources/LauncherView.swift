import SwiftUI

struct LauncherView: View {
    let onPick: (AppMode) -> Void
    @AppStorage("orbEnabled") private var orbEnabled = true

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.07, green: 0.06, blue: 0.12), Color(red: 0.02, green: 0.02, blue: 0.04)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 16) {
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

                ModeCard(
                    title: "Watch",
                    subtitle: "Browse and watch videos, ad-free",
                    symbol: "play.rectangle.fill",
                    colors: [Color.watchAccent, Color.watchAccent.opacity(0.55)]
                ) { onPick(.video) }

                ModeCard(
                    title: "Listen",
                    subtitle: "Your library, playlists and downloads",
                    symbol: "music.note",
                    colors: [Color.listenAccent, Color.listenAccent.opacity(0.55)]
                ) { onPick(.music) }

                ModeCard(
                    title: "Browse",
                    subtitle: "Any website, without the ads",
                    symbol: "safari.fill",
                    colors: [Color.browseAccent, Color.browseAccent.opacity(0.55)]
                ) { onPick(.browse) }

                Spacer()

                Text(Self.versionLabel)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
    }

    /// Shown at the bottom so you can tell which build is installed.
    static var versionLabel: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "v\(version) · build \(build)"
    }
}

private struct ModeCard: View {
    let title: String
    let subtitle: String
    let symbol: String
    let colors: [Color]
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 18) {
                Image(systemName: symbol)
                    .font(.system(size: 34, weight: .semibold))
                    .frame(width: 64, height: 64)
                    .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.title2.weight(.bold))
                    Text(subtitle)
                        .font(.subheadline)
                        .opacity(0.85)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.headline)
                    .opacity(0.7)
            }
            .foregroundStyle(.white)
            .padding(20)
            .frame(maxWidth: .infinity, minHeight: 104)
            .background(
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 26, style: .continuous)
            )
            .shadow(color: colors[0].opacity(0.35), radius: 18, y: 8)
        }
        .buttonStyle(PressableStyle())
    }
}

private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}
