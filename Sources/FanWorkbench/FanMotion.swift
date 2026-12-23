import AppKit
import QuartzCore
import SwiftUI

// Screen speed is intentionally slower than the physical rotor. Preserve its phase
// between samples so even a one-RPM change doesn't restart the animation.
struct RotorMotion {
    private(set) var turnsPerSecond = 0.0
    private var phase = 0.0
    private var start = 0.0

    static func rate(fraction: Double?, fresh: Bool, reduced: Bool) -> Double {
        guard fresh, !reduced, let fraction, fraction.isFinite, fraction > 0 else { return 0 }
        return 0.25 + 1.35 * min(1, fraction)
    }

    func turns(at time: Double) -> Double {
        (phase + (time - start) * turnsPerSecond).truncatingRemainder(dividingBy: 1)
    }

    mutating func setRate(_ rate: Double, at time: Double) {
        phase = turns(at: time)
        start = time
        turnsPerSecond = rate
    }
}

struct Rotor: NSViewRepresentable {
    let rate: Double
    let tint: Color

    func makeNSView(context: Context) -> RotorView { RotorView(frame: .zero) }

    func updateNSView(_ view: RotorView, context: Context) {
        view.configure(rate: rate, tint: NSColor(tint))
    }
}

// Keep continuous motion on a single compositor layer, outside the SwiftUI
// update loop for the instruments, chart and controls.
final class RotorView: NSView {
    private let blades = CALayer()
    private var motion = RotorMotion()
    private var rate = 0.0
    private var tint: NSColor?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        blades.contentsGravity = .resizeAspect
        layer?.addSublayer(blades)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        blades.bounds = CGRect(origin: .zero, size: bounds.size)
        blades.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let notification = NSWindow.didChangeOcclusionStateNotification
        NotificationCenter.default.removeObserver(self, name: notification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(updateRotation), name: notification, object: window)
        }
        updateRotation()
    }

    func configure(rate: Double, tint: NSColor) {
        if self.tint != tint {
            self.tint = tint
            let config = NSImage.SymbolConfiguration(pointSize: 48, weight: .medium)
                .applying(.init(paletteColors: [tint]))
            let image = NSImage(systemSymbolName: "fanblades.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            blades.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            CATransaction.commit()
        }
        self.rate = rate
        updateRotation()
    }

    @objc private func updateRotation() {
        let visible = window?.occlusionState.contains(.visible) == true
        let next = visible ? rate : 0
        guard next != motion.turnsPerSecond else { return }
        let now = blades.convertTime(CACurrentMediaTime(), from: nil)
        motion.setRate(next, at: now)
        let angle = -2 * Double.pi * motion.turns(at: now)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        blades.removeAnimation(forKey: "spin")
        blades.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
        if next > 0 {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = angle
            spin.toValue = angle - 2 * Double.pi
            spin.beginTime = now
            spin.duration = 1 / next
            spin.repeatCount = .infinity
            spin.timingFunction = CAMediaTimingFunction(name: .linear)
            blades.add(spin, forKey: "spin")
        }
        CATransaction.commit()
    }
}
