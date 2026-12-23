import AppKit
import FangxiaAppearance
import QuartzCore

/// 所有动画都叠在已生效的界面上。移除动画、连续操作或切换辅助功能都不会改变业务状态。
enum Motion {
    static var reduced: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || CommandLine.arguments.contains("--ui-qa-reduce-motion")
    }
    static let arrival = CAMediaTimingFunction(controlPoints: 0.18, 0.86, 0.28, 1)

    static func change(_ layer: CALayer, _ path: String, from: CGFloat, to: CGFloat, in duration: Double, hold: Bool = false) {
        let animation = CABasicAnimation(keyPath: path)
        animation.fromValue = from; animation.toValue = to
        animation.duration = duration; animation.timingFunction = arrival
        if hold { animation.fillMode = .forwards; animation.isRemovedOnCompletion = false }
        layer.add(animation, forKey: "route." + path)
    }

    static func clearPulse(_ view: NSView) {
        view.layer?.sublayers?.filter { $0.name == "route.pulse" }.forEach { $0.removeFromSuperlayer() }
    }

    static func sequence(_ layer: CALayer, _ path: String, _ values: [CGFloat], _ duration: Double) {
        let a = CAKeyframeAnimation(keyPath: path)
        a.values = values; a.duration = duration; a.calculationMode = .cubic
        layer.add(a, forKey: "route." + path)
    }

    static func reveal(_ view: NSView, offset: CGFloat = 0, horizontal: Bool = false) {
        guard !view.isHidden else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        change(layer, "opacity", from: reduced ? 0.78 : 0.38, to: CGFloat(layer.opacity), in: reduced ? 0.13 : 0.24)
        if !reduced, offset != 0 {
            change(layer, horizontal ? "transform.translation.x" : "transform.translation.y", from: offset, to: 0, in: 0.30)
        }
    }

    /// 限制在本控件内的短暂颜色反馈。只替换同名效果，连续点击不叠加发白。
    static func pulse(_ view: NSView, color: NSColor = .controlAccentColor, radius: CGFloat = 10,
                      strength: CGFloat = 0.15, duration: Double = 0.52, sweep: Bool = false) {
        view.wantsLayer = true
        guard let layer = view.layer, !layer.bounds.isEmpty, !view.isHiddenOrHasHiddenAncestor else { return }
        let plate = CALayer(); plate.name = "route.pulse"; plate.frame = layer.bounds
        plate.cornerRadius = min(radius, plate.bounds.height / 2); plate.masksToBounds = true
        plate.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            plate.backgroundColor = color.withAlphaComponent(strength).cgColor
        }
        if sweep && !reduced && !GlassTheme.reducedTransparency {
            let streak = CAGradientLayer()
            streak.startPoint = CGPoint(x: 0, y: 0.3); streak.endPoint = CGPoint(x: 1, y: 0.7)
            let highlight: CGFloat = view is NSButton ? 0.30 : 0.18
            streak.colors = [NSColor.white.withAlphaComponent(0).cgColor, NSColor.white.withAlphaComponent(highlight).cgColor, NSColor.white.withAlphaComponent(0).cgColor]
            let width = min(140, plate.bounds.width * 0.64)
            streak.frame = CGRect(x: plate.bounds.width, y: 0, width: width, height: plate.bounds.height)
            plate.addSublayer(streak)
            // 最亮时光带正好经过中间，避免快速划过后才显现。
            let travel = CABasicAnimation(keyPath: "position.x")
            travel.fromValue = -width / 2; travel.toValue = streak.position.x; travel.duration = duration
            travel.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            streak.add(travel, forKey: "route.sweep")
        }
        if view is NSControl { plate.zPosition = 2 }
        transient(plate, on: layer, duration: reduced ? 0.28 : duration)
    }

    static func transient(_ effect: CALayer, on layer: CALayer, duration: Double) {
        layer.sublayers?.filter { $0.name == effect.name }.forEach { $0.removeFromSuperlayer() }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak effect] in effect?.removeFromSuperlayer() }
        effect.opacity = 0; layer.addSublayer(effect)
        sequence(effect, "opacity", [0, 1, 0.96, 0], duration)
        CATransaction.commit()
    }

    /// 沿实际列位置描画路线，不让光迹越过地址和状态文字。
    static func trace(_ row: NSStackView, reverse: Bool = false) {
        guard let layer = row.layer, row.arrangedSubviews.count == 6, !row.visibleRect.isEmpty else { return }
        pulse(row, radius: 12, strength: 0.11, duration: 0.83)
        guard !reduced else { return }
        let columns = row.arrangedSubviews
        let y = row.isFlipped ? row.bounds.height - 9 : 9.0
        let points = [columns[1].frame.minX + 6, columns[2].frame.minX + 6, columns[4].frame.midX]
        let start = reverse ? points[2] : points[0], end = reverse ? points[0] : points[2]
        let rail = CALayer(); rail.name = "route.trace"; rail.frame = layer.bounds
        row.effectiveAppearance.performAsCurrentDrawingAppearance {
            let color = NSColor.controlAccentColor
            let line = CALayer(); line.frame = CGRect(x: points[0], y: y - 1, width: points[2] - points[0], height: 2)
            line.backgroundColor = color.withAlphaComponent(0.25).cgColor; rail.addSublayer(line)
            for x in points {
                let node = CALayer(); node.frame = CGRect(x: x - 3, y: y - 3, width: 6, height: 6)
                node.cornerRadius = 3; node.backgroundColor = color.cgColor; rail.addSublayer(node)
            }
            let beam = CAGradientLayer(); beam.bounds.size = CGSize(width: 76, height: 3)
            beam.startPoint = CGPoint(x: 0, y: 0.5); beam.endPoint = CGPoint(x: 1, y: 0.5)
            beam.colors = [color.withAlphaComponent(0).cgColor, color.cgColor, color.withAlphaComponent(0).cgColor]
            beam.position = CGPoint(x: end, y: y); rail.addSublayer(beam)
            let dot = CALayer(); dot.bounds.size = CGSize(width: 9, height: 9); dot.cornerRadius = 4.5
            dot.position = beam.position; dot.backgroundColor = color.cgColor; dot.borderWidth = 1.5
            dot.borderColor = NSColor.controlBackgroundColor.cgColor; rail.addSublayer(dot)
            for part in [beam, dot] {
                let travel = CABasicAnimation(keyPath: "position.x")
                travel.fromValue = start; travel.toValue = end; travel.duration = 0.68
                travel.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                part.add(travel, forKey: "route.travel")
            }
        }
        transient(rail, on: layer, duration: 0.88)
    }

    static func stopSpatialEffects(in layer: CALayer) {
        for key in layer.animationKeys() ?? [] where key.hasPrefix("route.") && key != "route.opacity" {
            layer.removeAnimation(forKey: key)
        }
        for child in layer.sublayers ?? [] {
            if child.name == "route.trace" || child.name == "route.pulse" { child.removeFromSuperlayer() }
            else { stopSpatialEffects(in: child) }
        }
    }
}

