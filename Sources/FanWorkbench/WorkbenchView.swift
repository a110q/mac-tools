import FanCore
import FangxiaRoutes
import SwiftUI

struct ToolboxView: View {
    @ObservedObject var model: WorkbenchModel
    @ObservedObject var navigation: ToolboxNavigation
    @ObservedObject var appearance: AppearancePreference
    @StateObject private var monitor = SystemMonitor()
    @StateObject private var exposure = MonitorMotion()
    @Environment(\.appearsActive) private var active
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let activity = MonitorActivity(page: navigation.page, visible: exposure.visible, active: active)
        let fanInterval = model.readingInterval(visible: exposure.visible, active: active)
        ToolboxLayout(navigation: navigation) {
            ZStack {
                switch navigation.page {
                case .monitor:
                    SystemMonitorView(monitor: monitor, fans: model, activity: activity)
                case .fans:
                    WorkbenchView(model: model)
                case .routes:
                    EmbeddedRoutes(workspace: navigation.routes)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.identity)
                case .files:
                    EmbeddedExplorer(workspace: navigation.explorer)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.identity)
                case .launcher, .recent, .tool:
                    LauncherView(model: navigation.launcher, visible: exposure.visible) { tool in
                        navigation.page = .tool(tool)
                    }
                    .transition(still ? .identity : .scale(scale: 0.98).combined(with: .opacity))
                    .zIndex(1)
                }
            }
            .animation(still ? nil : .smooth(duration: 0.23), value: navigation.page.usesLauncher)
            .animation(still ? nil : .easeOut(duration: 0.16), value: navigation.page == .fans)
        }
        .background { MonitorMotion.Observer(motion: exposure).allowsHitTesting(false).accessibilityHidden(true) }
        .task(id: activity) { await monitor.monitor(activity) }
        .task(id: fanInterval) { if let fanInterval { await model.monitor(every: fanInterval) } }
        .navigationSubtitle(subtitle)
        .toolbar {
            if navigation.capacity != .hidden {
                ToolbarItem(placement: .navigation) {
                    SidebarToggle(navigation: navigation)
                }
            }
            if navigation.sidebar == .hidden {
                ToolbarItem(placement: .principal) {
                    CompactNavigation(navigation: navigation)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                AppearanceControl(preference: appearance)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { navigation.page = .fans } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "fanblades")
                        StatusLabel(status: model.status)
                    }
                }
                .help("风扇控制：\(model.status.title)")
                .accessibilityLabel("风扇控制，\(model.status.title)")
            }
        }
    }

    private var subtitle: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return [model.reading?.model, version.map { "v" + $0 }].compactMap { $0 }.joined(separator: "   ·   ")
    }
}

struct ToolboxLayout<Detail: View>: View {
    @ObservedObject var navigation: ToolboxNavigation
    @ViewBuilder let detail: Detail
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { geo in
            let capacity = SidebarMode.capacity(for: geo.size.width)
            let sidebar = navigation.preference.fitting(capacity)
            HStack(spacing: 0) {
                if sidebar != .hidden {
                    ToolboxSidebar(navigation: navigation, mode: sidebar)
                        .transition(still ? .identity : .move(edge: .leading).combined(with: .opacity))
                }
                detail.animation(nil, value: navigation.preference)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            }
            .background(MonitorInk.surface(scheme))
            .animation(still ? nil : .smooth(duration: 0.26), value: navigation.preference)
            .onChange(of: capacity, initial: true) { _, value in navigation.capacity = value }
        }
    }
}

struct WorkbenchView: View {
    @ObservedObject var model: WorkbenchModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { size in
            let compact = size.size.width < 740 || size.size.height < 640
            let gap: CGFloat = compact ? 14 : 22
            let inset: CGFloat = compact ? 20 : 32
            ScrollView {
                VStack(spacing: 0) {
                    if let reading = model.reading, !reading.fans.isEmpty {
                        FanReadings(model: model, reading: reading, compact: compact)
                            .frame(maxWidth: 1216)
                            .padding(.horizontal, inset)
                            .padding(.top, compact ? 14 : 24)
                            .padding(.bottom, gap)
                            .frame(maxWidth: .infinity)
                        VStack(alignment: .leading, spacing: gap) {
                            ControlPanel(model: model, reading: reading, compact: compact)
                            Divider()
                            SpeedChart(history: model.history, fans: reading.fans, fresh: model.fresh,
                                       lastRead: model.lastRead)
                                .frame(minHeight: compact ? 144 : 180, maxHeight: 360)
                        }
                        .padding(.horizontal, inset)
                        .padding(.vertical, gap)
                        .frame(maxWidth: 1280)
                    } else {
                        unavailable.padding(24)
                        if model.canRestore { Button("结束调速", action: model.restore) }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: size.size.height, alignment: .top)
                .background { WorkbenchBackground(compact: compact) }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .tint(Palette.accent(scheme))
    }

    @ViewBuilder private var unavailable: some View {
        if let error = model.readError {
            ContentUnavailableView("无法读取风扇", systemImage: "exclamationmark.triangle",
                                   description: Text(error))
        } else if model.reading != nil {
            ContentUnavailableView("未检测到风扇", systemImage: "fan",
                                   description: Text("系统报告这台 Mac 没有风扇。"))
        } else {
            ProgressView("正在读取风扇数据").frame(maxWidth: .infinity, minHeight: 280)
        }
    }
}

private struct StatusLabel: View {
    let status: ControlStatus
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 6) {
            switch status.tone {
            case .pending: ProgressView().controlSize(.small)
            case .caution: Image(systemName: "exclamationmark.triangle").foregroundStyle(Palette.warning(scheme))
            case .failure: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            case .active: Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(Palette.accent(scheme))
            case .normal: EmptyView()
            }
            Text(status.title).font(.body.weight(.medium))
                .foregroundStyle(status.tone == .caution ? Palette.warning(scheme) : .primary)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}
