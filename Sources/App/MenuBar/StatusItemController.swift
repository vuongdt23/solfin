import AppKit
import Combine
import SwiftUI

/// Owns the Solfin status item: draws the live eclipse-jellyfish icon, runs its swim and
/// "starting" breathe animations, and toggles the control-center panel.
@MainActor
final class StatusItemController: NSObject {
    private let appState: AppState
    private let nowPlaying: NowPlaying
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let panel = MenuBarPanel()
    private var hostingView: NSView?
    private lazy var store: MenuBarPanelStore = {
        let store = MenuBarPanelStore(appState: appState, nowPlaying: nowPlaying)
        store.onPlayed = { [weak self] in self?.closePanel() }
        store.onPlaybackError = { [weak self] in
            guard let self, !self.panel.isShown else { return }
            self.openPanel()
        }
        return store
    }()
    private var cancellables: Set<AnyCancellable> = []

    private var appearance = MenuBarIconAppearance.idle
    private var drawnKey = -1
    private var swimPhase: Double = 0
    private var swimTimer: Timer?
    private var swimStarted = Date()
    private var breatheTimer: Timer?

    private static let swimCycle: TimeInterval = 2.6
    private static let swimCycles = 2.0

    init(appState: AppState, nowPlaying: NowPlaying) {
        self.appState = appState
        self.nowPlaying = nowPlaying
        super.init()
        configureButton()
        panel.onDismiss = { [weak self] in self?.statusItem.button?.highlight(false) }
        panel.ignoredWindows = { [weak self] in [self?.statusItem.button?.window].compactMap { $0 } }
        nowPlaying.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        refresh()
    }

    // MARK: Button

    private func configureButton() {
        guard let button = statusItem.button else { return }
        button.image = MenuBarIconRenderer.image(.idle)
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(buttonClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.addTrackingArea(NSTrackingArea(rect: .zero,
                                              options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                              owner: self, userInfo: nil))
        button.setAccessibilityLabel("Solfin")
        button.toolTip = "Solfin"
    }

    @objc private func buttonClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showContextMenu()
        } else {
            togglePanel()
        }
    }

    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) { startSwim() }
    @objc(mouseExited:) func mouseExited(with event: NSEvent) {}

    private func showContextMenu() {
        closePanel()
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Solfin", action: #selector(openSolfin), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Solfin", action: #selector(quit), keyEquivalent: "q").target = self
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func openSolfin() { AppLifecycle.shared?.openMainWindow() }
    @objc private func openSettings() { AppLifecycle.shared?.openSettings() }
    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: Panel

    func togglePanel() {
        panel.isShown ? closePanel() : openPanel()
    }

    func closePanel() { panel.dismiss() }

    private func openPanel() {
        guard let button = statusItem.button, let window = button.window,
              let screen = window.screen ?? NSScreen.main else { return }
        let content = hostingView ?? makeContent()
        hostingView = content
        store.panelOpened()
        // Until SwiftUI reports its measured height, open at a sensible default; it then resizes to fit.
        let height = panelContentHeight > 0 ? min(panelContentHeight, MenuBarPanelView.maxHeight) : 420
        content.frame.size = NSSize(width: MenuBarPanelView.width, height: height)
        panel.show(content: content, under: window.frame, on: screen)
        button.highlight(true)
    }

    private func makeContent() -> NSView {
        let root = MenuBarPanelView(store: store, nowPlaying: nowPlaying, appState: appState,
                                    onClose: { [weak self] in self?.closePanel() },
                                    onHeightChange: { [weak self] height in self?.panelContentHeight = height })
        let view = NSHostingView(rootView: root)
        view.sizingOptions = []   // the panel sizes itself from the reported content height
        view.frame.size = view.fittingSize
        return view
    }

    private var panelContentHeight: CGFloat = 0 {
        didSet {
            guard abs(panelContentHeight - oldValue) > 0.5, panel.isShown else { return }
            panel.resize(toFit: min(panelContentHeight, MenuBarPanelView.maxHeight))
        }
    }

    // MARK: Icon state

    private func refresh() {
        let next = MenuBarIconAppearance.make(isActive: nowPlaying.isActive, state: nowPlaying.state,
                                              isLaunching: nowPlaying.isLaunching,
                                              position: nowPlaying.positionSeconds,
                                              duration: nowPlaying.durationSeconds)
        let previous = appearance
        appearance = next
        if next.phase == .playing && previous.phase != .playing { startSwim() }
        next.phase == .starting ? startBreathing() : stopBreathing()
        if next.redrawKey != drawnKey { redraw() }
        updateAccessibility()
    }

    private func redraw() {
        drawnKey = appearance.redrawKey
        statusItem.button?.image = MenuBarIconRenderer.image(appearance, swim: swimPhase)
    }

    private func updateAccessibility() {
        let title = nowPlaying.itemName ?? "Now Playing"
        let label: String
        switch appearance.phase {
        case .idle: label = "Solfin"
        case .starting: label = "Solfin, starting \(title)"
        case .playing:
            label = appearance.progress.map { "Solfin, playing \(title), \(Int($0 * 100))%" } ?? "Solfin, playing \(title)"
        case .paused: label = "Solfin, paused \(title)"
        }
        statusItem.button?.setAccessibilityLabel(label)
        statusItem.button?.toolTip = appearance.phase == .idle ? "Solfin" : title
    }

    // MARK: Animation

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func startSwim() {
        guard !reduceMotion, swimTimer == nil else { return }
        swimStarted = Date()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.swimTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        swimTimer = timer
    }

    private func swimTick() {
        let elapsed = Date().timeIntervalSince(swimStarted)
        if elapsed >= Self.swimCycle * Self.swimCycles {
            swimTimer?.invalidate()
            swimTimer = nil
            swimPhase = 0
        } else {
            swimPhase = (elapsed / Self.swimCycle).truncatingRemainder(dividingBy: 1)
        }
        redraw()
    }

    private func startBreathing() {
        guard breatheTimer == nil else { return }
        if reduceMotion {
            statusItem.button?.alphaValue = 0.7
            return
        }
        let start = Date()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                let t = Date().timeIntervalSince(start)
                self?.statusItem.button?.alphaValue = 0.75 + 0.25 * cos(2 * .pi * t / 1.6)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        breatheTimer = timer
    }

    private func stopBreathing() {
        breatheTimer?.invalidate()
        breatheTimer = nil
        statusItem.button?.alphaValue = 1
    }
}
