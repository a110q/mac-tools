import FangxiaAppearance
import SwiftUI

extension Utility {
    var colors: [Color] {
        switch self {
        case .calendar: [Color(red: 1, green: 0.54, blue: 0.47), Color(red: 1, green: 0.18, blue: 0.14)]
        case .focus: [Color(red: 1, green: 0.56, blue: 0.35), Color(red: 0.95, green: 0.09, blue: 0.16)]
        case .lock: [Color(red: 0.29, green: 0.67, blue: 1), Color(red: 0.23, green: 0.21, blue: 0.94)]
        case .clean: [Color(red: 0.54, green: 0.52, blue: 1), Color(red: 0.31, green: 0.14, blue: 0.93)]
        }
    }
}

struct ToolIcon: View {
    let tool: Utility
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: tool.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(shape.strokeBorder(.linearGradient(colors: [.white.opacity(0.58), .white.opacity(0.1),
                                                                     .black.opacity(0.12)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
            artwork.shadow(color: .black.opacity(0.08), radius: 1, y: 1)
        }
        .foregroundStyle(.white).frame(width: 66, height: 66)
        .shadow(color: .black.opacity(0.16), radius: 2, y: 2)
        .shadow(color: tool.colors[1].opacity(opaque || contrast == .increased ? 0 : 0.24), radius: 14, y: 5)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var artwork: some View {
        switch tool {
        case .calendar:
            ZStack {
                glass(width: 43, height: 40).offset(y: 2)
                HStack(spacing: 15) {
                    Capsule().frame(width: 4, height: 9)
                    Capsule().frame(width: 4, height: 9)
                }.offset(y: -16)
                Rectangle().fill(.white.opacity(0.56)).frame(width: 42, height: 1).offset(y: -7)
                TimelineView(.everyMinute) { clock in
                    Text(String(Calendar(identifier: .gregorian).component(.day, from: clock.date)))
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                }.offset(y: 7)
            }
        case .focus:
            ZStack {
                Ellipse().fill(.linearGradient(colors: [.white.opacity(0.82), .white.opacity(0.23)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(Ellipse().strokeBorder(.white.opacity(0.46)))
                    .frame(width: 41, height: 35).offset(y: 4)
                Ellipse().frame(width: 8, height: 4).rotationEffect(.degrees(-36)).offset(x: -11, y: -5)
                ForEach(-1...1, id: \.self) { index in
                    Ellipse().frame(width: 4, height: 11).rotationEffect(.degrees(Double(index) * 56), anchor: .bottom)
                        .offset(y: -15)
                }
            }
        case .lock:
            Image(systemName: "lock.fill").font(.system(size: 40, weight: .medium))
                .foregroundStyle(.linearGradient(colors: [.white, .white.opacity(0.70)], startPoint: .top, endPoint: .bottom))
                .overlay {
                    ZStack {
                        Circle().frame(width: 6, height: 6)
                        Capsule().frame(width: 3, height: 8).offset(y: 3)
                    }.foregroundStyle(tool.colors[1].opacity(0.8)).offset(y: 6)
                }
        case .clean:
            ZStack {
                Capsule().frame(width: 16, height: 5).opacity(0.6).offset(y: 20)
                glass(width: 44, height: 36).offset(y: -2)
                Image(systemName: "paintbrush.pointed.fill").font(.system(size: 24)).rotationEffect(.degrees(-36)).offset(y: -3)
                Image(systemName: "sparkle").font(.system(size: 11)).offset(x: 12, y: -8)
            }
        }
    }

    private func glass(width: Double, height: Double) -> some View {
        let face = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return face.fill(.linearGradient(colors: [.white.opacity(0.38), .white.opacity(0.12)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(face.strokeBorder(.white.opacity(0.36))).frame(width: width, height: height)
    }
}

struct LauncherButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Feedback(configuration: configuration)
    }

    private struct Feedback: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var still
        @Environment(\.accessibilityReduceTransparency) private var opaque
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.colorScheme) private var scheme
        @Environment(\.isEnabled) private var enabled
        private final class Hover: ObservableObject {
            @Published var inside = false
        }
        @StateObject private var hover = Hover()

        var body: some View {
            let down = configuration.isPressed
            let raised = hover.inside && enabled && !down
            configuration.label
                .background {
                    if raised && !opaque && contrast == .standard {
                        let light = scheme == .dark ? MonitorInk.ice : Palette.accent(.light)
                        GlassSurface(shape: RoundedRectangle(cornerRadius: 22, style: .continuous), tint: light)
                            .padding(.horizontal, 6).padding(.vertical, -5).allowsHitTesting(false)
                    }
                }
                .opacity(down ? 0.77 : 1)
                .scaleEffect(still ? 1 : (down ? 0.96 : (raised ? 1.035 : 1)))
                .offset(y: raised && !still ? -3 : 0)
                .animation(still ? nil : LiquidSpring.hoverX.animation, value: raised)
                .animation(still ? nil : LiquidSpring.press.animation, value: down)
                .contentShape(Rectangle()).onHover { hover.inside = $0 }
        }
    }
}
