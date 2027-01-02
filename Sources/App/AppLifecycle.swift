import AppKit
import SwiftUI

/// App delegate: owns the shared app state, keeps Solfin alive without windows, switches the
/// Dock icon on and off with the main window, and reopens the main window on request.
@MainActor
final class AppLifecycle: NSObject, NSApplicationDelegate {
    private(set) static var shared: AppLifecycle!

    let appState = AppState()
    let nowPlaying = NowPlaying()

    /// Captured from the main window's SwiftUI environment; reopens a window after all were closed.
    var openWindowAction: OpenWindowAction?
    /// Captured the same way; `showSettingsWindow:` is blocked for SwiftUI Settings on macOS 14+.
    var openSettingsAction: OpenSettingsAction?

    private var observers: [NSObjectProtocol] = []
    private var statusItemController: StatusItemController?

    override init() {
        super.init()
        Self.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItemController = StatusItemController(appState: appState, nowPlaying: nowPlaying)
        #if DEBUG
        // Development aid: `open Solfin.app --args -openMenuBarPanel` shows the panel at launch.
        if ProcessInfo.processInfo.arguments.contains("-openMenuBarPanel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.statusItemController?.togglePanel() }
        }
        #endif
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
                     NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let window = note.object as? NSWindow,
                      DockPolicy.isMainWindowIdentifier(window.identifier?.rawValue) else { return }
                // willClose fires while the window is still on screen; re-evaluate on the next turn.
                DispatchQueue.main.async { self?.updateActivationPolicy() }
            })
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openMainWindow() }
        return DockPolicy.letSystemHandleReopen(hasVisibleWindows: flag)
    }

    func applicationWillTerminate(_ notification: Notification) {
        nowPlaying.stop()
    }

    private var mainWindows: [NSWindow] {
        NSApp.windows.filter { DockPolicy.isMainWindowIdentifier($0.identifier?.rawValue) }
    }

    func updateActivationPolicy() {
        let windows = mainWindows
        let policy = DockPolicy.activationPolicy(
            visibleMainWindows: windows.filter { $0.isVisible && !$0.isMiniaturized }.count,
            miniaturizedMainWindows: windows.filter(\.isMiniaturized).count)
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    func openSettings() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let openSettingsAction {
            openSettingsAction()
        } else {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
    }

    /// Bring back the library window (deminiaturizing or reopening it) and activate Solfin.
    func openMainWindow() {
        NSApp.setActivationPolicy(.regular)
        if let window = mainWindows.first(where: {
            DockPolicy.canReuseMainWindow(isVisible: $0.isVisible, isMiniaturized: $0.isMiniaturized)
        }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindowAction?(id: "main")
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}
