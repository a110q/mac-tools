import AppKit
import FangxiaAppearance
import SwiftUI

struct LauncherView: View {
    @ObservedObject var model: LauncherModel
    @ObservedObject private var appearance: LauncherAppearance
    let visible: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    @FocusState private var searching: Bool
    let selectTool: (Utility) -> Void

    init(model: LauncherModel, visible: Bool = false, selectTool: ((Utility) -> Void)? = nil) {
        self.model = model
        appearance = model.appearance
        self.visible = visible
        self.selectTool = selectTool ?? model.selectTool
    }

    private var tools: Bool { model.section == .tools }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 740 || geo.size.height < 650
            VStack(spacing: 0) {
                toolbar(compact: compact).padding(.top, compact ? 16 : 28)
                    .animation(still ? nil : .snappy(duration: 0.27), value: model.section)
                if let error = appearance.error ?? model.launchError {
                    HStack {
                        Label(error, systemImage: "exclamationmark.triangle").lineLimit(2).help(error)
                        Button {
                            if appearance.error != nil { appearance.error = nil } else { model.launchError = nil }
                        } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("关闭提示")
                    }.foregroundStyle(Palette.warning(scheme))
                }
                let travel = sectionTravel(compact: compact)
                ZStack(alignment: .top) {
                    VStack(spacing: 0) {
                        if model.section == .apps {
                            ApplicationInitials(model: model).padding(.top, compact ? 9 : 19)
                                .padding(.bottom, compact ? 6 : 12)
                        }
                        if tools { toolContent(compact: compact) }
                        else { ApplicationGrid(model: model, compact: compact, searching: searching) }
                    }
                    .padding(.top, model.section == .apps ? 0 : (compact ? 8 : 18))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .id(model.section)
                    .transition(.identity)
                }
                // Move one live results layer, not two grids bound to the same selection.
                .keyframeAnimator(initialValue: CGFloat.zero, trigger: model.section) { content, phase in
                    content.offset(x: travel * phase).opacity(travel == 0 ? 1 : 1 - 0.8 * phase)
                } keyframes: { _ in
                    if travel == 0 {
                        MoveKeyframe(0)
                    } else {
                        MoveKeyframe(1)
                        CubicKeyframe(0, duration: 0.32, startVelocity: -7, endVelocity: 0)
                    }
                }
                .clipped()
            }
            .padding(.horizontal, compact ? 20 : 32)
            .frame(maxWidth: 1220, maxHeight: .infinity, alignment: .top)
            .frame(maxWidth: .infinity)
            .onChange(of: geo.size.width, initial: true) { _, width in model.resize(width: width) }
        }
        .background { LauncherBackdrop(appearance: appearance, visible: visible) }
        .task { await appearance.load() }
        .task { await model.refresh() }
        .onChange(of: tools) { _, showingTools in
            if !showingTools { Task { await model.refresh() } }
        }
        .onDisappear { model.cleaning.end() }
    }

    private func sectionTravel(compact: Bool) -> CGFloat {
        guard visible, !still else { return 0 }
        let order = LauncherSection.allCases
        let forward = order.prefix { $0 != model.section }.contains(model.previousSection)
        return (forward ? 1 : -1) * (compact ? 48 : 68)
    }

    private func toolbar(compact: Bool) -> some View {
        return HStack(spacing: compact ? 8 : 18) {
            searchBar.frame(maxWidth: 320)
            Spacer(minLength: 0)
            HStack(spacing: compact ? 6 : 10) {
                if model.section == .apps {
                    ApplicationCategoryMenu(model: model)
                    Divider().frame(height: 18)
                    Button { model.toggleFolders() } label: {
                        Image(systemName: model.grouped ? "folder.fill" : "folder")
                            .font(.system(size: 16, weight: .medium)).frame(width: 28, height: 34).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("launcher-folders")
                        .accessibilityLabel(model.grouped ? "平铺应用" : "按文件夹显示")
                        .help(model.grouped ? "平铺应用" : "按文件夹显示")
                        .accessibilityAddTraits(model.grouped ? .isSelected : [])
                }
                if !tools {
                    Menu {
                        if model.section == .apps { Toggle("只看系统应用", isOn: $model.systemOnly) }
                        Button("刷新应用列表") { Task { await model.refresh(force: true) } }.disabled(model.loading)
                    } label: {
                        Image(systemName: model.systemOnly && model.section == .apps ? "line.3.horizontal.decrease.circle.fill" : "slider.horizontal.3")
                            .font(.system(size: 15)).frame(width: 26, height: 32)
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("筛选和刷新").accessibilityLabel("筛选和刷新")
                }
                AppearanceMenu(appearance: appearance).frame(width: 28, height: 34)
            }.fixedSize().padding(.horizontal, tools ? 5 : 12).frame(height: 38)
                .background { GlassSurface(shape: Capsule()) }
        }
        .frame(maxWidth: .infinity)
    }

    private var searchBar: some View {
        HStack(spacing: 9) {
            Button { searching = true } label: { Image(systemName: "magnifyingglass").font(.title3.weight(.medium)) }
                .buttonStyle(.plain).keyboardShortcut("f").help("搜索").accessibilityLabel("搜索")
            let prompt = tools ? "搜索工具" : (model.section == .recent ? "搜索最近打开" : "搜索应用")
            TextField(prompt, text: $model.query, prompt: Text(prompt).foregroundColor(scheme == .dark ? .white.opacity(0.72) : .black.opacity(0.64)))
                .textFieldStyle(.plain).font(.system(size: 14)).focused($searching).onSubmit { openFirst() }
                .onExitCommand {
                    if model.folder != nil { model.closeFolder() }
                    else if model.query.isEmpty { searching = false } else { model.query = "" }
                }
            if !model.query.isEmpty {
                Button { model.query = ""; searching = true } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 22, height: 22)
                        .background(.primary.opacity(0.1), in: Circle())
                }
                .buttonStyle(.plain).accessibilityLabel("清除搜索").help("清除搜索")
                .transition(still ? .identity : .scale(scale: 0.4, anchor: .trailing).combined(with: .opacity))
            }
        }
        .animation(still ? nil : (model.query.isEmpty ? LiquidSpring.budIn : .budOut).animation, value: model.query.isEmpty)
        .padding(.leading, 14).padding(.trailing, 8).frame(height: 38)
        .modifier(LauncherGlass(shape: Capsule(), frosted: false))
        .overlay { PrismEdge(shape: Capsule(), tint: searching ? MonitorInk.teal(scheme) : MonitorInk.blue(scheme),
                             trigger: searching ? nil : model.section) }
        .overlay(Capsule().strokeBorder(searching ? Palette.accent(scheme) : .clear).allowsHitTesting(false))
    }

    private func openFirst() {
        if tools, !model.query.isEmpty, let first = model.tools.first { select(first) }
        else if model.showingFolders, let first = model.folderOrder.first { model.openFolder(first) }
        else if !tools, let app = model.visible.first { Task { await model.launch(app) } }
    }

    private func select(_ tool: Utility) {
        selectTool(tool)
        searching = false
    }

    @ViewBuilder private func toolContent(compact: Bool) -> some View {
        if !model.query.isEmpty {
            if model.tools.isEmpty {
                ContentUnavailableView.search(text: String(model.query.prefix(40)))
            } else {
                HStack(spacing: 0) {
                    ForEach(model.tools, id: \.self) { tool in
                        Button { select(tool) } label: {
                            VStack(spacing: compact ? 8 : 12) {
                                ToolIcon(tool: tool)
                                Text(tool.rawValue)
                            }
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .frame(maxWidth: 168).frame(height: compact ? 120 : 146)
                        }.buttonStyle(LauncherButtonStyle()).accessibilityLabel(tool.rawValue)
                            .accessibilityIdentifier("launcher-tool-\(tool.rawValue)")
                    }
                }
                .frame(maxWidth: .infinity).padding(.bottom, compact ? 14 : 24)
            }
        } else {
            let selected = model.utility
            ZStack {
              Group {
                switch selected {
                case .calendar: CalendarPanel(month: model.calendar, compact: compact)
                case .focus: FocusPanel(timer: model.timer, compact: compact)
                case .lock, .clean:
                    ScreenActionPanel(tool: selected) {
                        if selected == .lock {
                            if !ScreenLock.request() { model.launchError = "系统未接受锁屏请求，请使用苹果菜单中的“锁定屏幕”。" }
                        } else if !model.cleaning.start() { model.launchError = "无法开始屏幕清洁，请先激活方匣窗口。" }
                    }
                }
              }
              .id(selected).transition(still ? .identity : .opacity.combined(with: .scale(scale: 0.975)))
            }
            .animation(still ? nil : .spring(duration: 0.31, bounce: 0.1), value: selected)
            .padding(.horizontal, compact ? 12 : 24).padding(.vertical, compact ? 24 : 34)
            .frame(maxWidth: selected == .calendar ? 806 : 608)
            .modifier(LauncherGlass(shape: RoundedRectangle(cornerRadius: compact ? 24 : 32, style: .continuous)))
            .overlay {
                PrismEdge(shape: RoundedRectangle(cornerRadius: compact ? 24 : 32, style: .continuous),
                          tint: selected.colors[0], trigger: selected)
            }
            .frame(maxHeight: .infinity).padding(.bottom, compact ? 40 : 60)
        }
    }
}
