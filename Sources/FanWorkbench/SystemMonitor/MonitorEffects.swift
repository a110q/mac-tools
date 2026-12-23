import AppKit
import QuartzCore
import SwiftUI

// Keep the gradient stationary. Only the mask and marker move between samples.
struct DialSweep: NSViewRepresentable {
    let progress: Double
    let track, stroke: CGFloat
    let start, tint: Color
    let animate: Bool

    func makeNSView(context: Context) -> ArcView { ArcView(frame: .zero) }
    func updateNSView(_ view: ArcView, context: Context) { view.display(self) }

    final class ArcView: NSView {
        private let gradient = CAGradientLayer()
        private let arc = CAShapeLayer()
        private let marker = CALayer()
        private let dot = CALayer()
        private var previous: DialSweep?
        override var isFlipped: Bool { true }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            arc.fillColor = nil
            arc.strokeColor = NSColor.white.cgColor
            arc.lineCap = .round
            gradient.startPoint = CGPoint(x: 0, y: 1)
            gradient.endPoint = CGPoint(x: 0.8, y: 0)
            gradient.mask = arc
            layer?.addSublayer(gradient)
            dot.backgroundColor = NSColor.white.cgColor
            dot.borderWidth = 2
            marker.addSublayer(dot)
            layer?.addSublayer(marker)
            setAccessibilityElement(false)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            guard let previous else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            position(previous)
            CATransaction.commit()
        }

        private func position(_ dial: DialSweep) {
            gradient.frame = bounds
            arc.frame = bounds
            marker.bounds = bounds
            marker.position = CGPoint(x: bounds.midX, y: bounds.midY)
            let radius = dial.track / 2
            let path = CGMutablePath()
            path.addArc(center: marker.position, radius: radius, startAngle: .pi * 0.75,
                        endAngle: .pi * 2.25, clockwise: false)
            arc.path = path
            arc.lineWidth = dial.stroke
            let size = dial.stroke + 1
            dot.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            dot.cornerRadius = size / 2
            dot.position = CGPoint(x: bounds.midX + radius, y: bounds.midY)
        }

        func display(_ dial: DialSweep) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            if previous?.track != dial.track || previous?.stroke != dial.stroke { position(dial) }
            if previous?.start != dial.start || previous?.tint != dial.tint {
                let tint = NSColor(dial.tint).cgColor
                gradient.colors = [NSColor(dial.start).cgColor, tint]
                dot.borderColor = tint
                dot.shadowColor = tint
                dot.shadowRadius = 4
                dot.shadowOffset = .zero
                dot.shadowOpacity = dial.start == dial.tint ? 0 : 0.85
            }
            let from = previous?.progress ?? 0
            previous = dial
            let to = dial.progress
            if !dial.animate || to <= 0 {
                arc.removeAllAnimations()
                marker.removeAllAnimations()
            }
            guard from != to || to == 0 else { return }
            func angle(_ value: Double) -> Double { .pi * (0.75 + 1.5 * value) }
            gradient.isHidden = to <= 0
            marker.isHidden = to <= 0
            arc.strokeEnd = to
            marker.transform = CATransform3DMakeRotation(angle(to), 0, 0, 1)
            guard dial.animate, from > 0, to > 0, abs(from - to) > 0.001 else { return }
            func move(_ layer: CALayer, _ key: String, _ start: Double, _ end: Double) {
                let change = CABasicAnimation(keyPath: key)
                change.fromValue = start
                change.toValue = end
                change.duration = 0.38
                change.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer.add(change, forKey: key)
            }
            move(arc, "strokeEnd", from, to)
            move(marker, "transform.rotation.z", angle(from), angle(to))
        }
    }
}

struct MonitorRipple: NSViewRepresentable {
    let time: Date
    let color: Color

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.borderWidth = 1.5
        view.layer?.cornerRadius = 9
        view.layer?.opacity = 0
        return view
    }

    final class Coordinator { var last: Date? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func updateNSView(_ view: NSView, context: Context) {
        guard let layer = view.layer, time != context.coordinator.last else { return }
        defer { context.coordinator.last = time }
        guard context.coordinator.last != nil else { return }
        layer.borderColor = NSColor(color).cgColor
        let expand = CABasicAnimation(keyPath: "transform.scale")
        expand.fromValue = 0.4
        expand.toValue = 1
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.85
        fade.toValue = 0
        let ripple = CAAnimationGroup()
        ripple.animations = [expand, fade]
        ripple.duration = 0.55
        ripple.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(ripple, forKey: "sample")
    }
}