/// 悬停只改变玻璃上的色泽，点击和键盘触发共用同一条路径，不修改命中区域。
final class Hover: NSObject {
    private static var key: UInt8 = 0
    private weak var host: NSView?
    private let tint = CALayer()
    private let radius: CGFloat
    private let row: Bool
    private let primary: Bool

    @discardableResult static func attach(_ host: NSView, radius: CGFloat = 18, row: Bool = false, primary: Bool = false) -> Hover {
        if let existing = objc_getAssociatedObject(host, &key) as? Hover { return existing }
        let hover = Hover(host, radius, row, primary)
        objc_setAssociatedObject(host, &key, hover, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return hover
    }

    private init(_ host: NSView, _ radius: CGFloat, _ row: Bool, _ primary: Bool) {
        self.host = host; self.radius = radius; self.row = row; self.primary = primary
        super.init()
        host.wantsLayer = true
        tint.name = "route.hover"; tint.opacity = 0
        if host is NSControl { tint.zPosition = 1 }
        tint.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        tint.frame = host.bounds; tint.cornerRadius = radius; tint.cornerCurve = .continuous
        host.layer?.addSublayer(tint)
        host.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect], owner: self))
    }
    @objc func mouseEntered(with event: NSEvent) { highlight(true) }
    @objc func mouseExited(with event: NSEvent) { highlight(false) }

    func highlight(_ active: Bool) {
        guard let host else { return }
        let on = active && (host as? NSControl)?.isEnabled != false
        let old = CGFloat(tint.presentation()?.opacity ?? tint.opacity)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        tint.frame = host.bounds; tint.cornerRadius = min(radius, host.bounds.height / 2)
        host.effectiveAppearance.performAsCurrentDrawingAppearance {
            let color: NSColor = primary ? .white : .controlAccentColor
            let strength: CGFloat = row ? 0.075 : (primary ? 0.08 : 0.11)
            tint.backgroundColor = color.withAlphaComponent(strength).cgColor
            tint.borderColor = color.withAlphaComponent(primary ? 0.78 : 0.38).cgColor
            tint.borderWidth = row ? 0 : (primary ? 1.5 : 1)
        }
        tint.opacity = on ? 1 : 0; CATransaction.commit()
        Motion.change(tint, "opacity", from: old, to: CGFloat(tint.opacity), in: on ? 0.14 : 0.19)
        if on && !row { Motion.pulse(host, color: primary ? .white : .controlAccentColor, radius: radius, strength: 0.055, duration: 0.44, sweep: true) }
    }
}

