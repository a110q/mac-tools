import Combine
import FanCore
import FangxiaAppearance
import SwiftUI

struct ModeSegmentStyle: ButtonStyle {
    let preset: CoolingPreset?
    let symbol: String
    let selected: Bool
    let waiting: Bool
    let compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        ModeFace(style: self, configuration: configuration)
    }

    // The icon and its glass share a hue. Only a confirmed mode gets a solid fill.
    func ink(dark: Bool) -> Color {
        switch preset {
        case nil: Palette.accent(dark ? .dark : .light)
        case .light: dark ? Color(red: 0.42, green: 0.90, blue: 0.57) : Color(red: 0.04, green: 0.46, blue: 0.27)
        case .enhanced: Palette.fan(1, scheme: dark ? .dark : .light)
        case .strong: dark ? Color(red: 0.71, green: 0.65, blue: 1) : Color(red: 0.36, green: 0.27, blue: 0.84)
        }
    }
}

private struct ModeFace: View {
    private final class Hover: ObservableObject {
        @Published var x: CGFloat?
    }

    let style: ModeSegmentStyle
    let configuration: ButtonStyleConfiguration
    @StateObject private var hover = Hover()
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let over = enabled && hover.x != nil
        let pressed = enabled && configuration.isPressed
        let ink = style.ink(dark: scheme == .dark)
        let trigger = style.selected ? 2 : (over ? 1 : 0)
        KeyframeAnimator(initialValue: 1.0, trigger: reduced ? 0 : trigger) { progress in
            let phase = reduced || trigger == 0 ? 1 : progress
            HStack(spacing: style.compact ? 8 : 12) {
                Group {
                    if style.waiting {
                        Image(systemName: "hourglass")
                            .foregroundStyle(Color.primary)
                            .symbolEffect(.pulse, isActive: !reduced)
                    } else {
                        glyph(phase: phase)
                    }
                }
                .font(.system(size: style.compact ? 19 : 21, weight: .medium))
                .foregroundStyle(style.selected ? .white : (enabled ? ink : .secondary))
                .frame(width: 26, height: 28)
                .accessibilityHidden(true)
                configuration.label
                    .foregroundStyle(style.selected ? .white : (over ? ink : .primary))
            }
            .animation(reduced || !enabled ? nil : .spring(duration: 0.24, bounce: 0.2)) {
                $0.scaleEffect(!reduced && over && !pressed ? 1.035 : 1)
            }
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, minHeight: style.compact ? 50 : 58)
            .background {
                ModeSurface(tint: style.ink(dark: false), highlight: style.ink(dark: true),
                            selected: style.selected, phase: phase, pressed: pressed,
                            pointer: over ? hover.x : nil)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .animation(reduced ? nil : LiquidSpring.press.animation) {
                $0.scaleEffect(!reduced && pressed ? 0.98 : 1)
            }
            .opacity(enabled || style.waiting ? 1 : 0.46)
        } keyframes: { _ in
            MoveKeyframe(0)
            LinearKeyframe(1, duration: 0.72)
        }
        .contentShape(Rectangle())
        .onChange(of: enabled) { _, enabled in
            if !enabled { hover.x = nil }
        }
        .onContinuousHover { event in
            switch event {
            case .active(let location):
                let x = reduced ? 0 : location.x.rounded()
                if enabled && hover.x != x { hover.x = x }
            case .ended: hover.x = nil
            }
        }
    }

    private func glyph(phase: Double) -> some View {
        let pulse = sin(.pi * phase)
        let swing = sin(2 * .pi * phase) * (1 - phase)
        let turn = style.symbol == "arrow.triangle.2.circlepath" ? -180 * pow(1 - phase, 3) : 0
        return Image(systemName: style.symbol)
            .rotationEffect(.degrees(style.preset == .light ? -30 * swing : turn))
            .offset(x: style.preset == .enhanced ? 8 * swing : 0, y: style.preset == .strong ? -6 * swing : 0)
            .scaleEffect(1 + pulse * (style.preset == .strong ? 0.27 : 0.12))
    }
}

