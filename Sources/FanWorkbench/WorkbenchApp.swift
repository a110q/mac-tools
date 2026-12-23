import AppKit
import FangxiaExplorer
import FangxiaRoutes
import Quartz
import SwiftUI

@main
struct WorkbenchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = WorkbenchModel()
    @StateObject private var navigation = ToolboxNavigation()
    @StateObject private var appearance = AppearancePreference()

    var body: some Scene {
        Window("方匣", id: "workbench") {
            ToolboxView(model: model, navigation: navigation, appearance: appearance)
                .onAppear {
                    appDelegate.explorer = navigation.explorer
                    appDelegate.routes = navigation.routes
                    appearance.value.apply()
                }
                .frame(minWidth: 640, minHeight: 590)
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
                    model.stopForSleep()
                }
        }
        .defaultSize(width: 1080, height: 740)
        .commands {
            CommandMenu("前往") {
                DestinationMenu(navigation: navigation, shortcuts: true)
            }
            CommandGroup(after: .sidebar) {
                Menu("外观") { AppearanceChoices(preference: appearance) }
                Divider()
                Button(navigation.toggleTitle, action: navigation.toggleSidebar)
                    .keyboardShortcut("s", modifiers: [.control, .command])
                    .disabled(navigation.capacity == .hidden)
                Button("侧边栏仅显示图标") { navigation.choose(.icons) }
                    .disabled(navigation.capacity == .hidden || navigation.sidebar == .icons)
                Button("展开侧边栏") { navigation.choose(.expanded) }
                    .disabled(navigation.capacity != .expanded || navigation.sidebar == .expanded)
            }
            LauncherCommands(navigation: navigation, launcher: navigation.launcher)
            CommandMenu("风扇") {
                Button("应用自定义转速") { model.apply() }
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .disabled(navigation.page != .fans || !model.customExpanded || !model.canApply)
                Button(model.phase == .authorizing ? "取消调速申请" : "恢复系统自动") { model.restore() }
                    .keyboardShortcut("0", modifiers: [.command, .shift])
                    .disabled(!model.canRestore)
            }
        }
    }
}

private struct LauncherCommands: Commands {
    @ObservedObject var navigation: ToolboxNavigation
    @ObservedObject var launcher: LauncherModel

    var body: some Commands {
        CommandMenu("启动台") {
            Toggle("只看系统应用", isOn: $launcher.systemOnly)
                .disabled(navigation.page != .launcher)
            Button(launcher.grouped ? "平铺应用" : "按文件夹显示") { launcher.toggleFolders() }
                .disabled(navigation.page != .launcher)
            Button("清除筛选") { launcher.clearFilters() }
                .disabled(navigation.page != .launcher || !launcher.hasFilters)
            Divider()
            Button("刷新应用列表") { Task { await launcher.refresh(force: true) } }
                .keyboardShortcut("r")
                .disabled(!navigation.page.isApplicationList || launcher.loading)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var explorer: ExplorerWorkspace?
    weak var routes: RouteWorkspace?
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { explorer?.hasPreview == true }
    }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { explorer?.beginPreview(panel) }
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { explorer?.endPreview(panel) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard routes?.canTerminate != false else { NSSound.beep(); return .terminateCancel }
        return explorer?.terminationReply(for: sender) ?? .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
