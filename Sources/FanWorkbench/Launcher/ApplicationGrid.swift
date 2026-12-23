import SwiftUI

struct ApplicationGrid: View {
    @ObservedObject var model: LauncherModel
    let compact: Bool
    let searching: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    @StateObject private var paging = PageController()
    var pasteboard: NSPasteboard = .general

    private struct IconRequest: Equatable {
        let cache: ObjectIdentifier
        let urls: [URL]
    }

    var body: some View {
        // A fast refresh can replace the cache without changing the URLs or rendering the loading state.
        let icons = model.icons
        let request = IconRequest(cache: ObjectIdentifier(icons), urls: model.loading ? [] : model.iconQueue)
        if !model.unavailable.isEmpty {
            HStack {
                Label("部分应用目录无法读取", systemImage: "exclamationmark.triangle")
                    .help(model.unavailable.joined(separator: "\n"))
                Button("重试") { Task { await model.refresh(force: true) } }.disabled(model.loading)
            }.foregroundStyle(.secondary)
        }
        ZStack {
            if let folder = model.folder {
                VStack(spacing: 4) {
                    ZStack {
                        HStack {
                            Button { model.closeFolder() } label: {
                                Image(systemName: "chevron.left").frame(width: 36, height: 32).contentShape(Rectangle())
                            }.buttonStyle(.plain).keyboardShortcut(.escape, modifiers: [])
                                .accessibilityLabel("返回文件夹").help("返回文件夹")
                                .accessibilityIdentifier("launcher-folder-back")
                            Spacer()
                        }
                        Text(folder.rawValue).font(.title3.weight(.semibold))
                    }
                    results
                }
                .padding(.top, 10).padding(.horizontal, compact ? 10 : 16)
                .frame(maxWidth: 880, maxHeight: 584)
                .modifier(LauncherGlass(shape: RoundedRectangle(cornerRadius: 30, style: .continuous)))
                .padding(.bottom, compact ? 12 : 24)
                .transition(still ? .identity : .scale(scale: 0.62, anchor: paging.folderAnchor).combined(with: .opacity))
            } else {
                VStack(spacing: 0) { results }
                    .transition(still ? .identity : .opacity.combined(with: .scale(scale: 1.05)))
            }
        }
        .animation(still ? nil : .spring(duration: 0.32, bounce: 0.1), value: model.folder)
        .animation(still ? nil : .smooth(duration: 0.21), value: model.grouped)
        .modifier(FilterFeedback(trigger: FilterKey(query: model.query, category: model.category,
                                                     initial: model.initial, systemOnly: model.systemOnly)))
        .task(id: request) { await icons.prepare(request.urls) }
        .onChange(of: model.showingFolders) { paging.reset() }
        .sheet(item: $model.information) { info in
            ApplicationInfoSheet(info: info, thumbnail: model.icons.thumbnail(for: info.id))
        }
        .sheet(item: $model.uninstallTarget) { item in
            ApplicationUninstallSheet(item: item, thumbnail: model.icons.thumbnail(for: item.id),
                                      service: model.uninstaller) {
                await model.refresh(force: true)
            }
        }
        .onDisappear {
            model.information = nil
            model.uninstallTarget = nil
        }
    }

