import SwiftUI

/// SponsorBlock categories (https://sponsor.ajay.app), with plain-English names.
enum SponsorCategory: String, CaseIterable, Identifiable {
    case sponsor, selfpromo, interaction, intro, outro, preview, filler
    case musicOfftopic = "music_offtopic"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sponsor: return "Sponsor reads"
        case .selfpromo: return "Self-promotion"
        case .interaction: return "\u{201C}Like and subscribe\u{201D} reminders"
        case .intro: return "Intros and intermissions"
        case .outro: return "End cards and credits"
        case .preview: return "Recaps and previews"
        case .filler: return "Filler tangents"
        case .musicOfftopic: return "Non-music parts of music videos"
        }
    }

    static let defaults: Set<SponsorCategory> = [.sponsor, .selfpromo, .interaction]

    static var enabledSet: Set<SponsorCategory> {
        guard let saved = UserDefaults.standard.string(forKey: "sbCategories") else { return defaults }
        return Set(saved.split(separator: ",").compactMap { SponsorCategory(rawValue: String($0)) })
    }

    static var isOn: Bool { UserDefaults.standard.object(forKey: "sbEnabled") as? Bool ?? true }

    /// The settings as a script for the page.
    static var pageSettingsScript: String {
        let list = enabledSet.map { "'\($0.rawValue)'" }.joined(separator: ",")
        let hideShorts = UserDefaults.standard.object(forKey: "hideShorts") as? Bool ?? true
        return "window.__velaSponsorBlock = { enabled: \(isOn), categories: [\(list)] }; window.__velaHideShorts = \(hideShorts);"
    }

    static func name(for raw: String) -> String {
        SponsorCategory(rawValue: raw)?.title.lowercased() ?? "segment"
    }
}

/// Watch's settings: ad blocking info, Picture in Picture and SponsorBlock.
struct WatchSettingsSheet: View {
    @ObservedObject var model: WatchModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("autoPiP") private var autoPiP = true
    @AppStorage("sbEnabled") private var sponsorBlock = true
    @AppStorage("hideShorts") private var hideShorts = true
    @State private var categories = SponsorCategory.enabledSet

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Network filter", value: model.rulesActive ? "Active" : "Not loaded")
                    LabeledContent("Video ads skipped", value: "\(model.adsSkipped)")
                    LabeledContent("Sponsor segments skipped", value: "\(model.sponsorsSkipped)")
                } header: {
                    Text("This Session")
                } footer: {
                    Text("Ad and tracking requests are blocked before they load, ad data is removed from videos before they play, promo cards and popups are hidden, and any ad that slips through is muted and skipped.")
                }

                Section {
                    Toggle("Hide Shorts", isOn: $hideShorts)
                } footer: {
                    Text("Removes Shorts from the home page, search, subscriptions and the tab bar. A Short you open from a link plays as a normal video.")
                }

                Section {
                    Toggle("Auto Picture in Picture", isOn: $autoPiP)
                } footer: {
                    Text("Floats the playing video when you swipe home. Dragging a video down always minimises it.")
                }

                Section {
                    Toggle("Skip Segments (SponsorBlock)", isOn: $sponsorBlock)
                    if sponsorBlock {
                        ForEach(SponsorCategory.allCases) { category in
                            Toggle(category.title, isOn: Binding(
                                get: { categories.contains(category) },
                                set: { on in
                                    if on { categories.insert(category) } else { categories.remove(category) }
                                }
                            ))
                            .font(.subheadline)
                        }
                    }
                } header: {
                    Text("SponsorBlock")
                } footer: {
                    Text("Uses SponsorBlock's community-submitted segments. Only a short fragment of a hash of each video's ID is sent, so it can't tell exactly what you watch. Seek back into a skipped part to watch it.")
                }
            }
            .navigationTitle("Watch Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onChange(of: sponsorBlock) { _ in apply() }
            .onChange(of: hideShorts) { _ in apply() }
            .onChange(of: categories) { _ in apply() }
        }
        .tint(.watchAccent)
    }

    private func apply() {
        UserDefaults.standard.set(categories.map(\.rawValue).sorted().joined(separator: ","), forKey: "sbCategories")
        model.applySponsorBlockSettings()
    }
}
