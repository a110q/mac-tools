import FangxiaAppearance
import SwiftUI

struct ToolboxSidebar: View {
    @ObservedObject var navigation: ToolboxNavigation
    let mode: SidebarMode
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Namespace private var selection

    private var icons: Bool { mode == .icons }
    private var plain: Bool { opaque || contrast == .increased }
    private var light: Color { navigation.page.light(scheme) }

    private static let logo: NSImage? = {
        var url = Bundle.main.url(forResource: "Fangxia", withExtension: "icns")
        #if DEBUG
        if url == nil { url = URL(fileURLWithPath: "Resources/Fangxia.icns") }
        #endif
        return url.flatMap(NSImage.init(contentsOf:))
    }()

    var body: some View {
        GeometryReader { size in
            let short = size.size.height < 720
            let tight = size.size.height < 620
            VStack(spacing: 0) {
                header.frame(height: 40).padding(.bottom, short ? 10 : 24)
                VStack(spacing: tight ? 6 : (short ? 10 : 22)) {
                    ForEach(ToolboxGroup.allCases, id: \.self) { group in
                        VStack(alignment: .leading, spacing: 3) {
                            if !icons {
                                Text(group.rawValue).font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.primary.opacity(plain ? 1 : 0.66))
                                    .padding(.leading, 11).frame(height: 17).accessibilityAddTraits(.isHeader)
                            } else if group != .system {
                                Capsule().fill(.primary.opacity(plain ? 0.55 : 0.18)).frame(width: 22, height: 1)
                                    .frame(maxWidth: .infinity).padding(.bottom, short ? 10 : 16)
                            }
                            ForEach(group.pages, id: \.self) { page in
                                row(page, height: tight ? 34 : (short ? 38 : 42))
                            }
                        }
                    }
                }
                Spacer(minLength: 8)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .bottom) {
                        if !plain {
                            SidebarSilk(light: light).frame(maxHeight: 138)
                                .opacity(icons ? 0.36 : 0.8).padding(.horizontal, icons ? -9 : -10)
                        }
                    }
                Button { navigation.choose(.hidden) } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 20)
                        if !icons {
                            Text("隐藏侧栏").fixedSize()
                            Spacer(minLength: 0)
                        }
                    }.padding(.horizontal, 10).frame(maxWidth: .infinity).frame(height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(RailButtonStyle()).font(.system(size: 13, weight: .medium))
                .accessibilityLabel("隐藏侧边栏").help("隐藏侧边栏，铺满内容区  ⌃⌘S")
                .accessibilityIdentifier("sidebar-hide")
            }
            .padding(.horizontal, icons ? 9 : 10).padding(.vertical, short ? 12 : 18)
            .frame(width: mode.width, height: size.size.height)
        }
        .frame(width: mode.width)
        .background {
            GlassWash()
            if !plain {
                Rectangle().fill(.ultraThinMaterial)
                LinearGradient(colors: [light.opacity(0.10), .clear, .clear, MonitorInk.ice.opacity(0.09)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .clipped()
        .overlay(alignment: .trailing) { Rectangle().fill(.primary.opacity(plain ? 0.5 : 0.14)).frame(width: 1) }
        .padding(.trailing, 1)
        .animation(still ? nil : LiquidSpring.slide.animation, value: navigation.page)
        .accessibilityElement(children: .contain).accessibilityLabel("工具导航")
    }

    private var header: some View {
        HStack(spacing: 7) {
            if !icons {
                if let logo = Self.logo {
                    Image(nsImage: logo).resizable().frame(width: 40, height: 40).accessibilityHidden(true)
                }
                Text("方匣").font(.system(size: 17, weight: .semibold)).fixedSize()
                Spacer(minLength: 0)
            }
            if navigation.capacity == .expanded {
                let title = icons ? "展开侧边栏" : "收起为图标"
                Button { navigation.choose(icons ? .expanded : .icons) } label: {
                    Image(systemName: icons ? "chevron.right.2" : "chevron.left.2")
                        .font(.system(size: 13, weight: .semibold)).frame(width: 34, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(GlassPress(height: 32, inset: 0)).help(title).accessibilityLabel(title)
                .accessibilityIdentifier("sidebar-fold")
            } else if icons, let logo = Self.logo {
                Image(nsImage: logo).resizable().frame(width: 38, height: 38).accessibilityHidden(true)
            }
        }
    }

    private func row(_ page: ToolboxPage, height: CGFloat) -> some View {
        let selected = navigation.page == page
        return Button { navigation.page = page } label: {
            HStack(spacing: 0) {
                Image(systemName: page.symbol)
                    .font(.system(size: icons ? 17 : 16, weight: .medium))
                    .symbolEffect(.bounce, value: selected && !still)
                    .foregroundStyle(page.light(scheme)).frame(width: 22)
                    .shadow(color: page.light(scheme).opacity(selected && !plain && scheme == .dark ? 0.58 : 0), radius: 6)
                    .accessibilityHidden(true)
                if !icons {
                    Text(page.title).font(.system(size: 14, weight: selected ? .semibold : .regular))
                        .fixedSize().padding(.leading, 9)
                    Spacer(minLength: 3)
                    if page == .tool(.focus) { FocusReadout(timer: navigation.launcher.timer, icons: false) }
                }
            }
            .padding(.horizontal, icons ? 0 : 10).frame(maxWidth: .infinity).frame(height: height)
            .contentShape(Rectangle())
            .background {
                if selected {
                    GlassSurface(shape: Capsule(), tint: light)
                        .overlay(Capsule().strokeBorder(light.opacity(plain ? 1 : 0.36), lineWidth: plain ? 2 : 1))
                        .matchedGeometryEffect(id: "current", in: selection)
                }
            }
        }
        .buttonStyle(RailButtonStyle()).help("\(page.title)  ⌘\(page.number)")
        .modifier(SidebarLabel(page: page, timer: navigation.launcher.timer, icons: icons))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("sidebar-\(page.number)")
    }
}

private struct RailButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var still

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Rollover())
            .scaleEffect(configuration.isPressed && !still ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(still ? nil : LiquidSpring.press.animation, value: configuration.isPressed)
    }

    private struct Rollover: View {
        @Environment(\.accessibilityReduceMotion) private var still
        private final class Hover: ObservableObject { @Published var inside = false }
        @StateObject private var hover = Hover()
        var body: some View {
            Capsule().fill(.primary.opacity(hover.inside ? 0.075 : 0))
                .onHover { hover.inside = $0 }.animation(still ? nil : .easeOut(duration: 0.14), value: hover.inside)
        }
    }
}

private struct SidebarLabel: ViewModifier {
    let page: ToolboxPage
    let timer: FocusTimer
    let icons: Bool

    func body(content: Content) -> some View {
        if page == .tool(.focus) {
            content.modifier(FocusStatus(timer: timer, icons: icons))
        } else {
            content.accessibilityLabel(page.title)
        }
    }
}

private struct FocusStatus: ViewModifier {
    @ObservedObject var timer: FocusTimer
    let icons: Bool

    func body(content: Content) -> some View {
        let value = switch timer.status {
        case .ready: ""
        case .running: timer.clock
        case .paused: "已暂停，\(timer.clock)"
        case .done: "计时结束"
        }
        content.accessibilityLabel(Utility.focus.rawValue).accessibilityValue(value)
            .overlay(alignment: .topTrailing) {
                if icons {
                    FocusReadout(timer: timer, icons: true).padding(3).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }
}

private struct FocusReadout: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var timer: FocusTimer
    let icons: Bool
    var body: some View {
        if timer.status != .ready {
            HStack(spacing: 2) {
                if icons {
                    let glyph = timer.status == .paused ? "pause.fill" : (timer.status == .done ? "checkmark" : "play.fill")
                    Image(systemName: glyph).font(.system(size: 7, weight: .bold))
                        .frame(width: 13, height: 13).background(MonitorInk.surface(scheme), in: Circle())
                } else {
                    if timer.status == .paused { Image(systemName: "pause.fill").font(.system(size: 8)) }
                    Text(timer.status == .done ? "结束" : timer.clock)
                }
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.primary).fixedSize()
            .accessibilityHidden(true)
        }
    }
}

private struct SidebarSilk: View {
    let light: Color
    var body: some View {
        Canvas { context, size in
            guard size.height > 30 else { return }
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * size.width, y: size.height * (1 - y / 165)) }
            let fiber = GraphicsContext.Shading.linearGradient(Gradient(colors: [light, MonitorInk.ice.opacity(0.32), light]),
                                                               startPoint: point(0, 80), endPoint: point(1, 80))
            for n in 0...19 {
                let t = CGFloat(n) / 19
                var strand = Path()
                strand.move(to: point(-0.1, 150 - t * 74))
                strand.addCurve(to: point(1.1, 34 + t * 130), control1: point(0.29, 6 + t * 118),
                                control2: point(0.64, 164 - t * 194))
                context.opacity = n == 0 ? 0.88 : 0.38 - t * 0.28
                context.stroke(strand, with: fiber, lineWidth: n == 0 ? 1.3 : 0.65)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
