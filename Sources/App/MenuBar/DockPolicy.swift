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
}
