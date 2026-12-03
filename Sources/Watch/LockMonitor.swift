import Foundation

/// Notices when the phone's screen is locked (as opposed to swiping home), so Watch can skip
/// auto Picture in Picture then: iOS can't start PiP on the lock screen, and trying left the page
/// stuck in a half-started PiP / full-screen state that blocked every tap after unlocking.
enum LockMonitor {
    static let didLock = Notification.Name("VelaDeviceDidLock")
    private(set) static var lastLock = Date.distantPast
    private static var started = false

    static func start() {
        guard !started else { return }
        started = true
        let callback: CFNotificationCallback = { _, _, _, _, _ in
            DispatchQueue.main.async {
                LockMonitor.lastLock = Date()
                NotificationCenter.default.post(name: LockMonitor.didLock, object: nil)
            }
        }
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), nil, callback,
            "com.apple.springboard.lockcomplete" as CFString, nil, .deliverImmediately
        )
    }

    /// True if the screen was locked within the last couple of seconds.
    static var lockedRecently: Bool {
        Date().timeIntervalSince(lastLock) < 2
    }
}
