import AppKit

/// Floating, non-activating panel under the status item.
///
/// It can become key (so the search field takes typing) without activating Solfin. mpv stays the
/// frontmost app, so the keyboard goes straight back to it when the panel closes, and the panel
/// shows over full-screen Spaces without a Space switch.
final class MenuBarPanel: NSPanel {
    var onDismiss: (() -> Void)?
    /// Windows whose clicks must not dismiss the panel (e.g. the status item's own button window).
    var ignoredWindows: () -> [NSWindow] = { [] }

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private(set) var isShown = false

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                   styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                   backing: .buffered, defer: true)
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = false
        isFloatingPanel = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func show(content: NSView, under iconRect: CGRect, on screen: NSScreen) {
        if contentView !== content { contentView = content }
        let fitting = content.fittingSize
        let target = PanelPlacement.frame(iconRect: iconRect,
                                          panelSize: CGSize(width: max(fitting.width, 360), height: fitting.height),
                                          visibleFrame: screen.visibleFrame)
        isShown = true
        installMonitors()
        if reduceMotion {
            setFrame(target, display: true)
            alphaValue = 1
            makeKeyAndOrderFront(nil)
            return
        }
        setFrame(target.offsetBy(dx: 0, dy: 4), display: false)
        alphaValue = 0
        makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
            animator().setFrame(target, display: true)
        }
    }

    func dismiss() {
        guard isShown else { return }
        isShown = false
        removeMonitors()
        let finish = { [weak self] in
            guard let self, !self.isShown else { return }
            self.orderOut(nil)
            self.alphaValue = 1
        }
        if reduceMotion {
            finish()
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.12
                animator().alphaValue = 0
            }, completionHandler: finish)
        }
        onDismiss?()
    }

    /// Grow or shrink to `height`, keeping the top edge pinned under the menu bar.
    func resize(toFit height: CGFloat) {
        guard let screen = screen ?? NSScreen.main else { return }
        let top = frame.maxY
        let minY = screen.visibleFrame.minY + 8
        let h = max(60, min(height, top - minY))
        guard abs(h - frame.height) > 0.5 else { return }
        let target = NSRect(x: frame.minX, y: top - h, width: frame.width, height: h)
        if reduceMotion || !isVisible {
            setFrame(target, display: true)
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                animator().setFrame(target, display: true)
            }
        }
    }

    override func resignKey() {
        super.resignKey()
        // Losing key to another of our windows (e.g. Settings) or anything else closes the panel.
        if isShown { dismiss() }
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }

    private func installMonitors() {
        removeMonitors()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            self?.dismiss()
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            if let w = event.window, w !== self, !self.ignoredWindows().contains(where: { $0 === w }) {
                self.dismiss()
            }
            return event
        }
    }

    private func removeMonitors() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
    }
}