    @ViewBuilder private var results: some View {
        if model.loading {
            ProgressView("正在读取应用").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.results.isEmpty {
            if model.section == .apps && (model.category != nil || model.initial != nil || model.systemOnly) {
                ContentUnavailableView {
                    Label("没有匹配的应用", systemImage: "line.3.horizontal.decrease.circle")
                } actions: {
                    Button("清除筛选") { model.clearFilters() }.accessibilityIdentifier("launcher-clear-filters")
                }
            } else if !model.query.isEmpty {
                ContentUnavailableView("没有匹配的应用", systemImage: "magnifyingglass")
            } else if model.section == .recent {
                VStack(spacing: 20) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 40, weight: .light)).foregroundStyle(Palette.accent(scheme))
                        .frame(width: 92, height: 92).background { DialLens(tint: MonitorInk.mint) }
                        .accessibilityHidden(true)
                    Text("本次还没有打开过应用").font(.title3.weight(.medium))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 64)
            } else {
                ContentUnavailableView("未找到应用", systemImage: "square.grid.3x3")
            }
        } else if model.showingFolders {
            GeometryReader { size in
                let keys = model.folderOrder
                let columns = model.columns
                let height = min(184, size.size.height / 3)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: columns), spacing: 0) {
                    ForEach(Array(keys.enumerated()), id: \.element) { index, key in
                        let contents = model.folders[key, default: []]
                        let button = Button {
                            paging.folderAnchor = UnitPoint(x: (CGFloat(index % columns) + 0.5) / CGFloat(columns),
                                                            y: (CGFloat(index / columns) + 0.5) / 3)
                            model.openFolder(key)
                        } label: {
                            FolderTile(category: key, items: contents, icons: model.icons, compact: compact)
                                .frame(height: height)
                        }
                        .buttonStyle(LauncherButtonStyle()).help("\(key.rawValue) · \(contents.count) 个应用")
                        .accessibilityIdentifier("launcher-folder-\(key.rawValue)")
                        .accessibilityLabel("\(key.rawValue)，\(contents.count) 个应用")
                        if index == 0 && !searching { button.keyboardShortcut(.return, modifiers: []) }
                        else { button }
                    }
                }
            }
            .frame(maxHeight: 552)
        } else {
            GeometryReader { size in
                let pages = paging.pages(around: model.page, count: model.pageCount)
                PageStrip(model: model, width: size.size.width, paging: paging) {
                    ZStack(alignment: .topLeading) {
                        ForEach(pages, id: \.self) { page in
                            grid(page: page, size: size.size)
                                .offset(x: CGFloat(paging.lane.slot(for: page)) * size.size.width)
                                .allowsHitTesting(page == model.page)
                                .accessibilityHidden(page != model.page)
                                .transition(.identity)
                        }
                    }
                }
            }
            .frame(maxHeight: 552)
            .disabled(model.opening != nil)
            if model.pageCount > 1 { pager.padding(.bottom, compact ? 10 : 16).disabled(model.opening != nil) }
        }
    }

    private func grid(page: Int, size: CGSize) -> some View {
        let apps = model.items(on: page)
        let rowHeight = min(184, size.height / 3)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: model.columns), spacing: 0) {
            ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                tile(app, index: index, active: page == model.page, height: rowHeight).frame(height: rowHeight)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
    }

    @ViewBuilder private func tile(_ app: LauncherItem, index: Int, active: Bool, height: CGFloat) -> some View {
        let firstRow = index < model.columns
        let shortcut = index == 0 ? "↵" : "⌥\(index + 1)"
        let button = Button { Task { await model.launch(app) } } label: {
            VStack(spacing: compact ? 6 : 9) {
                AppIcon(thumbnail: model.icons.thumbnail(for: app.id), size: max(42, min(height - 40, compact ? 68 : 80)))
                    .overlay { if model.opening == app.id { ProgressView().controlSize(.small) } }
                Text(app.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    .truncationMode(.middle).frame(maxWidth: .infinity).padding(.horizontal, 6)
            }
        }
        .buttonStyle(LauncherButtonStyle()).help(firstRow ? "\(app.name)   \(shortcut)" : app.name)
        .accessibilityLabel("打开\(app.name)").accessibilityIdentifier("launcher-app-\(app.identifier)")
        .contextMenu {
            Button("打开", systemImage: "arrow.up.forward.app") { Task { await model.launch(app) } }
            Divider()
            Button("查看信息", systemImage: "info.circle") {
                if let info = ApplicationInfo(app) { model.information = info }
                else { reportMissing(app) }
            }
            Button("在访达中显示", systemImage: "folder") {
                guard app.isInstalled else { return reportMissing(app) }
                NSWorkspace.shared.activateFileViewerSelecting([app.id])
            }
            Divider()
            Button("复制路径", systemImage: "doc.on.doc") { copy(app.id.path) }
            Button("复制应用标识符", systemImage: "number") { copy(app.identifier) }
                .disabled(app.identifier.isEmpty)
            Divider()
            Button("卸载…", systemImage: "trash", role: .destructive) { model.uninstallTarget = app }
                .disabled(!model.uninstaller.allows(app) || model.opening != nil || model.loading)
        }
        if !active { button }
        else if index == 0 && !searching { button.keyboardShortcut(.return, modifiers: []) }
        else if index == 0 { button }
        else if firstRow { button.keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .option) }
        else { button }
    }

    private func reportMissing(_ app: LauncherItem) {
        model.launchError = "找不到原来的“\(app.name)”，请刷新应用列表。"
    }

    private func copy(_ value: String) {
        pasteboard.clearContents()
        guard pasteboard.setString(value, forType: .string), pasteboard.string(forType: .string) == value else {
            model.launchError = "复制失败，请重试。"
            return
        }
        model.launchError = nil
    }

    private func turn(to page: Int) {
        paging.turn(to: page, model: model, still: still)
    }

    private var pager: some View {
        let start = max(0, min(model.page - 5, model.pageCount - 11))
        return HStack(spacing: 0) {
            Button { turn(to: model.page - 1) } label: { Image(systemName: "chevron.left").frame(width: 32, height: 30) }
                .keyboardShortcut("[").disabled(model.page == 0).accessibilityLabel("上一页").help("上一页")
            HStack(spacing: 0) {
                ForEach(start..<min(start + 11, model.pageCount), id: \.self) { page in
                    Button { turn(to: page) } label: {
                        Circle().fill(.primary.opacity(0.32)).frame(width: 6, height: 6)
                            .frame(width: 18, height: 30).contentShape(Rectangle())
                    }.accessibilityLabel("第 \(page + 1) 页，共 \(model.pageCount) 页")
                        .accessibilityIdentifier("launcher-page-\(page + 1)")
                        .accessibilityAddTraits(page == model.page ? .isSelected : [])
                }
            }.overlay(alignment: .leading) {
                PageMarker(offset: paging.offset, lane: paging.lane, page: model.page,
                           start: start, count: min(11, model.pageCount))
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            Button { turn(to: model.page + 1) } label: { Image(systemName: "chevron.right").frame(width: 32, height: 30) }
                .keyboardShortcut("]").disabled(model.page + 1 == model.pageCount).accessibilityLabel("下一页").help("下一页")
        }.buttonStyle(.plain).font(.system(size: 11, weight: .medium))
    }
}

