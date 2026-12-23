import FangxiaExplorer
import FangxiaRoutes
import SwiftUI

enum ToolboxGroup: String, CaseIterable {
    case system = "系统", applications = "应用", productivity = "效率", screen = "屏幕"

    var pages: [ToolboxPage] {
        switch self {
        case .system: [.monitor, .fans, .routes]
        case .applications: [.launcher, .recent, .files]
        case .productivity: [.tool(.calendar), .tool(.focus)]
        case .screen: [.tool(.lock), .tool(.clean)]
        }
    }
}

enum ToolboxPage: Hashable, CaseIterable {
    case monitor, fans, routes, launcher, recent, files, tool(Utility)

    static let allCases = ToolboxGroup.allCases.flatMap(\.pages)

    var title: String {
        switch self {
        case .monitor: "系统概览"
        case .fans: "风扇控制"
        case .routes: "路由助手"
        case .launcher: "启动台"
        case .recent: "最近打开"
        case .files: "文件管理"
        case .tool(let tool): tool.rawValue
        }
    }

    var symbol: String {
        switch self {
        case .monitor: "waveform.path.ecg"
        case .fans: "fanblades"
        case .routes: "arrow.triangle.branch"
        case .launcher: "square.grid.3x3.fill"
        case .recent: "clock.arrow.circlepath"
        case .files: "folder.fill"
        case .tool(.calendar): "calendar"
        case .tool(.focus): "timer"
        case .tool(.lock): "lock"
        case .tool(.clean): "sparkles.tv"
        }
    }

    // Keep the original eight shortcuts independent of the visual grouping.
    var number: Int {
        switch self {
        case .monitor: 1
        case .fans: 2
        case .routes: 0
        case .launcher: 3
        case .recent: 4
        case .tool(.calendar): 5
        case .tool(.focus): 6
        case .tool(.lock): 7
        case .tool(.clean): 8
        case .files: 9
        }
    }
    var isApplicationList: Bool { self == .launcher || self == .recent }
    var usesLauncher: Bool {
        switch self {
        case .launcher, .recent, .tool: true
        default: false
        }
    }

    func light(_ scheme: ColorScheme) -> Color {
        switch self {
        case .monitor, .fans, .routes: return MonitorInk.teal(scheme)
        case .launcher, .recent, .files: return MonitorInk.blue(scheme)
        case .tool(let tool):
            if scheme == .dark { return tool.colors[0] }
            switch tool {
            case .calendar: return Color(red: 0.76, green: 0.14, blue: 0.22)
            case .focus: return Palette.warning(scheme)
            case .lock: return MonitorInk.blue(scheme)
            case .clean: return Color(red: 0.42, green: 0.23, blue: 0.77)
            }
        }
    }
}

enum SidebarMode: Equatable {
    case expanded, icons, hidden

    var width: CGFloat {
        switch self {
        case .expanded: 184
        case .icons: 60
        case .hidden: 0
        }
    }

    static func capacity(for width: CGFloat) -> Self {
        let room = width - 640 - 1
        return room >= expanded.width ? .expanded : (room >= icons.width ? .icons : .hidden)
    }

    func fitting(_ capacity: Self) -> Self { width <= capacity.width ? self : capacity }
}

@MainActor
final class ToolboxNavigation: ObservableObject {
    let launcher: LauncherModel
    // A narrow window can temporarily override the choice, never the restore target.
    @Published var capacity: SidebarMode = .hidden
    @Published private(set) var preference: SidebarMode = .expanded
    private var restoreMode: SidebarMode = .expanded
    var sidebar: SidebarMode { preference.fitting(capacity) }
    var toggleTitle: String { sidebar == .hidden ? "显示侧边栏" : "隐藏侧边栏" }

    func choose(_ mode: SidebarMode) {
        guard mode != preference else { return }
        if mode == .hidden { restoreMode = preference }
        preference = mode
    }

    func toggleSidebar() {
        guard capacity != .hidden else { return }
        choose(sidebar == .hidden ? restoreMode : .hidden)
    }

    let explorer: ExplorerWorkspace
    let routes = RouteWorkspace()

    init(launcher: LauncherModel = LauncherModel(appearance: .local),
         explorer: ExplorerWorkspace = ExplorerWorkspace()) {
        self.launcher = launcher
        self.explorer = explorer
        explorer.onEmpty = { [weak self] in
            if self?.page == .files { self?.page = .monitor }
        }
        explorer.onReveal = { [weak self] in self?.page = .files }
    }

    @Published var page: ToolboxPage = .monitor {
        didSet {
            if page != .tool(.clean) { launcher.cleaning.end() }
            switch page {
            case .monitor, .fans, .files, .routes: break
            case .launcher, .recent:
                let section: LauncherSection = page == .launcher ? .apps : .recent
                if launcher.section != section { launcher.section = section }
            case .tool(let tool): launcher.selectTool(tool)
            }
        }
    }
}

struct CompactNavigation: View {
    @ObservedObject var navigation: ToolboxNavigation

    var body: some View {
        Menu {
            DestinationMenu(navigation: navigation, shortcuts: false)
        } label: {
            Label(navigation.page.title, systemImage: navigation.page.symbol).labelStyle(.titleAndIcon)
        }
        .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
        .help("前往其他工具").accessibilityIdentifier("toolbox-pages")
    }
}

struct DestinationMenu: View {
    @ObservedObject var navigation: ToolboxNavigation
    let shortcuts: Bool

    var body: some View {
        ForEach(ToolboxGroup.allCases, id: \.self) { group in
            Section(group.rawValue) {
                ForEach(group.pages, id: \.self) { page in
                    Button { navigation.page = page } label: {
                        Label(page.title, systemImage: navigation.page == page ? "checkmark" : page.symbol)
                    }
                    .keyboardShortcut(shortcuts ? KeyboardShortcut(KeyEquivalent(Character(String(page.number)))) : nil)
                    .accessibilityIdentifier("destination-\(page.number)")
                }
            }
        }
    }
}

struct SidebarToggle: View {
    @ObservedObject var navigation: ToolboxNavigation

    var body: some View {
        Button(action: navigation.toggleSidebar) {
            Label(navigation.toggleTitle, systemImage: "sidebar.left")
        }
        .help(navigation.toggleTitle + "  ⌃⌘S")
        .accessibilityIdentifier("toggle-sidebar")
    }
}
