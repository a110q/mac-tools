import AppKit
import UniformTypeIdentifiers
import QuartzCore

final class FlippedDocument: NSView { override var isFlipped: Bool { true } }
final class RouteSwitch: NSSwitch { var routeID = UUID() }
final class RouteButton: MotionButton { var routeID = UUID() }
enum Page: Int { case routes, diagnostics, history }

@MainActor final class RouteController: NSObject, NSTextFieldDelegate {
    let runner: CommandRunning
    let store: BookStore
    var book = RouteBook()
    var storageError: String?
    var snapshots: [UUID: Snapshot] = [:]
    var routeErrors: [UUID: String] = [:]
    let root = WindowSurface(frame: NSRect(x: 0, y: 0, width: 800, height: 660))
    let body = NSView()
    var content = NSStackView()
    let tabs = NSSegmentedControl(labels: ["我的路线", "网络检查", "操作记录"], trackingMode: .selectOne, target: nil, action: nil)
    private var displayedPage: Page?
    var routeRows: [UUID: NSStackView] = [:]
    private weak var routeList: NSScrollView?
    weak var diagnosticResult: NSScrollView?
    var controls: [NSControl] = []
    var page = Page.routes
    var busy = false
    var notice = NSTextField(wrappingLabelWithString: "")
    var spinner = NSProgressIndicator()
    var selectedRouteID: UUID?
    var domainField = NSTextField()
    var diagnosticSummary = "选择一项检查，结果会显示在这里。"
    var diagnosticOutput = "检查只读取网络信息，不会修改你的网络配置。"
    var editorPanel: NSPanel?
    var editingOriginal: SavedRoute?
    var editorName = NSTextField()
    var editorDestination = NSTextField()
    var editorGateway = NSTextField()
    var editorWarning = NSTextField(wrappingLabelWithString: "")
    var editorScope = NSSegmentedControl()
    var editorTargetHelp = NSTextField(wrappingLabelWithString: "")
    var editorGatewayChoice = NSPopUpButton()
    var editorGatewayHelp = NSTextField(wrappingLabelWithString: "")
    var editorGatewayRefresh = NSButton()
    var gatewayOptions: [GatewayOption] = []
    var gatewayRequest: UUID?
    var editorActive = false
    var editorPlatform = NSSegmentedControl()
    var editorAddCommand = NSTextField(labelWithString: "")
    var editorRemoveCommand = NSTextField(labelWithString: "")
    var editorCommandHelp = NSTextField(wrappingLabelWithString: "")
    var editorCopyAdd = NSButton()
    var editorCopyRemove = NSButton()
    var editorCommands: RouteCommands?
    var editorLifetime = NSSegmentedControl()
    var editorMacService = NSTextField()
    var editorLinuxConnection = NSTextField()
    var editorReadConfiguration = NSButton()
    var editorMacGroup = NSStackView()
    var editorLinuxGroup = NSStackView()
    var editorScroll = NSScrollView()
    var editorSuggestedService: String?
    var editorSnapshot: MacRouteSnapshot?
    var editorSnapshotRequest: UUID?
    var diagnosticAddress = NSTextField()
    var diagnosticAddresses: [UUID: String] = [:]
    let service: RouteService
    let clipboard: NSPasteboard

