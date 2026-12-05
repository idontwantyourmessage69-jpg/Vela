import SwiftUI
import UIKit

/// Every app icon Vela ships (all the "Bold V"). Rendered by tools/make-theme-icons.ps1; the
/// alternate names must also be listed in project.yml.
enum AppIconStyle: String, CaseIterable, Identifiable {
    // Theme colours (raw values match AppTheme).
    case vela, ocean, sunset, forest, gold, mono, aurora, cherry, midnight, lava, lavender, mint
    // Solid
    case ruby, snow, violet, sky, lime, amber
    // Multi-colour (a colour per bar)
    case rainbow, neon, pastel, fire, ice, retro
    // Gradients
    case synthwave, sunrise, northern, candy, ember, deepSea

    enum Group: String, CaseIterable, Identifiable {
        case theme = "Theme Colours"
        case solid = "Solid"
        case multi = "Multi-Colour"
        case gradient = "Gradient"
        var id: String { rawValue }

        var footer: String {
            switch self {
            case .theme: return "Each theme's two accent colours, from the tips down to the point."
            case .solid: return "One colour."
            case .multi: return "A different colour on every bar."
            case .gradient: return "A blend running across the whole V."
            }
        }
    }

    var id: String { rawValue }

    var group: Group {
        switch self {
        case .vela, .ocean, .sunset, .forest, .gold, .mono, .aurora, .cherry, .midnight, .lava, .lavender, .mint: return .theme
        case .ruby, .snow, .violet, .sky, .lime, .amber: return .solid
        case .rainbow, .neon, .pastel, .fire, .ice, .retro: return .multi
        case .synthwave, .sunrise, .northern, .candy, .ember, .deepSea: return .gradient
        }
    }

    var name: String {
        switch self {
        case .deepSea: return "Deep Sea"
        default: return rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }

    /// Asset name without spaces ("DeepSea").
    private var assetSuffix: String { name.replacingOccurrences(of: " ", with: "") }

    /// Alternate icon name (nil = the main icon).
    var iconName: String? { self == .vela ? nil : "AppIcon-\(assetSuffix)" }
    var preview: String { "IconPreview-\(assetSuffix)" }

    init(theme: AppTheme) {
        self = AppIconStyle(rawValue: theme.rawValue) ?? .vela
    }

    /// The icon on the home screen right now.
    static var current: AppIconStyle {
        let name = UIApplication.shared.alternateIconName
        return allCases.first { $0.iconName == name } ?? .vela
    }

    static func apply(_ style: AppIconStyle, onError: @escaping (String?) -> Void) {
        guard UIApplication.shared.supportsAlternateIcons,
              UIApplication.shared.alternateIconName != style.iconName else { return }
        UIApplication.shared.setAlternateIconName(style.iconName) { error in
            DispatchQueue.main.async {
                onError(error.map { "Couldn't change the icon: \($0.localizedDescription)" })
                WidgetBridge.shared.update(player: AppServices.player, library: AppServices.library)
            }
        }
    }
}

/// Settings › App Icon: pick any icon, grouped by style.
struct IconPickerView: View {
    @AppStorage("iconFollowsTheme") private var iconFollowsTheme = true
    @AppStorage("theme") private var theme: AppTheme = .vela
    @State private var selected = AppIconStyle.current
    @State private var error: String?

    private let columns = [GridItem(.adaptive(minimum: 72), spacing: 14)]

    var body: some View {
        Form {
            Section {
                Toggle("Match the Theme", isOn: $iconFollowsTheme)
                    .onChange(of: iconFollowsTheme) { on in
                        if on { choose(AppIconStyle(theme: theme), keepFollowing: true) }
                    }
            } footer: {
                Text(error ?? "Picking an icon below turns this off. iOS shows a short notice each time the icon changes.")
            }

            ForEach(AppIconStyle.Group.allCases) { group in
                Section {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(AppIconStyle.allCases.filter { $0.group == group }) { style in
                            Button {
                                Haptics.tap()
                                choose(style, keepFollowing: false)
                            } label: {
                                VStack(spacing: 6) {
                                    Image(style.preview)
                                        .resizable()
                                        .frame(width: 64, height: 64)
                                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .strokeBorder(selected == style ? Color.listenAccent : Color.white.opacity(0.08),
                                                              lineWidth: selected == style ? 3 : 1)
                                        )
                                    Text(style.name)
                                        .font(.caption.weight(selected == style ? .bold : .regular))
                                        .foregroundStyle(selected == style ? Color.primary : Color.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                } header: {
                    Text(group.rawValue)
                } footer: {
                    Text(group.footer)
                }
            }
        }
        .navigationTitle("App Icon")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func choose(_ style: AppIconStyle, keepFollowing: Bool) {
        if !keepFollowing { iconFollowsTheme = false }
        selected = style
        error = nil
        AppIconStyle.apply(style) { error = $0 }
    }
}
