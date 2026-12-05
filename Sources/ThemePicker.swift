import SwiftUI
import UIKit

/// Theme and app icon choice (in Listen's Settings).
struct ThemeSection: View {
    @AppStorage("theme") private var theme: AppTheme = .vela
    @AppStorage("iconFollowsTheme") private var iconFollowsTheme = true
    @AppStorage("moodTheme") private var moodTheme = false
    @State private var iconError: String?
    @State private var currentIcon = AppIconStyle.current

    var body: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(AppTheme.allCases) { option in
                        Button {
                            Haptics.tap()
                            theme = option
                            if iconFollowsTheme {
                                AppIconStyle.apply(AppIconStyle(theme: option)) { iconError = $0 }
                                currentIcon = AppIconStyle(theme: option)
                            }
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
            NavigationLink {
                IconPickerView()
            } label: {
                HStack {
                    Text("App Icon")
                    Spacer()
                    Text(iconFollowsTheme ? "Matches Theme" : currentIcon.name)
                        .foregroundStyle(.secondary)
                    Image(currentIcon.preview)
                        .resizable()
                        .frame(width: 30, height: 30)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }
            .onAppear { currentIcon = AppIconStyle.current }
            Toggle("Colours Follow the Song", isOn: $moodTheme)
        } header: {
            Text("Theme")
        } footer: {
            Text(iconError ?? "Changes Vela's accent colours everywhere. App Icon has 30 styles, including multi-colour and gradients, or can match the theme. \u{201C}Colours Follow the Song\u{201D} tints Vela with each song's own visualizer colour while it plays, and falls back to the theme when nothing is loaded.")
        }
    }
}