    init(directory: URL, runner: CommandRunning = SystemRunner(), clipboard: NSPasteboard = .general) {
        self.runner = runner
        self.clipboard = clipboard
        store = BookStore(directory: directory)
        service = RouteService(runner: runner) { command in
            let result = try runner.run("/usr/bin/osascript", ["-e", "do shell script \"\(command)\" with administrator privileges"], timeout: 180)
            if result.status != 0 && result.output.contains("-128") { throw AppError("你取消了系统授权。请刷新确认当前状态。") }
            return result
        }
        super.init()
        tabs.target = self; tabs.action = #selector(navigate); tabs.selectedSegment = 0
        tabs.segmentStyle = .capsule; tabs.controlSize = .large
        tabs.setAccessibilityLabel("路由助手页面")
        for (i, icon) in ["list.bullet", "waveform.path.ecg", "clock.arrow.circlepath"].enumerated() {
            tabs.setImage(NSImage(systemSymbolName: icon, accessibilityDescription: nil), forSegment: i)
            tabs.setWidth(112, forSegment: i)
        }
        let bar = hstack([symbol("arrow.triangle.branch", size: 22), label("路由助手", 20, .semibold), spacer(), tabs])
        for view in [bar, body] { view.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(view) }
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            bar.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            body.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 16),
            body.leadingAnchor.constraint(equalTo: bar.leadingAnchor), body.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14)
        ])
    }

    @objc func navigate(_ sender: NSSegmentedControl) {
        guard !busy, let destination = Page(rawValue: sender.selectedSegment), page != destination else { return }
        page = destination
        render()
    }

    func reloadBook(manual: Bool = false) {
        guard !busy, editorPanel == nil else { return }
        do {
            book = try store.load()
            storageError = nil
        } catch {
            storageError = error.localizedDescription
            book = RouteBook()
        }
        if !book.routes.contains(where: { $0.id == selectedRouteID }) { selectedRouteID = book.routes.first?.id }
        snapshots.removeAll(); routeErrors.removeAll()
        render()
        if !book.routes.isEmpty { refreshRoutes(savedID: nil, manual: manual) }
    }
    func label(_ text: String, _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular, secondary: Bool = false) -> NSTextField {
        let v = NSTextField(labelWithString: text); v.font = .systemFont(ofSize: size, weight: weight)
        v.textColor = secondary ? GlassTheme.supportingTextColor : .labelColor
        return v
    }
    func wrap(_ text: String, _ size: CGFloat = 12, secondary: Bool = true) -> NSTextField {
        let v = NSTextField(wrappingLabelWithString: text); v.font = .systemFont(ofSize: size); v.textColor = secondary ? GlassTheme.supportingTextColor : .labelColor
        return v
    }
    func hstack(_ views: [NSView], spacing: CGFloat = 10) -> NSStackView {
        let s = NSStackView(views: views); s.orientation = .horizontal; s.alignment = .centerY; s.distribution = .fill; s.spacing = spacing; return s
    }
    func vstack(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let s = NSStackView(views: views); s.orientation = .vertical; s.alignment = .leading; s.spacing = spacing; return s
    }
    func spacer() -> NSView { let s = NSView(); s.setContentHuggingPriority(.defaultLow, for: .horizontal); return s }
    func line() -> NSBox { let l = NSBox(); l.boxType = .separator; return l }
    func symbol(_ name: String, size: CGFloat = 18) -> NSImageView {
        let v = NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage())
        v.contentTintColor = .controlAccentColor; v.widthAnchor.constraint(equalToConstant: size).isActive = true; v.heightAnchor.constraint(equalToConstant: size).isActive = true; return v
    }
    func button(_ title: String, symbol: String? = nil, action: Selector, primary: Bool = false) -> NSButton {
        let b = MotionButton(title: title, target: self, action: action); GlassTheme.style(b, primary: primary); b.controlSize = .large
        b.font = .systemFont(ofSize: 13, weight: primary ? .medium : .regular)
        if let symbol = symbol { b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil); b.imagePosition = .imageLeading }
        b.isEnabled = !busy; controls.append(b); return b
    }
    func render() {
        let previous = displayedPage
        let y = routeList?.contentView.bounds.minY ?? 0
        displayedPage = page; routeRows.removeAll()
        controls = []; body.subviews.forEach { $0.removeFromSuperview() }
        content = vstack([], spacing: 12); content.translatesAutoresizingMaskIntoConstraints = false; body.addSubview(content)
        NSLayoutConstraint.activate([content.leadingAnchor.constraint(equalTo: body.leadingAnchor), content.trailingAnchor.constraint(equalTo: body.trailingAnchor), content.topAnchor.constraint(equalTo: body.topAnchor), content.bottomAnchor.constraint(equalTo: body.bottomAnchor)])
        if let storageError {
            add(hstack([symbol("exclamationmark.triangle"), wrap(storageError, 13, secondary: false), spacer(), button("重新读取", action: #selector(refreshAll))]))
            add(spacer())
            return
        }
        switch page { case .routes: renderRoutes(); case .diagnostics: renderDiagnostics(); case .history: renderHistory() }
        notice = wrap(busy ? "正在处理，请稍等…" : (page == .routes ? "开关仅改变临时路线，关闭后保留记录。" : ""), 12)
        spinner = NSProgressIndicator(); spinner.style = .spinning; spinner.controlSize = .small; spinner.isDisplayedWhenStopped = false
        if busy { spinner.startAnimation(nil) }
        add(hstack([notice, spacer(), spinner]))
        if let previous, previous != page {
            Motion.reveal(content, offset: previous.rawValue < page.rawValue ? -18 : 18)
        } else if let list = routeList, y > 0 {
            root.layoutSubtreeIfNeeded()
            list.contentView.scroll(to: NSPoint(x: 0, y: y)); list.reflectScrolledClipView(list.contentView)
        }
    }
    func focusRoute(_ id: UUID, reverse: Bool = false) {
        guard let row = routeRows[id] else { return }
        root.layoutSubtreeIfNeeded(); row.scrollToVisible(row.bounds)
        Motion.trace(row, reverse: reverse)
    }
    func feedback(_ message: String, warning: Bool = false) {
        notice.stringValue = message
        root.layoutSubtreeIfNeeded()
        Motion.reveal(notice, offset: -5)
        Motion.pulse(notice, color: warning ? .systemOrange : .controlAccentColor, radius: 6)
    }
    func add(_ view: NSView) { content.addArrangedSubview(view); view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true }
    func plate(_ view: NSView, kind: GlassPlate.Kind = .content, padding: CGFloat = 18) -> GlassPlate {
        let surface = GlassPlate(kind: kind, radius: kind == .footer ? 18 : 20)
        view.translatesAutoresizingMaskIntoConstraints = false; surface.body.addSubview(view)
        NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: surface.body.leadingAnchor, constant: padding), view.trailingAnchor.constraint(equalTo: surface.body.trailingAnchor, constant: -padding), view.topAnchor.constraint(equalTo: surface.body.topAnchor, constant: padding), view.bottomAnchor.constraint(equalTo: surface.body.bottomAnchor, constant: -padding)])
        return surface
    }
    func scroll(_ document: NSView) -> NSScrollView {
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay; scroll.drawsBackground = false
        let wrapper = FlippedDocument(); wrapper.translatesAutoresizingMaskIntoConstraints = false
        document.translatesAutoresizingMaskIntoConstraints = false; wrapper.addSubview(document); scroll.documentView = wrapper
        NSLayoutConstraint.activate([
            wrapper.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), wrapper.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor), wrapper.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), wrapper.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            document.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor), document.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor), document.topAnchor.constraint(equalTo: wrapper.topAnchor), document.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor)
        ])
        return scroll
    }
    func renderRoutes() {
        let known = snapshots.count + routeErrors.count
        let enabled = book.routes.filter { snapshots[$0.id]?.isConfigured($0.profile) == true }.count
        let countText = "\(book.routes.count) 条路线" + (known < book.routes.count ? " · 正在读取状态" : " · \(enabled) 条已开启")
        add(hstack([label(countText, 13, .medium), spacer(), button("刷新状态", symbol: "arrow.clockwise", action: #selector(refreshAll)), button("添加路线", action: #selector(addRoute), primary: true)]))
        if book.routes.isEmpty {
            let empty = vstack([symbol("arrow.triangle.branch", size: 40), label("还没有保存的路线", 19, .semibold), wrap("支持单个 IPv4 地址或网段，保存后不会自动开启。", 13)], spacing: 12)
            empty.alignment = .centerX
            let holder = NSView(); empty.translatesAutoresizingMaskIntoConstraints = false; holder.addSubview(empty)
            NSLayoutConstraint.activate([empty.centerXAnchor.constraint(equalTo: holder.centerXAnchor), empty.centerYAnchor.constraint(equalTo: holder.centerYAnchor), empty.widthAnchor.constraint(lessThanOrEqualTo: holder.widthAnchor, constant: -20)])
            add(plate(holder))
        } else {
            let headings = hstack([label("路线名称", 11, secondary: true), label("目标 IP / 网段", 11, secondary: true), label("通过哪个网关", 11, secondary: true), label("当前状态", 11, secondary: true), label("开关", 11, secondary: true), label("", 11)], spacing: 12)
            constrainColumns(headings)
            let rows = vstack([], spacing: 0)
            for route in book.routes {
                let name = label(route.name, 14, .semibold); name.lineBreakMode = .byTruncatingTail; name.maximumNumberOfLines = 1; name.toolTip = route.name
                name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                let ip = label(route.destination, 12); ip.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
                let targetInfo = vstack([ip, label(route.profile.target.isNetwork ? "整个网段 · \(route.profile.target.count) 个地址" : "单个 IP", 10, secondary: true)], spacing: 4)
                let gateway = label(route.gateway, 12); gateway.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
                let snap = snapshots[route.id]
                let state: String
                if let error = routeErrors[route.id] { state = "查询失败"; name.toolTip = route.name + "\n" + error }
                else if let snap = snap {
                    if snap.isConfigured(route.profile) { state = route.profile.target.isNetwork || snap.selectedGateway == route.gateway ? "已开启" : "已添加·检查" }
                    else if !snap.blockingEntries.isEmpty { state = "存在冲突" }
                    else { state = "已关闭" }
                } else { state = "读取中…" }
                let status = label(state, 12, .medium)
                let toggle = RouteSwitch(); toggle.routeID = route.id; toggle.target = self; toggle.action = #selector(toggleRoute(_:)); toggle.state = snap?.isConfigured(route.profile) == true ? .on : .off
                toggle.isEnabled = !busy && snap != nil && (snap!.blockingEntries.isEmpty || snap!.isConfigured(route.profile)); toggle.setAccessibilityLabel("开启或关闭“\(route.name)”"); toggle.toolTip = "关闭后仍保留在列表，可以再次开启。"; controls.append(toggle)
                let edit = RouteButton(title: "更多", target: self, action: #selector(routeMenu(_:))); edit.routeID = route.id; GlassTheme.style(edit); edit.isEnabled = !busy; edit.setAccessibilityLabel("\(route.name)的更多操作"); controls.append(edit)
                let row = hstack([name, targetInfo, gateway, status, toggle, edit], spacing: 12); constrainColumns(row); row.heightAnchor.constraint(equalToConstant: 74).isActive = true
                Hover.attach(row, radius: 12, row: true); Hover.attach(toggle); routeRows[route.id] = row
                rows.addArrangedSubview(row); row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
                let divider = line(); rows.addArrangedSubview(divider); divider.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
            }
            let table = vstack([headings, rows], spacing: 14)
            for part in [headings, rows] { part.widthAnchor.constraint(equalTo: table.widthAnchor).isActive = true }
            let list = scroll(table); routeList = list; add(plate(list, padding: 12))
        }
    }
    func constrainColumns(_ stack: NSStackView) {
        let views = stack.arrangedSubviews
        guard views.count == 6 else { return }
        stack.spacing = 8
        views[0].setContentHuggingPriority(.defaultLow, for: .horizontal)
        for (i, width) in [(1, 140.0), (2, 114.0), (3, 76.0), (4, 43.0), (5, 60.0)] { views[i].widthAnchor.constraint(equalToConstant: width).isActive = true }
    }
    func setBusy(_ value: Bool, _ message: String = "") {
        busy = value; controls.forEach { $0.isEnabled = !value }; tabs.isEnabled = !value
        notice.stringValue = message
        if value { spinner.startAnimation(nil); Motion.reveal(notice, offset: -5) } else { spinner.stopAnimation(nil) }
    }
    private func checkCurrentBook() throws {
        guard storageError == nil else { throw AppError("原配置无法读取，未覆盖文件。请检查配置。") }
        guard try store.load() == book else { throw AppError("路线簿已在其他窗口中更改。请刷新状态后重试。") }
    }
    func commit(_ candidate: RouteBook) throws {
        try checkCurrentBook()
        try store.save(candidate)
        book = candidate // BookStore.save already verifies the persisted value.
    }
    func log(_ title: String, success: Bool, output: String) {
        var next = book; next.history.append(HistoryItem(date: Date(), title: title, success: success, output: String(output.prefix(24000)))); next.history = Array(next.history.suffix(100))
        do { try commit(next) } catch {
            storageError = "\(title)\(success ? "已完成" : "未完成")，但操作记录未能保存。\n\(error.localizedDescription)"
        }
    }
    func error(_ message: String, title: String) {
        setBusy(false); log(title, success: false, output: message); render(); feedback("\(title)未完成：\(message.components(separatedBy: .newlines).first ?? message)", warning: true)
        guard let window = root.window else { return }
        let alert = NSAlert(); alert.messageText = title + "未完成"; alert.informativeText = message; alert.alertStyle = .warning; alert.addButton(withTitle: "知道了"); alert.beginSheetModal(for: window)
    }
    @objc func refreshAll(_ sender: Any?) { reloadBook(manual: true) }
    func refreshRoutes(savedID: UUID?, manual: Bool) {
        guard !busy else { return }; setBusy(true, "正在读取每条路线的实际状态…")
        let routes = book.routes
        DispatchQueue.global(qos: .userInitiated).async { [self, service] in
            var results: [UUID: Snapshot] = [:]; var errors: [UUID: String] = [:]
            for route in routes { do { results[route.id] = try service.inspect(route.profile) } catch { errors[route.id] = error.localizedDescription } }
            DispatchQueue.main.async { [self] in
                snapshots = results; routeErrors = errors; setBusy(false); render()
                if page == .routes {
                    feedback(errors.isEmpty ? "已读取系统路线。开关仅临时生效，重启后需重新确认。" : "部分路线未能读取，请查看路线详情。", warning: !errors.isEmpty)
                }
                if let savedID {
                    if errors[savedID] == nil { focusRoute(savedID) }
                    else if let row = routeRows[savedID] {
                        root.layoutSubtreeIfNeeded(); row.scrollToVisible(row.bounds); Motion.pulse(row, color: .systemOrange)
                    }
                }
                else if manual {
                    root.layoutSubtreeIfNeeded()
                    for route in routes {
                        guard let row = routeRows[route.id], !row.visibleRect.isEmpty else { continue }
                        if errors[route.id] == nil { Motion.trace(row) }
                        else { Motion.pulse(row, color: .systemOrange) }
                    }
                }
            }
        }
    }
    @objc func toggleRoute(_ sender: RouteSwitch) {
        guard !busy, let route = book.routes.first(where: { $0.id == sender.routeID }), let previous = snapshots[route.id] else { return }
        let wasEnabled = previous.isConfigured(route.profile); sender.state = wasEnabled ? .on : .off
        do { try checkCurrentBook() } catch {
            storageError = "未切换路线。\(error.localizedDescription)"
            render()
            return
        }
        Motion.pulse(sender, radius: 16, duration: 0.42, sweep: true)
        setBusy(true, "正在\(wasEnabled ? "关闭" : "开启")“\(route.name)”；请在系统窗口中授权…")
        DispatchQueue.global(qos: .userInitiated).async { [self, service] in
            do {
                let (text, after) = try service.perform(wasEnabled ? .delete : .add, route.profile)
                DispatchQueue.main.async { [self] in
                    snapshots[route.id] = after; setBusy(false)
                    log("\(wasEnabled ? "关闭" : "开启") · \(route.name)", success: true, output: text)
                    render(); focusRoute(route.id, reverse: wasEnabled)
                    feedback(wasEnabled ? "“\(route.name)”已关闭，仍保留在列表中，下次直接打开开关即可。" : "“\(route.name)”已开启，已重新读取系统路线确认。")
                }
            } catch {
                let after = try? service.inspect(route.profile)
                DispatchQueue.main.async { [self] in
                    if let after = after { snapshots[route.id] = after } else { snapshots[route.id] = nil; routeErrors[route.id] = "操作后无法读取状态，请刷新。" }
                    self.error(error.localizedDescription, title: wasEnabled ? "关闭路线" : "开启路线")
                }
            }
        }
    }
}
