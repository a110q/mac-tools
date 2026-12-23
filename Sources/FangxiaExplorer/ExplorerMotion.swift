import AppKit
import FangxiaAppearance
import QuartzCore

/// Only the presentation moves. Layout, selection and hit testing are final from the first frame.
enum ExplorerMotion {
    static let arrivalKey = "explorer.arrival"
    static let feedbackKey = "explorer.feedback"
    static let glassKey = "explorer.glass"
    static let dropKey = "explorer.drop"
    static let holdKey = "explorer.hold"
    static let lightKey = "explorer.light"
    static let revealKey = "explorer.reveal"
    static let focusKey = "explorer.focus"

    static func duration(reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) -> TimeInterval {
        reduceMotion ? 0 : 0.14
    }

    static func perform(_ changes: () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration()
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            changes()
        }
    }

    private static func target(_ view: NSView, key: String) -> CALayer? {
        guard duration() > 0, view.window != nil, !view.isHiddenOrHasHiddenAncestor, !view.inLiveResize else {
            view.layer?.removeAnimation(forKey: key)
            return nil
        }
        if view.layer == nil { view.wantsLayer = true }
        return view.layer
    }

    // AppKit owns the backing layer's anchor point. Compensate around the visual centre.
    private static func transform(_ layer: CALayer, x: CGFloat = 0, y: CGFloat = 0, scale: CGFloat = 1, width: CGFloat? = nil) -> NSValue {
        let sx = width ?? scale
        var matrix = CATransform3DMakeScale(sx, scale, 1)
        matrix.m41 = x + (0.5 - layer.anchorPoint.x) * layer.bounds.width * (1 - sx)
        matrix.m42 = y + (0.5 - layer.anchorPoint.y) * layer.bounds.height * (1 - scale)
        return NSValue(caTransform3D: matrix)
    }

    enum Arrival {
        case folder(back: Bool), tab(left: Bool), layout(enlarging: Bool), ribbon(home: Bool)
    }

    static func arrive(_ view: NSView, _ arrival: Arrival) {
        guard let layer = target(view, key: arrivalKey) else { return }
        let start: NSValue
        let time: TimeInterval
        switch arrival {
        case let .folder(back):
            start = transform(layer, x: back ? -46 : 46, scale: back ? 1.028 : 0.972); time = 0.26
        case let .tab(left):
            start = transform(layer, x: left ? -54 : 54); time = 0.25
        case let .layout(enlarging):
            start = transform(layer, scale: enlarging ? 0.91 : 1.065); time = 0.27
        case let .ribbon(home):
            start = transform(layer, x: home ? -26 : 26); time = 0.20
        }
        let move = CABasicAnimation(keyPath: "transform")
        move.isAdditive = true; move.fromValue = start; move.toValue = transform(layer)
        move.duration = time
        move.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.84, 0.24, 1)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.48; fade.toValue = 1; fade.duration = time * 0.72
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let group = CAAnimationGroup()
        group.animations = [move, fade]; group.duration = time
        layer.add(group, forKey: arrivalKey)
    }

    enum Feedback { case hover, press, select, drop, result }

    // Limit horizontal travel on long titles. Only the presentation shrinks during AppKit tracking.
    private static func compression(_ layer: CALayer) -> CGFloat {
        1 - min(0.14, 7 / max(1, layer.bounds.width))
    }

    static func hold(_ button: NSButton) {
        button.layer?.removeAnimation(forKey: feedbackKey)
        guard button.isEnabled, let layer = target(button, key: holdKey) else { return }
        let down = CABasicAnimation(keyPath: "transform")
        down.fromValue = transform(layer); down.toValue = transform(layer, scale: compression(layer))
        down.isAdditive = true; down.duration = 0.085
        down.timingFunction = CAMediaTimingFunction(name: .easeOut)
        down.fillMode = .forwards; down.isRemovedOnCompletion = false
        layer.add(down, forKey: holdKey)
    }

    static func respond(_ view: NSView, _ effect: Feedback) {
        guard let layer = target(view, key: feedbackKey) else { return }
        let scales: [CGFloat]
        let time: TimeInterval
        switch effect {
        case .hover:  scales = [1, 1 + min(0.075, 3 / max(1, layer.bounds.width)), 1]; time = 0.23
        case .press:  scales = [compression(layer), 1 + min(0.085, 3.5 / max(1, layer.bounds.width)), 0.99, 1]; time = 0.31
        case .select: scales = [0.82, 1.15, 0.98, 1]; time = 0.33
        case .drop:   scales = [1, 1.20, 0.98, 1]; time = 0.35
        case .result: scales = [0.5, 1.28, 0.96, 1]; time = 0.36
        }
        let spring = CAKeyframeAnimation(keyPath: "transform")
        spring.isAdditive = true
        spring.values = scales.map { transform(layer, scale: $0) }
        spring.keyTimes = scales.count == 3 ? [0, 0.42, 1] : [0, 0.41, 0.76, 1]
        spring.timingFunctions = [CAMediaTimingFunction(name: .easeOut)] +
            Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: scales.count - 2)
        spring.duration = time
        layer.add(spring, forKey: feedbackKey)
    }

    // Confine the moving reflection to a disposable layer, never mask a control's focus ring.
    static func light(_ view: NSView, color: NSColor = .controlAccentColor, in rect: NSRect? = nil,
                      strength: CGFloat = 0.22) {
        clearLight(view)
        let workspace = NSWorkspace.shared
        guard !workspace.accessibilityDisplayShouldIncreaseContrast,
              !workspace.accessibilityDisplayShouldReduceTransparency,
              let host = target(view, key: lightKey) else { return }
        let frame = (rect ?? view.bounds).insetBy(dx: 1, dy: 1)
        guard frame.width > 0, frame.height > 0 else { return }
        let clip = CALayer(), streak = CAGradientLayer()
        clip.frame = frame; clip.name = lightKey; clip.masksToBounds = true
        clip.cornerRadius = min(6, frame.height / 2); clip.opacity = 0
        let width = min(200, max(30, frame.width * 0.9))
        streak.frame = CGRect(x: 0, y: 0, width: width, height: frame.height)
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            streak.colors = [0, strength, 0].map { color.withAlphaComponent($0).cgColor }
        }
        streak.startPoint = CGPoint(x: 0.04, y: 0.35); streak.endPoint = CGPoint(x: 0.96, y: 0.65)
        let slide = CABasicAnimation(keyPath: "position.x")
        slide.fromValue = -width * 0.32; slide.toValue = frame.width + width * 0.45
        slide.duration = 0.38; slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0.8, 1, 0]; fade.keyTimes = [0, 0.55, 1]; fade.duration = slide.duration
        CATransaction.begin(); CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak clip] in clip?.removeFromSuperlayer() }
        clip.addSublayer(streak); host.addSublayer(clip)
        streak.add(slide, forKey: lightKey); clip.add(fade, forKey: lightKey)
        CATransaction.commit()
    }

    static func clearLight(_ view: NSView) {
        view.layer?.sublayers?.first { $0.name == lightKey }?.removeFromSuperlayer()
    }

    static func reveal(_ view: NSView, distance: CGFloat = 7) {
        guard let layer = target(view, key: revealKey) else { return }
        let lift = CABasicAnimation(keyPath: "transform")
        lift.isAdditive = true
        lift.fromValue = transform(layer, y: layer.isGeometryFlipped ? distance : -distance)
        lift.toValue = transform(layer); lift.duration = 0.24
        lift.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.9, 0.22, 1)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.3; fade.toValue = 1; fade.duration = 0.16
        let group = CAAnimationGroup()
        group.animations = [lift, fade]; group.duration = lift.duration
        layer.add(group, forKey: revealKey)
    }

    // An inset stroke highlights the actual field, without moving the field editor or insertion point.
    static func focus(_ field: NSView, error: Bool = false) {
        guard let layer = target(field, key: focusKey) else { return }
        let stroke = CAKeyframeAnimation(keyPath: "borderWidth")
        stroke.values = [layer.borderWidth, 2.5, layer.borderWidth]; stroke.keyTimes = [0, 0.23, 1]
        stroke.duration = error ? 0.52 : 0.36
        let tint = CABasicAnimation(keyPath: "borderColor")
        let color: NSColor = error ? .systemRed : .keyboardFocusIndicatorColor
        tint.fromValue = color.cgColor; tint.toValue = color.cgColor; tint.duration = stroke.duration
        let group = CAAnimationGroup()
        group.animations = [stroke, tint]; group.duration = stroke.duration
        layer.add(group, forKey: focusKey)
    }

    static func glide(_ plate: NSView, from old: NSRect, to new: NSRect) {
        guard !old.isEmpty, !new.isEmpty, old != new, let layer = target(plate, key: glassKey) else { return }
        let travel = old.midX - new.midX
        let slide = CAKeyframeAnimation(keyPath: "transform")
        slide.isAdditive = true
        slide.duration = 0.48
        slide.values = (0...30).map { frame in
            let time = slide.duration * Double(frame) / 30
            let t = frame == 30 ? 1 : LiquidSpring.slide.response(at: time)
            let p = min(max(t, 0), 1)
            let swell = LiquidLens.swell(1.6 * p * (1 - p))
            let width = (old.width + (new.width - old.width) * p) / new.width
            return transform(layer, x: travel * (1 - t), scale: swell.height, width: width * swell.width)
        }
        layer.add(slide, forKey: glassKey)
    }

    // The system's stationary drop highlight stays in place after the single pulse.
    static func accentDrop(_ view: NSView) {
        guard let layer = target(view, key: dropKey) else { return }
        let pulse = CAKeyframeAnimation(keyPath: "backgroundColor")
        let accent = NSColor.controlAccentColor
        pulse.values = [accent.withAlphaComponent(0).cgColor, accent.withAlphaComponent(0.25).cgColor,
                        layer.backgroundColor ?? accent.withAlphaComponent(0).cgColor]
        pulse.keyTimes = [0, 0.26, 1]; pulse.duration = 0.36
        layer.add(pulse, forKey: dropKey)
    }
}
