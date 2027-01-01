import AppKit
import PlaybackEngine

/// What the menu bar "eclipse jellyfish" should show for the current playback state.
enum MenuBarIconPhase: Equatable {
    case idle, starting, playing, paused
}

struct MenuBarIconAppearance: Equatable {
    var phase: MenuBarIconPhase
    /// 0...1 fraction of the halo filled; nil means no progress arc.
    var progress: Double?
    var trackOpacity: Double
    var arcOpacity: Double
    var showsPauseBars: Bool

    static let idle = MenuBarIconAppearance(phase: .idle, progress: nil, trackOpacity: 0.9,
                                            arcOpacity: 0, showsPauseBars: false)

    static func make(isActive: Bool, state: PlaybackController.State, isLaunching: Bool,
                     position: Double, duration: Double) -> MenuBarIconAppearance {
        switch state {
        case .idle, .stopped:
            return .idle
        case .starting:
            if isLaunching || !isActive {
                return MenuBarIconAppearance(phase: .starting, progress: nil, trackOpacity: 0.9,
                                             arcOpacity: 0, showsPauseBars: false)
            }
            // Queue transition between items: keep the playing look.
            return playback(phase: .playing, position: position, duration: duration)
        case .playing:
            return playback(phase: .playing, position: position, duration: duration)
        case .paused:
            return playback(phase: .paused, position: position, duration: duration)
        }
    }

    private static func playback(phase: MenuBarIconPhase, position: Double, duration: Double) -> MenuBarIconAppearance {
        var fraction: Double?
        if duration.isFinite, duration > 0, position.isFinite {
            fraction = min(max(position / duration, 0), 1)
        }
        return MenuBarIconAppearance(phase: phase, progress: fraction, trackOpacity: 0.28,
                                     arcOpacity: phase == .paused ? 0.6 : 1.0,
                                     showsPauseBars: phase == .paused)
    }

    /// Changes only when the drawn icon would visibly change (whole-percent progress steps).
    var redrawKey: Int {
        let phaseCode: Int
        switch phase {
        case .idle: phaseCode = 0
        case .starting: phaseCode = 1
        case .playing: phaseCode = 2
        case .paused: phaseCode = 3
        }
        let percent = progress.map { Int(($0 * 100).rounded(.down)) + 1 } ?? 0
        return phaseCode * 1000 + percent
    }
}

/// Draws the eclipse jellyfish as an 18x18 pt template image (macOS tints it for the menu bar).
enum MenuBarIconRenderer {
    static let size = NSSize(width: 18, height: 18)
    private static let center = CGPoint(x: 9, y: 9.2)
    private static let bellRadius: CGFloat = 5.2
    private static let haloRadius: CGFloat = 7.6

    /// - Parameter swim: animation phase 0...1 (0 = at rest); bobs the body and sways the tentacles.
    static func image(_ appearance: MenuBarIconAppearance, swim: Double = 0) -> NSImage {
        let image = NSImage(size: size, flipped: true) { _ in
            draw(appearance, swim: swim)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Solfin"
        return image
    }

    private static func draw(_ a: MenuBarIconAppearance, swim: Double) {
        let bob = CGFloat(-1.5 * sin(Double.pi * swim))
        let sway = CGFloat(7 * sin(2 * Double.pi * swim)) * .pi / 180
        let haloCenter = center  // the halo stays put; only the body swims
        let c = CGPoint(x: center.x, y: center.y + bob)

        // Halo track (full semicircle over the top).
        let track = NSBezierPath()
        track.appendArc(withCenter: haloCenter, radius: haloRadius, startAngle: 180, endAngle: 360, clockwise: false)
        stroke(track, width: 1.2, alpha: a.trackOpacity)

        // Progress arc, left end over the top.
        if let p = a.progress, p > 0 {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: haloCenter, radius: haloRadius, startAngle: 180,
                          endAngle: 180 + 180 * CGFloat(p), clockwise: false)
            stroke(arc, width: 1.2, alpha: a.arcOpacity)
        }

        // Bell: dome plus three scallops along the bottom edge.
        let bell = NSBezierPath()
        bell.move(to: CGPoint(x: c.x - bellRadius, y: c.y))
        bell.appendArc(withCenter: c, radius: bellRadius, startAngle: 180, endAngle: 360, clockwise: false)
        let w = 2 * bellRadius / 3
        var x = c.x + bellRadius
        for _ in 0..<3 {
            bell.curve(to: CGPoint(x: x - w, y: c.y), controlPoint1: CGPoint(x: x - w * 0.25, y: c.y + 0.9),
                       controlPoint2: CGPoint(x: x - w * 0.75, y: c.y + 0.9))
            x -= w
        }
        bell.close()
        NSColor.black.setFill()
        bell.fill()

        if a.showsPauseBars, let ctx = NSGraphicsContext.current {
            ctx.saveGraphicsState()
            ctx.compositingOperation = .destinationOut
            let top = c.y - 2.3 - 1.6
            for bx in [c.x - 1.9, c.x + 0.6] {
                NSBezierPath(roundedRect: NSRect(x: bx, y: top, width: 1.3, height: 3.2), xRadius: 0.45, yRadius: 0.45).fill()
            }
            ctx.restoreGraphicsState()
        }

        // Tentacles: gentle S-curves, outer ones drifting outward, swaying around their root.
        let rootY = c.y + 1.3
        let length = 17.3 - center.y - 1.3
        for (tx, drift) in [(c.x - 2.6, CGFloat(-0.7)), (c.x, 0), (c.x + 2.6, 0.7)] {
            func pt(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint {
                CGPoint(x: tx + dx + dy * tan(sway), y: rootY + dy)
            }
            let t = NSBezierPath()
            t.move(to: pt(0, 0))
            t.curve(to: pt(drift, length), controlPoint1: pt(drift - 0.6, length * 0.3),
                    controlPoint2: pt(drift + 0.7, length * 0.6))
            stroke(t, width: 1.25, alpha: 1)
        }
    }

    private static func stroke(_ path: NSBezierPath, width: CGFloat, alpha: Double) {
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        NSColor.black.withAlphaComponent(alpha).setStroke()
        path.stroke()
    }
}
