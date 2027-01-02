import AppKit

/// Solfin shows in the Dock only while a main window is open (visible or minimized);
/// otherwise it lives in the menu bar alone.
enum DockPolicy {
    static func activationPolicy(visibleMainWindows: Int, miniaturizedMainWindows: Int) -> NSApplication.ActivationPolicy {
        visibleMainWindows > 0 || miniaturizedMainWindows > 0 ? .regular : .accessory
    }

    /// SwiftUI names `WindowGroup(id: "main")` windows "main", "main-AppWindow-1", ...
    static func isMainWindowIdentifier(_ identifier: String?) -> Bool {
        guard let identifier else { return false }
        return identifier == "main" || identifier.hasPrefix("main-")
    }

    /// Dock-icon click / relaunch. With no visible window Solfin opens (or restores) the main window
    /// itself, so the system must not also run SwiftUI's default "open a new window".
    static func letSystemHandleReopen(hasVisibleWindows: Bool) -> Bool { hasVisibleWindows }

    /// A closed SwiftUI window can linger in `NSApp.windows`; only bring back ones still on screen or minimized.
    static func canReuseMainWindow(isVisible: Bool, isMiniaturized: Bool) -> Bool { isVisible || isMiniaturized }
}
