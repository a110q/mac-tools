import SwiftUI

struct WorkbenchBackground: View {
    let compact: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let dark = scheme == .dark
        let mint = dark ? Color(red: 0.00, green: 0.46, blue: 0.41)
                        : Color(red: 0.24, green: 0.92, blue: 0.78)
        let ice = dark ? Color(red: 0.13, green: 0.29, blue: 0.66)
                       : Color(red: 0.34, green: 0.67, blue: 1.00)
        let field = Gradient(colors: [mint, mint.opacity(0.34), mint.opacity(0.06),
                                      ice.opacity(0.06), ice.opacity(0.34), ice])
        ZStack(alignment: .top) {
            GlassWash()
            if !opaque && contrast == .standard {
                LinearGradient(gradient: field, startPoint: .leading, endPoint: .trailing).opacity(0.13)
                // Anchor the artwork to the instruments, not the variable height of the editor or chart.
                Canvas { context, size in
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                        field, startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
                    drawFlow(in: &context, size: size, tint: mint, dark: dark)
                    context.translateBy(x: size.width, y: 0)
                    context.scaleBy(x: -1, y: 1)
                    drawFlow(in: &context, size: size, tint: ice, dark: dark)
                }
                .frame(height: compact ? 270 : 345)
                .mask(LinearGradient(stops: [.init(color: .white, location: 0),
                                             .init(color: .white.opacity(0.64), location: 0.42),
                                             .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func drawFlow(in context: inout GraphicsContext, size: CGSize, tint: Color, dark: Bool) {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * size.width, y: y * size.height) }
        let light = dark ? Color.cyan : Color.white
        let rim = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [light.opacity(dark ? 0.54 : 0.95), light.opacity(0.24), light.opacity(0)]),
            startPoint: .zero, endPoint: point(0.46, 0))
        // The two edges of the ribbon meet underneath the RPM range.
        for i in 0...8 {
            let t = CGFloat(i) / 8
            var path = Path()
            path.move(to: point(-0.04, 0.02 + t * 0.58))
            path.addCurve(to: point(0.51, 0.46 + t * 0.53),
                          control1: point(0.018, 1.04 - t * 0.13), control2: point(0.21, 1 - t * 0.34))
            context.stroke(path, with: rim, lineWidth: i == 0 ? 1.5 : 0.65)
            if i == 0 || i == 8 {
                path.addLine(to: point(0.51, 1))
                path.addLine(to: point(-0.04, 1))
                path.closeSubpath()
                let color = i == 0 ? tint : light
                context.fill(path, with: .linearGradient(Gradient(colors: [color.opacity(0.78), color.opacity(0)]),
                                                         startPoint: point(0, 0.44), endPoint: point(0.37, 0.8)))
            }
        }
    }
}