private struct PageMarker: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @ObservedObject var offset: PageController.Offset
    let lane: PageLane
    let page, start, count: Int

    var body: some View {
        let position = offset.position.map { lane.progress(at: $0) } ?? CGFloat(page)
        let index = min(CGFloat(count - 1), max(0, position - CGFloat(start)))
        let light = scheme == .dark ? MonitorInk.mint : Palette.accent(.light)
        PageLens(index: index, light: light, glow: !opaque && contrast != .increased)
    }
}

// Animate the position, not just the two identical pill widths at rest.
private struct PageLens: View, Animatable {
    var index: CGFloat
    let light: Color
    let glow: Bool

    nonisolated var animatableData: CGFloat {
        get { index }
        set { index = newValue }
    }

    var body: some View {
        let wave = sin(index * .pi)
        let stretch = wave * wave * 7
        Capsule().fill(light).frame(width: 10 + stretch, height: 7)
            .shadow(color: light.opacity(glow ? 0.75 : 0), radius: 4)
            .offset(x: 4 - stretch / 2 + index * 18)
            .transaction { $0.animation = nil }
    }
}

private struct FilterKey: Equatable {
    let query: String
    let category: LauncherCategory?
    let initial: String?
    let systemOnly: Bool
}

private struct FilterFeedback: ViewModifier {
    let trigger: FilterKey
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        if still { content }
        else {
            content.keyframeAnimator(initialValue: 0.0, trigger: trigger) { view, phase in
                view.opacity(1 - 0.16 * phase).offset(y: phase * 5)
            } keyframes: { _ in
                CubicKeyframe(1, duration: 0.055)
                CubicKeyframe(0, duration: 0.16)
            }
        }
    }
}

