import AppKit
import Combine
import FangxiaAppearance
import SwiftUI

// A window behind Finder can still be partially visible on another part of the screen.
@MainActor
final class MonitorMotion: ObservableObject {
    @Published private(set) var visible = false

    struct Observer: NSViewRepresentable {
        let motion: MonitorMotion

        func makeNSView(context: Context) -> Probe {
            let probe = Probe()
            probe.motion = motion
            return probe
        }

        func updateNSView(_ nsView: Probe, context: Context) {}

        final class Probe: NSView {
            weak var motion: MonitorMotion?

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                let name = NSWindow.didChangeOcclusionStateNotification
                NotificationCenter.default.removeObserver(self, name: name, object: nil)
                if let window {
                    NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: name, object: window)
                }
                refresh()
            }

            @objc private func refresh() {
                DispatchQueue.main.async { [weak self] in
                    guard let self, let motion else { return }
                    let exposed = window?.occlusionState.contains(.visible) == true
                    if exposed != motion.visible { motion.visible = exposed }
                }
            }
        }
    }
}

enum MonitorInk {
    static let mint = Color(red: 0.25, green: 1, blue: 0.80)
    static let ice = Color(red: 0.40, green: 0.80, blue: 1)
    static let graphite = Color(red: 0.045, green: 0.075, blue: 0.11)
    static func surface(_ scheme: ColorScheme) -> Color {
        Color(nsColor: LiquidPalette(dark: scheme == .dark).frostCenter)
    }
    static func teal(_ scheme: ColorScheme) -> Color { scheme == .dark ? mint : Palette.accent(scheme) }
    static func blue(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? ice : Color(red: 0.10, green: 0.34, blue: 0.76)
    }
}

struct InstrumentPanel: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            GlassWash()
            if !opaque && contrast == .standard {
                LinearGradient(colors: scheme == .dark
                               ? [Color(red: 0, green: 0.31, blue: 0.29), .clear, .clear, Color(red: 0.13, green: 0.20, blue: 0.49)]
                               : [Color(red: 0.68, green: 0.95, blue: 0.89), MonitorInk.surface(scheme),
                                  MonitorInk.surface(scheme), Color(red: 0.76, green: 0.85, blue: 1)],
                               startPoint: .leading, endPoint: .trailing)
                Canvas { context, size in
                    let frame = Path(CGRect(origin: .zero, size: size))
                    let axis = CGPoint(x: 0, y: size.height)
                    for edge in [MonitorInk.teal(scheme), MonitorInk.blue(scheme)] {
                        var lines = Path()
                        for i in 0..<28 {
                            let x = CGFloat(i) * 7
                            lines.move(to: CGPoint(x: x, y: 0))
                            lines.addLine(to: CGPoint(x: x - size.height * 0.62, y: size.height))
                        }
                        context.stroke(lines, with: .linearGradient(Gradient(colors: [edge.opacity(0.32), edge.opacity(0)]),
                            startPoint: .zero, endPoint: CGPoint(x: 145, y: 45)), lineWidth: 0.7)
                        context.translateBy(x: size.width, y: 0)
                        context.scaleBy(x: -1, y: 1)
                    }
                    let base = MonitorInk.surface(scheme)
                    context.fill(frame, with: .linearGradient(Gradient(colors: [base.opacity(0.12), base.opacity(0.92)]),
                                                               startPoint: .zero, endPoint: axis))
                }
            }
        }.overlay(alignment: .bottom) { Divider() }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct MonitorDial: View {
    @Environment(\.colorScheme) private var scheme
    let fraction: Double?
    let cpu: Bool
    let compact: Bool
    let animate: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let diameter: CGFloat = compact ? 132 : 174
        let stroke: CGFloat = compact ? 8 : 10
        let track = diameter - (compact ? 29 : 36)
        let tint = cpu ? MonitorInk.teal(scheme) : MonitorInk.blue(scheme)
        let start = cpu ? Color(red: 0, green: 0.65, blue: 0.72) : Color(red: 0.35, green: 0.38, blue: 1)
        let plain = opaque || contrast == .increased
        ZStack {
            if fraction != nil {
                DialLens(tint: tint).frame(width: track - 22, height: track - 22)
            }
            Canvas { context, size in
                let radius = size.width / 2
                let center = CGPoint(x: radius, y: radius)
                for i in 0...60 {
                    let major = i.isMultiple(of: 5)
                    let angle = Angle.degrees(135 + Double(i) * 4.5).radians
                    func point(_ r: CGFloat) -> CGPoint {
                        CGPoint(x: radius + cos(angle) * r, y: radius + sin(angle) * r)
                    }
                    var tick = Path()
                    tick.move(to: point(track / 2 + stroke / 2 + 3))
                    tick.addLine(to: point(radius - (major ? 1 : 4)))
                    context.stroke(tick, with: .color(major ? tint : .primary.opacity(plain ? 0.65 : 0.36)),
                                   lineWidth: major ? 1.6 : 0.9)
                }
                var rail = Path()
                rail.addArc(center: center, radius: track / 2, startAngle: .degrees(135),
                            endAngle: .degrees(405), clockwise: false)
                context.stroke(rail, with: .color(.primary.opacity(plain ? 0.24 : 0.14)),
                               style: StrokeStyle(lineWidth: stroke, lineCap: .round))
            }
            DialSweep(progress: fraction ?? 0, track: track, stroke: stroke, start: plain ? tint : start,
                      tint: tint, animate: animate)
                .allowsHitTesting(false)
            VStack(spacing: compact ? 3 : 5) {
                Image(systemName: cpu ? "cpu" : "memorychip")
                    .font(.system(size: compact ? 17 : 22, weight: .medium)).foregroundStyle(tint)
                Text(MonitorFormat.percent(fraction))
                    .font(.system(size: compact ? 25 : 34, weight: .semibold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.78).frame(width: track * 0.76)
            }
            .offset(y: 2)
        }
        .frame(width: diameter, height: diameter)
        .frame(height: diameter * 0.875, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(cpu ? "CPU 使用率" : "内存占用")
        .accessibilityValue(MonitorFormat.percent(fraction))
    }
}

struct StorageScale: View {
    let fraction: Double
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque

    static func high(_ fraction: Double) -> Bool { fraction >= 0.90 }

    var body: some View {
        let mint = Palette.fan(0, scheme: scheme)
        let blue = Palette.fan(1, scheme: scheme)
        let plain = opaque || contrast == .increased
        Canvas { context, size in
            let step = size.width / 100
            var marks = Path()
            for i in 0..<100 {
                let mark = CGRect(x: CGFloat(i) * step, y: 0, width: step - 1.5, height: size.height)
                marks.addRoundedRect(in: mark, cornerSize: CGSize(width: 1, height: 1))
            }
            context.fill(marks, with: .color(.primary.opacity(plain ? 0.20 : 0.12)))
            context.clip(to: Path(CGRect(x: 0, y: 0, width: fraction * size.width, height: size.height)))
            context.fill(marks, with: plain ? .color(mint) : .linearGradient(Gradient(colors: [mint, blue]),
                startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
            if Self.high(fraction) {
                context.clip(to: Path(CGRect(x: size.width * 0.9, y: 0, width: size.width * 0.1, height: size.height)))
                context.fill(marks, with: .color(Palette.warning(scheme)))
            }
        }
        .frame(height: 14).accessibilityHidden(true)
    }
}
