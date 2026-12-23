import SwiftUI

// Only the edge animates. The content beneath it (especially a launcher grid) stays live.
struct PrismEdge<S: InsettableShape, Trigger: Equatable>: View {
    let shape: S
    let tint: Color
    let trigger: Trigger
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if !opaque && contrast == .standard {
            shape.strokeBorder(.linearGradient(colors: [tint.opacity(0.94), .white.opacity(0.04),
                                                         .clear, MonitorInk.blue(scheme).opacity(0.58)],
                                                startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2)
                .overlay {
                    if !still {
                        KeyframeAnimator(initialValue: CGFloat(1), trigger: trigger) { t in
                            if t > 0 && t < 1 {
                                let x = 1.8 * t - 0.4
                                let streak = LinearGradient(colors: [.clear, tint, .white, tint, .clear],
                                                            startPoint: UnitPoint(x: x - 0.16, y: 0.46),
                                                            endPoint: UnitPoint(x: x + 0.16, y: 0.54))
                                shape.strokeBorder(streak, lineWidth: 2)
                                    .shadow(color: tint.opacity(0.85), radius: 4)
                            }
                        } keyframes: { _ in
                            MoveKeyframe(0)
                            CubicKeyframe(1, duration: 0.68)
                        }
                    }
                }.allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

// A bevel and a single reflected highlight, not another scale or an extra data series.
struct DialLens: View {
    let tint: Color
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if !opaque && contrast == .standard {
            let center = scheme == .dark ? Color.black.opacity(0.22) : .white.opacity(0.85)
            Circle().fill(.linearGradient(colors: [tint.opacity(0.18), center, tint.opacity(0.05)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    Circle().strokeBorder(AngularGradient(colors: [tint.opacity(0.08), tint.opacity(0.6), .clear,
                                                                     .white.opacity(0.46), tint.opacity(0.08)],
                                                            center: .center), lineWidth: 1)
                }
                .shadow(color: tint.opacity(0.24), radius: 12)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct PrismPulse<Trigger: Equatable>: View {
    let tint: Color
    let trigger: Trigger
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.appearsActive) private var active

    var body: some View {
        if active && !still && !opaque && contrast == .standard {
            KeyframeAnimator(initialValue: CGFloat(1), trigger: trigger) { t in
                if t < 1 {
                    Circle().strokeBorder(tint.opacity(0.85 * (1 - t)), lineWidth: 1.5)
                        .scaleEffect(0.85 + t * 0.32)
                }
            } keyframes: { _ in
                MoveKeyframe(0)
                CubicKeyframe(1, duration: 0.6)
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}
