import SwiftUI
import UserNotifications

/// When this copy of Vela stops opening. SideStore signs Vela for 7 days at a time; the date is
/// in the profile it puts inside the app, and a refresh in SideStore puts in a new one.
enum AppExpiry {
    static let notificationID = "vela.refreshReminder"

    /// Read once per launch (a refresh reinstalls Vela, so it relaunches with the new date).
    static let date: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        // The profile is signed data with a readable property list inside.
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
        let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
        return plist?["ExpirationDate"] as? Date
    }()

    /// The countdown shows from this many days before.
    static let warningDays = 3.0

    static func remaining(now: Date = Date()) -> TimeInterval? {
        guard let date else { return nil }
        return date.timeIntervalSince(now)
    }

    /// Schedules "Vela needs a refresh" for one day before it stops opening.
    /// Called at launch and whenever Vela leaves the screen.
    static func scheduleReminder() {
        // Notes this launch's date, so a refresh shows "Vela was refreshed" on the launcher.
        _ = AppRefresh.refreshedThisLaunch
        guard let date else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [notificationID])
        let fire = date.addingTimeInterval(-24 * 3600)
        guard fire > Date().addingTimeInterval(60) else { return }

        Task {
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Vela needs a refresh"
            content.body = "Refresh Vela today (tap the countdown on the launcher, or use SideStore). It stops opening \(date.formatted(date: .omitted, time: .shortened)) tomorrow."
            content.sound = .default
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: notificationID, content: content, trigger: trigger))
        }
    }

    /// "2 days left", "9 hours left", or nil when there's more than three days to go.
    static func countdown(now: Date = Date()) -> String? {
        guard let left = remaining(now: now), left <= warningDays * 86400 else { return nil }
        if left <= 0 { return "Expired \u{2013} refresh in SideStore" }
        let hours = Int(left / 3600)
        if hours < 1 { return "Less than an hour left" }
        if hours < 24 { return "\(hours) hour\(hours == 1 ? "" : "s") left" }
        let days = Int((left / 86400).rounded(.up))
        return "\(days) day\(days == 1 ? "" : "s") left"
    }
}

/// Launcher: shown only in the last three days before Vela needs a refresh. Tap to open SideStore.
struct ExpiryBanner: View {
    @AppStorage(AppRefresh.readyKey) private var shortcutReady = false
    @State private var showSetup = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            if let text = AppExpiry.countdown(now: timeline.date), let date = AppExpiry.date {
                let urgent = date.timeIntervalSince(timeline.date) < 86400
                Button {
                    Haptics.tap()
                    if shortcutReady { AppRefresh.run() } else { showSetup = true }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.clockwise.circle.fill")
                            .font(.title2)
                            .foregroundStyle(urgent ? Color.orange : Color.yellow)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(shortcutReady ? "Tap to refresh Vela" : "Refresh Vela")
                                .font(.subheadline.weight(.semibold))
                            Text("\(text) \u{00B7} stops opening \(date.formatted(.dateTime.weekday(.wide).hour().minute()))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill((urgent ? Color.orange : Color.yellow).opacity(0.14))
                    )
                }
                .buttonStyle(.plain)
                .accessibilityHint(shortcutReady ? "Runs your refresh shortcut" : "Shows how to refresh from Vela")
                .contextMenu {
                    Button { AppRefresh.openSideStore() } label: { Label("Open SideStore", systemImage: "arrow.up.forward.app") }
                    Button { showSetup = true } label: { Label("Refresh Settings", systemImage: "gearshape") }
                }
            }
        }
        .sheet(isPresented: $showSetup) {
            NavigationStack { RefreshSetupView(inSheet: true) }
        }
    }
}
