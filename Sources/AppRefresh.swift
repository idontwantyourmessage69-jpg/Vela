import SwiftUI

/// Refreshing Vela's 7 days from inside Vela. Vela can't sign itself, but SideStore has a
/// "Refresh All Apps" action in Shortcuts, so Vela runs a shortcut that calls it.
/// SideStore then reinstalls Vela (which closes it), and the next launch sees the new date.
enum AppRefresh {
    static let nameKey = "refreshShortcutName"
    static let readyKey = "refreshShortcutReady"
    static let defaultName = "Refresh Vela"
    private static let lastExpiryKey = "refreshLastExpiry"

    static var shortcutName: String {
        let name = UserDefaults.standard.string(forKey: nameKey)?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? defaultName : name
    }

    static var isReady: Bool { UserDefaults.standard.bool(forKey: readyKey) }

    /// Runs the user's refresh shortcut in Shortcuts.
    static func run() {
        let allowed = CharacterSet.alphanumerics
        let name = shortcutName.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        if let url = URL(string: "shortcuts://run-shortcut?name=\(name)") {
            UIApplication.shared.open(url)
        }
    }

    static func openShortcuts() {
        if let url = URL(string: "shortcuts://") { UIApplication.shared.open(url) }
    }

    static func openSideStore() {
        if let url = URL(string: "sidestore://") { UIApplication.shared.open(url) }
    }

    /// True when this launch has a later expiry date than the last one (Vela was just refreshed).
    /// Worked out once per launch; it also remembers today's date for next time.
    static let refreshedThisLaunch: Bool = {
        guard let date = AppExpiry.date else { return false }
        let defaults = UserDefaults.standard
        let old = defaults.double(forKey: lastExpiryKey)
        let new = date.timeIntervalSince1970
        defaults.set(new, forKey: lastExpiryKey)
        return old > 0 && new > old + 3600
    }()
}

/// Launcher: a green "Refreshed" note for the launch right after a refresh. Tap to hide.
struct RefreshedBanner: View {
    @State private var hidden = false

    var body: some View {
        if AppRefresh.refreshedThisLaunch, !hidden, let date = AppExpiry.date {
            Button {
                withAnimation { hidden = true }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Vela was refreshed")
                            .font(.subheadline.weight(.semibold))
                        Text("Good until \(date.formatted(.dateTime.weekday(.wide).month().day().hour().minute()))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.green.opacity(0.14))
                )
            }
            .buttonStyle(.plain)
            .transition(.opacity)
        }
    }
}

/// Settings page: how long Vela has left, a Refresh Now button, and how to make the shortcut.
struct RefreshSetupView: View {
    var inSheet = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppRefresh.nameKey) private var name = AppRefresh.defaultName
    @AppStorage(AppRefresh.readyKey) private var ready = false

    var body: some View {
        List {
            Section {
                if let date = AppExpiry.date {
                    LabeledContent("Stops opening", value: date.formatted(.dateTime.weekday(.abbreviated).month().day().hour().minute()))
                    LabeledContent("Time left", value: timeLeft(date))
                } else {
                    Text("Vela couldn't read its expiry date (this happens in builds not signed by SideStore).")
                        .foregroundStyle(.secondary)
                }
                Button {
                    Haptics.tap()
                    AppRefresh.run()
                } label: {
                    Label("Refresh Now", systemImage: "arrow.clockwise.circle.fill")
                        .font(.body.weight(.semibold))
                }
                .disabled(!ready)
            } footer: {
                Text(ready
                     ? "Turn on LocalDevVPN first. Vela closes while SideStore reinstalls it \u{2013} that's normal. Open it again and the launcher shows the new date."
                     : "Make the shortcut below once, then turn on \u{201C}I've Made the Shortcut\u{201D}.")
            }

            Section {
                step(1, "Open Shortcuts and tap **+** to make a new shortcut. Name it **\(name.isEmpty ? AppRefresh.defaultName : name)**.")
                step(2, "If LocalDevVPN has a **Connect** action in Shortcuts, add it first. If not, just switch LocalDevVPN on yourself before refreshing.")
                step(3, "Add SideStore's **Refresh All Apps** action (search \u{201C}Refresh\u{201D}; it may show the AltStore icon). Leave nothing after it \u{2013} SideStore closes Vela partway through.")
                step(4, "Come back here and turn on **I've Made the Shortcut**.")
                Button { AppRefresh.openShortcuts() } label: {
                    Label("Open Shortcuts", systemImage: "square.2.layers.3d")
                }
            } header: {
                Text("One-Time Setup")
            }

            Section {
                TextField(AppRefresh.defaultName, text: $name)
                    .autocorrectionDisabled()
                Toggle("I've Made the Shortcut", isOn: $ready)
            } header: {
                Text("Shortcut Name")
            } footer: {
                Text("Must match the shortcut's name exactly. With this on, tapping the refresh countdown on the launcher runs it too.")
            }

            Section {
                Text("In Shortcuts \u{2192} Automation, add a **Time of Day** automation (say 3 am daily), choose **Run Immediately**, and have it run **\(name.isEmpty ? AppRefresh.defaultName : name)**. Vela then never runs out, as long as LocalDevVPN is on (its Connect On Demand option helps).")
                Text("If Shortcuts says \u{201C}the operation took too long\u{201D}, the refresh usually still worked \u{2013} SideStore \u{2192} Settings \u{2192} View Refresh Attempts shows for sure.")
                    .foregroundStyle(.secondary)
                Button { AppRefresh.openSideStore() } label: {
                    Label("Open SideStore", systemImage: "arrow.up.forward.app")
                }
            } header: {
                Text("Hands-Free and Troubleshooting")
            }
        }
        .navigationTitle("Refresh Vela")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if inSheet {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.accentColor.opacity(0.2)))
            Text(text)
                .font(.subheadline)
        }
    }

    private func timeLeft(_ date: Date) -> String {
        let left = date.timeIntervalSinceNow
        if left <= 0 { return "Expired" }
        let hours = Int(left / 3600)
        if hours < 24 { return "\(hours) hour\(hours == 1 ? "" : "s")" }
        let days = hours / 24
        return "\(days) day\(days == 1 ? "" : "s"), \(hours % 24) h"
    }
}