class MotionButton: NSButton {
    private var trackingPress = false
    var primaryAction = false { didSet { updateInk() } }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateInk()
    }

    private func updateInk() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let ink = primaryAction ? NSColor.white : NSColor(white: dark ? 0.96 : 0.09, alpha: 1)
        contentTintColor = ink
        attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: ink])
    }

    override func draw(_ dirtyRect: NSRect) {
        if primaryAction {
            let shape = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
            let teal = NSColor(srgbRed: 0.01, green: 0.41, blue: 0.42, alpha: isEnabled ? 1 : 0.55)
            teal.setFill()
            shape.fill()
            if !GlassTheme.reducedTransparency && isEnabled {
                NSGradient(colors: [.white.withAlphaComponent(0.12), .clear, .black.withAlphaComponent(0.15)])?
                    .draw(in: shape, angle: isFlipped ? 90 : -90)
            }
        }
        super.draw(dirtyRect)
    }

    override var isEnabled: Bool {
        didSet { if !isEnabled && window != nil { Hover.attach(self).highlight(false) } }
    }
    func beginPressFeedback() {
        guard isEnabled else { return }
        trackingPress = true
        if !Motion.reduced, let layer { Motion.change(layer, "transform.scale", from: 1, to: 1.035, in: 0.11, hold: true) }
    }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        beginPressFeedback()
        super.mouseDown(with: event)
        // 拖到按钮外松开时 AppKit 不会调用 sendAction。
        if trackingPress { layer?.removeAnimation(forKey: "route.transform.scale"); trackingPress = false }
    }
    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        guard isEnabled else { return false }
        if !Motion.reduced, let layer {
            let initial = trackingPress ? 1.035 : 0.98
            let values = (0..<18).map { CGFloat(1 + (initial - 1) * (1 - LiquidSpring.press.response(at: Double($0) / 45))) }
            Motion.sequence(layer, "transform.scale", values + [1], 0.4)
        }
        trackingPress = false
        Motion.pulse(self, color: primaryAction ? .white : .controlAccentColor, radius: 16, strength: 0.10, duration: 0.44, sweep: true)
        return super.sendAction(action, to: target)
    }
}
