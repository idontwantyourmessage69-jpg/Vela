import SwiftUI
import UIKit

/// Theme and app icon choice (in Listen's Settings).
struct ThemeSection: View {
    @AppStorage("theme") private var theme: AppTheme = .vela
    @AppStorage("iconFollowsTheme") private var iconFollowsTheme = true
    @AppStorage("moodTheme") private var moodTheme = false
    @State private var iconError: String?

    var body: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(AppTheme.allCases) { option in
                        Button {
                            Haptics.tap()
                            theme = option
                            if iconFollowsTheme { setIcon(option) }
                        } label: {
                            VStack(spacing: 6) {
                                Image(option.iconPreview)
                                    .resizable()
                                    .frame(width: 64, height: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(theme == option ? option.listen : Color.clear, lineWidth: 3)
                                    )
                                Text(option.name)
                                    .font(.caption.weight(theme == option ? .bold : .regular))
                                    .foregroundStyle(theme == option ? Color.primary : Color.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 6)
            }
            Toggle("App Icon Matches Theme", isOn: $iconFollowsTheme)
                .onChange(of: iconFollowsTheme) { on in
                    if on { setIcon(theme) }
                }
            Toggle("Colours Follow the Song", isOn: $moodTheme)
        } header: {
            Text("Theme")
        } footer: {
            Text(iconError ?? "Changes Vela's accent colours everywhere. The app icon switches too (iOS shows a short notice when it does). \u{201C}Colours Follow the Song\u{201D} tints Vela with each song's own visualizer colour while it plays, and falls back to the theme when nothing is loaded.")
        }
    }

    private func setIcon(_ option: AppTheme) {
        guard UIApplication.shared.supportsAlternateIcons,
              UIApplication.shared.alternateIconName != option.iconName else { return }
        UIApplication.shared.setAlternateIconName(option.iconName) { error in
            DispatchQueue.main.async { iconError = error.map { "Couldn't change the icon: \($0.localizedDescription)" } }
        }
    }
}