private struct ModeSurface: View {
    let tint: Color
    let highlight: Color
    let selected: Bool
    let phase: Double
    let pressed: Bool
    let pointer: CGFloat?
    @Environment(\.appearsActive) private var active
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        let plain = opaque || contrast == .increased
        let over = pointer != nil || pressed
        let ink = scheme == .dark ? highlight : tint
        ZStack {
            if selected {
                Group {
                    if #available(macOS 26, *), active && !plain {
                        shape.fill(.clear).glassEffect(.regular.tint(tint).interactive(!reduced), in: shape)
                    } else {
                        shape.fill(tint)
                    }
                }
                .shadow(color: tint.opacity(plain ? 0 : 0.28), radius: 5, y: 2)
                if !plain {
                    shape.fill(LinearGradient(colors: [tint, .black.opacity(0.25), tint.opacity(0.55)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                    ModeStream(highlight: highlight, phase: phase).clipShape(shape)
                    shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.68), .white.opacity(0.06),
                                                               highlight.opacity(0.85)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                }
            } else if over {
                shape.fill(ink.opacity(pressed ? 0.19 : 0.09))
                shape.strokeBorder(ink.opacity(plain ? 0.72 : 0.22), lineWidth: 1)
            }
            if !reduced && !plain && (over || (selected && phase < 1)) {
                GeometryReader { proxy in
                    let width = max(1, proxy.size.width)
                    let sweep = selected && phase < 1
                    let x = sweep ? (phase * 1.7 - 0.35) * width : (pointer ?? width / 2)
                    let color = selected ? Color.white : ink
                    LinearGradient(colors: [color.opacity(0), color.opacity(sweep ? 0.16 : 0.09), color.opacity(0)],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: width * 0.52, height: proxy.size.height * 2)
                        .rotationEffect(.degrees(22))
                        .position(x: x, y: proxy.size.height / 2)
                    shape.strokeBorder(LinearGradient(colors: [color.opacity(0), color.opacity(0.9), color.opacity(0)],
                                                      startPoint: UnitPoint(x: x / width - 0.18, y: 0),
                                                      endPoint: UnitPoint(x: x / width + 0.18, y: 0)), lineWidth: 1.5)
                }
                .clipShape(shape)
            }
        }
    }
}

// Restrict the bright ends of the airfoil to the margins, outside the two-line label.
private struct ModeStream: View {
    let highlight: Color
    let phase: Double

    var body: some View {
        Canvas { context, size in
            func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: size.width * x, y: size.height * y) }
            let light = GraphicsContext.Shading.linearGradient(
                Gradient(stops: [
                    .init(color: highlight, location: 0),
                    .init(color: highlight.opacity(0.45), location: 0.10),
                    .init(color: highlight.opacity(0.04), location: 0.18),
                    .init(color: highlight.opacity(0), location: 0.30),
                    .init(color: highlight.opacity(0), location: 0.72),
                    .init(color: highlight.opacity(0.03), location: 0.83),
                    .init(color: highlight.opacity(0.55), location: 0.91),
                    .init(color: highlight, location: 1)
                ]), startPoint: .zero, endPoint: point(1, 0))
            let bend = 0.34 * sin(2 * .pi * phase) * (1 - phase)
            for i in 0...7 {
                let t = Double(i) / 7
                var line = Path()
                line.move(to: point(-0.04, 0.12 + 0.59 * t))
                line.addCurve(to: point(1.04, 0.86 - 0.98 * t + bend),
                              control1: point(0.18, 1.42 - 0.54 * t + bend),
                              control2: point(0.81, 0.23 + 1.27 * t - bend))
                context.stroke(line, with: light, lineWidth: i == 7 ? 1.4 : 0.65)
                if i == 7 {
                    line.addLine(to: point(1.04, 1.1))
                    line.addLine(to: point(-0.04, 1.1))
                    line.closeSubpath()
                    context.opacity = 0.48
                    context.fill(line, with: light)
                }
            }
        }
    }
}