private struct FolderTile: View {
    let category: LauncherCategory
    let items: [LauncherItem]
    let icons: LauncherIcons
    let compact: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let edge: CGFloat = compact ? 62 : 72
        let shape = RoundedRectangle(cornerRadius: edge * 0.26, style: .continuous)
        VStack(spacing: compact ? 9 : 13) {
            Grid(horizontalSpacing: 1, verticalSpacing: 1) {
                ForEach(0..<2) { row in
                    GridRow {
                        ForEach(0..<2) { column in
                            let index = 2 * row + column
                            if index < items.count {
                                AppIcon(thumbnail: icons.thumbnail(for: items[index].id), size: edge * 0.39)
                            } else { Color.clear.frame(width: edge * 0.39, height: edge * 0.39) }
                        }
                    }
                }
            }
            .frame(width: edge, height: edge)
            .background {
                if opaque || contrast == .increased { shape.fill(scheme == .dark ? Color(white: 0.25) : .white) }
                else {
                    shape.fill(.linearGradient(colors: [.white.opacity(0.32), .white.opacity(0.1)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                shape.strokeBorder(.primary.opacity(0.22))
            }
            Text(category.rawValue).font(.system(size: 13, weight: .medium)).lineLimit(1)
        }.frame(maxWidth: .infinity)
    }
}

// Only the offset modifier observes per-event changes; don't rebuild the icons on every sample.
@MainActor final class PageController: ObservableObject {
    final class Offset: ObservableObject {
        @Published var position: CGFloat?
    }
    let offset = Offset()
    @Published private(set) var lane = PageLane()
    var folderAnchor = UnitPoint.center
    private var origin: CGFloat?
    private var glide: PageGlide?
    var mouse = SwipeSpeed()

    func pages(around page: Int, count: Int) -> [Int] {
        lane.pages(around: page, count: count)
    }

    func reset() {
        origin = nil
        glide = nil
        mouse = SwipeSpeed()
        if lane != PageLane() {
            lane = PageLane()
        }
        offset.position = nil
    }

    func respond(_ change: PageScroll.Change, model: LauncherModel, width: CGFloat, still: Bool,
                 now: TimeInterval = CACurrentMediaTime()) {
        guard width > 0 else { return }
        switch change {
        case .stay: break
        case .track(let distance):
            guard !still else { return }
            if origin == nil {
                origin = glide?.position(at: now) ?? CGFloat(lane.slot(for: model.page))
                glide = nil
            }
            let shift = CGFloat(lane.shift)
            let position = PageGlide.track(origin: (origin ?? 0) + shift, distance: distance,
                                           width: width, page: model.page, count: model.pageCount) - shift
            if offset.position != position { offset.position = position }
        case .release(let distance, let speed):
            mouse = SwipeSpeed()
            let step = PageGlide.step(distance: distance, speed: speed, width: width)
            guard origin != nil || step != 0 else { return }
            let base = origin.map { Int($0.rounded()) } ?? lane.slot(for: model.page)
            let center = lane.slot(for: model.page)
            let target = lane.page(at: min(center + 1, max(center - 1, base + step)))
            turn(to: target, model: model, still: still, velocity: -speed / width, now: now)
        case .cancel:
            mouse = SwipeSpeed()
            if origin != nil { turn(to: model.page, model: model, still: still, now: now) }
        case .step(let delta):
            turn(to: model.page + delta, model: model, still: still, now: now)
        }
    }

    func turn(to page: Int, model: LauncherModel, still: Bool, velocity: CGFloat? = nil,
              now: TimeInterval = CACurrentMediaTime()) {
        let old = model.page
        let from = glide?.position(at: now) ?? offset.position ?? CGFloat(lane.slot(for: old))
        let target = min(model.pageCount - 1, max(0, page))
        guard origin != nil || old != target else { return }
        origin = nil
        mouse = SwipeSpeed()
        let forward = target == old ? CGFloat(lane.slot(for: old)) > from : target > old
        let next = lane.moving(from: from, to: target, forward: forward, count: model.pageCount)
        let destination = CGFloat(next.slot(for: target))
        if still || from == destination {
            reset()
            model.go(to: target)
            return
        }
        // Carry momentum through repeated wheel/key presses, but never through a reversal.
        let remaining = destination - from
        let carry = glide?.speed(at: now) ?? 0
        let speed = velocity ?? (carry * remaining > 0 ? carry : 0)
        let curve = PageGlide(from: from, to: destination, velocity: speed, start: now)
        glide = curve
        withAnimation(curve.animation, completionCriteria: .removed) {
            if lane != next { lane = next }
            offset.position = destination
            model.go(to: target)
        } completion: { [weak self] in
            // A second gesture may already own the strip. Only rebase a settled jump.
            Task { @MainActor in
                guard let self, self.glide == curve, self.lane != PageLane() else { return }
                self.reset()
            }
        }
    }
}

private struct PageTranslation: ViewModifier {
    @ObservedObject var offset: PageController.Offset
    let page: Int
    let width: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.modifier(StripDisplacement(position: offset.position ?? CGFloat(page), width: width,
                                           softenEdges: !opaque && contrast != .increased))
    }
}

// Interpolate only the strip. Page placement and shortcut ownership must change
// immediately, without inheriting the strip's animation on each icon.
private struct StripDisplacement: ViewModifier, Animatable {
    var position: CGFloat
    let width: CGFloat
    let softenEdges: Bool
    nonisolated var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    func body(content: Content) -> some View {
        // One narrow feather at the viewport, never a blur or a mask per icon.
        // At rest even the longest app names retain their full contrast.
        let travel = min(1, abs(position - position.rounded()) / 0.10)
        let edge = Color.black.opacity(1 - travel * travel * (3 - 2 * travel))
        let band = min(0.045, 42 / max(1, width))
        content.offset(x: -position * width)
            .mask {
                if softenEdges && travel > 0 {
                    LinearGradient(stops: [.init(color: edge, location: 0), .init(color: .black, location: band),
                                           .init(color: .black, location: 1 - band), .init(color: edge, location: 1)],
                                   startPoint: .leading, endPoint: .trailing)
                } else { Rectangle() }
            }
            .transaction { $0.animation = nil }
    }
}

private struct PageStrip<Content: View>: View {
    let model: LauncherModel
    let width: CGFloat
    let paging: PageController
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.isEnabled) private var enabled
    @GestureState private var dragging = false

    var body: some View {
        let settings = Context(columns: model.columns, section: model.section,
                               category: model.category, initial: model.initial,
                               query: model.query, filtered: model.systemOnly, enabled: enabled,
                               width: width, still: still)
        content
            .modifier(PageTranslation(offset: paging.offset, page: model.page, width: width))
            .clipped()
            .contentShape(Rectangle())
            .background {
                if enabled && model.pageCount > 1 {
                    LauncherScrollInput(onChange: respond).id(settings).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .onChange(of: settings) { paging.reset() }
            .onDisappear { paging.reset() }
            .onChange(of: dragging) { if !dragging { respond(.cancel) } }
            .simultaneousGesture(DragGesture(minimumDistance: 10)
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { value in
                    paging.mouse.record(value.translation.width, at: value.time.timeIntervalSinceReferenceDate)
                    respond(.track(value.translation.width))
                }
                .onEnded { value in
                    let time = value.time.timeIntervalSinceReferenceDate
                    paging.mouse.record(value.translation.width, at: time)
                    respond(.release(value.translation.width, speed: paging.mouse.at(time)))
                },
                including: enabled && model.pageCount > 1 ? .all : .subviews)
    }

    private func respond(_ change: PageScroll.Change) {
        paging.respond(change, model: model, width: width, still: still)
    }

    private struct Context: Hashable {
        let columns: Int
        let section: LauncherSection
        let category: LauncherCategory?
        let initial: String?
        let query: String
        let filtered, enabled: Bool
        let width: CGFloat
        let still: Bool
    }
}

struct AppIcon: View {
    @ObservedObject var thumbnail: LauncherThumbnail
    let size: CGFloat

    var body: some View {
        Group {
            if let image = thumbnail.image {
                Image(decorative: image, scale: 2).resizable().scaledToFit()
            } else {
                Image(systemName: "app").resizable().scaledToFit().padding(size * 0.12).foregroundStyle(.tertiary)
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}
