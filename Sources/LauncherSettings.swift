import LocalAuthentication
import SwiftUI

extension AppMode: CaseIterable, Identifiable {
    static var allCases: [AppMode] { [.video, .music, .browse] }
    var id: String { rawValue }

    var title: String {
        switch self {
        case .video: return "Watch"
        case .music: return "Listen"
        case .browse: return "Browse"
        }
    }

    var subtitle: String {
        switch self {
        case .video: return "Browse and watch videos, ad-free"
        case .music: return "Your library, playlists and downloads"
        case .browse: return "Any website, without the ads"
        }
    }

    var symbol: String {
        switch self {
        case .video: return "play.rectangle.fill"
        case .music: return "music.note"
        case .browse: return "safari.fill"
        }
    }

    var accent: Color {
        switch self {
        case .video: return .watchAccent
        case .music: return .listenAccent
        case .browse: return .browseAccent
        }
    }
}

/// What sits behind the launcher.
enum LauncherBackground: String, CaseIterable, Identifiable {
    case plain, orbGlow, visualizer

    var id: String { rawValue }
    var label: String {
        switch self {
        case .plain: return "Plain"
        case .orbGlow: return "Orb Glow"
        case .visualizer: return "Visualizer"
        }
    }
}

/// Launcher order, hidden sections and Face ID locks (stored as comma-separated mode names).
enum LauncherPrefs {
    static func order(_ raw: String) -> [AppMode] {
        var modes = raw.split(separator: ",").compactMap { AppMode(rawValue: String($0)) }
        for mode in AppMode.allCases where !modes.contains(mode) { modes.append(mode) }
        return modes
    }

    static func set(_ raw: String) -> Set<AppMode> {
        Set(raw.split(separator: ",").compactMap { AppMode(rawValue: String($0)) })
    }

    static func encode<S: Sequence>(_ modes: S) -> String where S.Element == AppMode {
        modes.map(\.rawValue).joined(separator: ",")
    }

    static func isLocked(_ mode: AppMode) -> Bool {
        set(UserDefaults.standard.string(forKey: "lockedModes") ?? "").contains(mode)
    }
}

/// Face ID (or the passcode) for locked sections.
enum SectionLock {
    /// Whether this phone can ask (it needs a passcode set).
    static var available: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    static var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        default: return "Passcode"
        }
    }

    @MainActor static func unlock(_ mode: AppMode) async -> Bool {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return true }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock \(mode.title)")
        } catch {
            return false
        }
    }
}

/// Covers a locked section until Face ID says yes.
struct SectionLockView: View {
    let mode: AppMode
    let onUnlocked: () -> Void
    let onBack: () -> Void
    @State private var asking = false

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(mode.accent)
                Text("\(mode.title) is locked").font(.title2.weight(.bold))
                Button {
                    ask()
                } label: {
                    Label("Unlock with \(SectionLock.biometryName)", systemImage: SectionLock.biometryName == "Touch ID" ? "touchid" : "faceid")
                        .font(.headline)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(mode.accent))
                        .foregroundStyle(.black)
                }
                Button("Back to Menu", action: onBack)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { ask() }
    }

    private func ask() {
        guard !asking else { return }
        asking = true
        Task {
            let ok = await SectionLock.unlock(mode)
            asking = false
            if ok { onUnlocked() }
        }
    }
}

/// Launcher › Customise: order, hide, background and Face ID locks.
struct LauncherSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("launcherOrder") private var orderRaw = ""
    @AppStorage("launcherHidden") private var hiddenRaw = ""
    @AppStorage("launcherBackground") private var background: LauncherBackground = .plain
    @AppStorage("lockedModes") private var lockedRaw = ""
    @AppStorage("orbEnabled") private var orbEnabled = true
    @AppStorage(LauncherHome.key) private var homeOn = true

    var body: some View {
        let order = LauncherPrefs.order(orderRaw)
        let hidden = LauncherPrefs.set(hiddenRaw)
        let locked = LauncherPrefs.set(lockedRaw)
        NavigationStack {
            List {
                Section {
                    ForEach(order) { mode in
                        HStack(spacing: 12) {
                            Image(systemName: mode.symbol)
                                .foregroundStyle(.black)
                                .frame(width: 32, height: 32)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(mode.accent))
                            Text(mode.title)
                            Spacer()
                            Toggle("Show \(mode.title)", isOn: Binding(
                                get: { !hidden.contains(mode) },
                                set: { show in setHidden(mode, !show, current: hidden, order: order) }))
                                .labelsHidden()
                        }
                    }
                    .onMove { source, destination in
                        var modes = order
                        modes.move(fromOffsets: source, toOffset: destination)
                        orderRaw = LauncherPrefs.encode(modes)
                    }
                } header: {
                    Text("Sections")
                } footer: {
                    Text("Drag to reorder. Switch one off to hide it from the launcher (at least one stays).")
                }

                Section {
                    Picker("Background", selection: $background) {
                        ForEach(LauncherBackground.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Pet Orb", isOn: $orbEnabled)
                    Toggle("Home Screen Extras", isOn: $homeOn)
                } header: {
                    Text("Look")
                } footer: {
                    Text("Visualizer shows the song playing (powered down when nothing is). Orb Glow breathes in your orb's colour. Home Screen Extras adds the song playing, a line about today and shortcuts; off brings back the classic launcher.")
                }

                Section {
                    ForEach(order) { mode in
                        Toggle(isOn: Binding(
                            get: { locked.contains(mode) },
                            set: { on in
                                var set = locked
                                if on { set.insert(mode) } else { set.remove(mode) }
                                lockedRaw = LauncherPrefs.encode(order.filter { set.contains($0) })
                            })) {
                            Label("Lock \(mode.title)", systemImage: "lock")
                        }
                        .disabled(!SectionLock.available)
                    }
                } header: {
                    Text(SectionLock.biometryName)
                } footer: {
                    Text(SectionLock.available
                         ? "Locked sections ask for \(SectionLock.biometryName) each time they open, and again after Vela has been in the background."
                         : "Set a passcode on this iPhone to lock sections.")
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Launcher")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func setHidden(_ mode: AppMode, _ hide: Bool, current: Set<AppMode>, order: [AppMode]) {
        var set = current
        if hide { set.insert(mode) } else { set.remove(mode) }
        guard set.count < AppMode.allCases.count else { return }
        hiddenRaw = LauncherPrefs.encode(order.filter { set.contains($0) })
    }
}
