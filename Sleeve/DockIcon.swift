import AppKit

/// With "Hide Dock icon" on, Sleeve is a menu bar app while no window is open. macOS shows an app's own menus
/// (Sleeve ▸ Settings…) only for a regular app, so Sleeve is one, Dock icon included, while a window is open.
@MainActor
enum DockIcon {
    private static var observing = false

    static func update() {
        guard let app = NSApp else { return }
        startObserving()
        let windowOpen = app.windows.contains { w in
            w.styleMask.contains(.titled) && !(w is NSPanel) && (w.isVisible || w.isMiniaturized)
        }
        let policy: NSApplication.ActivationPolicy = UserDefaults.standard.bool(forKey: Pref.hideDock) && !windowOpen ? .accessory : .regular
        guard app.activationPolicy() != policy else { return }
        app.setActivationPolicy(policy)
        if policy == .regular && windowOpen { app.activate(ignoringOtherApps: true) }  // so the menu bar shows Sleeve's menus
    }

    private static func startObserving() {
        guard !observing else { return }
        observing = true
        // occlusion changes catch a window that appears without becoming key (Settings opened from the menu bar icon)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
                     NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                // willClose comes while the window is still up: look again once it has gone
                DispatchQueue.main.async { MainActor.assumeIsolated { update() } }
            }
        }
    }
}
