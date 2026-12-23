import FangxiaAppearance
import SwiftUI

extension View {
    @ViewBuilder func groupedGlass() -> some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: 6) { self }
        } else {
            self
        }
    }
}

/// Only the backdrop refracts. Labels, focus rings and hit targets stay in the original view.
struct GlassSurface<S: InsettableShape>: View {
    let shape: S
    var tint: Color = .clear
    var frosted = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dark = scheme == .dark
        let colors = LiquidPalette(dark: dark)
        let solid = opaque || contrast == .increased
        ZStack {
            if solid {
                shape.fill(Color(nsColor: colors.frostCenter))
                shape.strokeBorder(.primary.opacity(0.65), lineWidth: 1)
            } else {
                if #available(macOS 26, *), !frosted {
                    shape.fill(.clear).glassEffect(.regular, in: shape)
                } else {
                    shape.fill(.regularMaterial)
                }
                shape.fill(.linearGradient(colors: [Color(nsColor: colors.frostCenter), Color(nsColor: colors.frostEdge)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
                    .opacity(frosted ? 0.72 : 0.33)
                shape.fill(tint.opacity(dark ? 0.19 : 0.13))
                shape.strokeBorder(.linearGradient(colors: [.white.opacity(dark ? 0.48 : 0.95),
                    .white.opacity(0.08), .black.opacity(0.10), .white.opacity(dark ? 0.22 : 0.70)],
                    startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            }
        }
        .shadow(color: .black.opacity(solid ? 0 : 0.08), radius: frosted ? 15 : 4, y: frosted ? 7 : 2)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct GlassWash: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dark = scheme == .dark
        let colors = LiquidPalette(dark: dark)
        ZStack {
            Color(nsColor: colors.frostEdge)
            if !opaque && contrast == .standard {
                LinearGradient(colors: [Color(nsColor: colors.frostCenter), Color(nsColor: colors.surface)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                LinearGradient(colors: [MonitorInk.mint.opacity(0.12), .clear, Color(nsColor: LiquidPalette.accent).opacity(0.16)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The two hover axes overshoot at different times, as in GlassButton.
struct GlassPress: ButtonStyle {
    var tint: Color?
    var height: CGFloat = 32
    var inset: CGFloat = 12

    func makeBody(configuration: Configuration) -> some View {
        Face(label: configuration.label, pressed: configuration.isPressed, style: self)
    }

    private struct Face: View {
        let label: ButtonStyleConfiguration.Label
        let pressed: Bool
        let style: GlassPress
        @Environment(\.accessibilityReduceMotion) private var still
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.accessibilityReduceTransparency) private var opaque
        @Environment(\.isEnabled) private var enabled
        private final class Hover: ObservableObject { @Published var inside = false }
        @StateObject private var hover = Hover()

        var body: some View {
            let over = hover.inside && enabled && !still
            label.font(.body.weight(.semibold))
                .foregroundStyle(style.tint == nil ? Color.primary : .white)
                .padding(.horizontal, style.inset).frame(height: style.height)
                .background {
                    GlassSurface(shape: Capsule())
                        .overlay {
                            if let tint = style.tint {
                                let solid = opaque || contrast == .increased
                                Capsule().fill(solid ? Color.black : tint)
                                    .overlay(Capsule().fill(.black.opacity(pressed ? 0.42 : 0.23)))
                                    .overlay(Capsule().strokeBorder(.linearGradient(colors: [.white.opacity(0.68), .clear, .white.opacity(0.32)], startPoint: .top, endPoint: .bottom)))
                            } else if pressed { Capsule().fill(.primary.opacity(0.12)) }
                        }
                        .scaleEffect(x: over ? 1.025 : 1, y: 1)
                        .animation(still ? nil : LiquidSpring.hoverX.animation, value: over)
                        .scaleEffect(x: 1, y: over ? 1.055 : 1)
                        .animation(still ? nil : LiquidSpring.hoverY.animation, value: over)
                        .scaleEffect(pressed && !still ? 1.06 : 1)
                        .animation(still ? nil : LiquidSpring.press.animation, value: pressed)
                        .allowsHitTesting(false)
                }
                .contentShape(Capsule()).onHover { hover.inside = $0 }.opacity(enabled ? 1 : 0.48)
        }
    }
}

enum GlassTabMetrics {
    static let rowHeight: CGFloat = 26
    static let inset: CGFloat = 3
    static let height = rowHeight + 2 * inset
}

struct GlassTabs<Value: Hashable>: View {
    let title: String
    let options: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.layoutDirection) private var direction
    @FocusState private var focused: Value?

    var body: some View {
        let index = options.firstIndex(of: selection)
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                Button { selection = option } label: {
                    Text(label(option)).font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.primary.opacity(option == selection || contrast == .increased ? 1 : 0.72))
                        .fixedSize().padding(.horizontal, 9).frame(maxWidth: .infinity, minHeight: GlassTabMetrics.rowHeight)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).focused($focused, equals: option)
                .accessibilityAddTraits(option == selection ? .isSelected : [])
            }
        }
        .background {
            if let index {
                GeometryReader { geo in
                    let width = geo.size.width / CGFloat(options.count)
                    GlassSurface(shape: Capsule(), tint: Color(nsColor: LiquidPalette.accent))
                        .frame(width: width)
                        .keyframeAnimator(initialValue: CGFloat.zero, trigger: selection) { lens, phase in
                            lens.scaleEffect(LiquidLens.swell(phase))
                        } keyframes: { _ in
                            if still { MoveKeyframe(0) } else {
                                CubicKeyframe(0.48, duration: 0.12)
                                CubicKeyframe(0, duration: 0.25)
                            }
                        }
                        .offset(x: width * CGFloat(index))
                        .animation(still ? nil : LiquidSpring.slide.animation, value: index)
                }
            }
        }
        .padding(GlassTabMetrics.inset)
        .background {
            let colors = LiquidPalette(dark: scheme == .dark)
            Capsule().fill(Color(nsColor: opaque || contrast == .increased ? colors.track : colors.well))
                .overlay(Capsule().strokeBorder(.primary.opacity(contrast == .increased ? 0.65 : 0.08)))
        }
        .onMoveCommand { command in
            guard enabled, let index, command == .left || command == .right else { return }
            let forward = (command == .right) == (direction == .leftToRight)
            let next = index + (forward ? 1 : -1)
            guard options.indices.contains(next) else { return }
            selection = options[next]
            focused = selection
        }
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}
