import AppKit
import UniformTypeIdentifiers

extension RouteController {
    @objc func addRoute(_ sender: Any?) { editRoute(nil) }
    func editRoute(_ existing: SavedRoute?) {
        guard !busy, editorPanel == nil, let window = root.window else { return }
        let isActive = existing.map { snapshots[$0.id]?.isConfigured($0.profile) == true } ?? false
        if let existing = existing, snapshots[existing.id] == nil { error("请先刷新状态，再编辑这条路线。", title: "编辑路线"); return }
        if let existing = existing, snapshots[existing.id]?.blockingEntries.isEmpty == false && !isActive { error("这条路线存在其他配置，请先核对。", title: "编辑路线"); return }
        editingOriginal = existing; editorActive = isActive; gatewayOptions = []; editorSnapshot = nil; editorSnapshotRequest = nil; editorSuggestedService = nil
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: min(660, window.frame.width - 40), height: min(720, window.contentLayoutRect.height - 72)), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        panel.minSize = NSSize(width: 600, height: 460)
        panel.titlebarAppearsTransparent = true
        panel.title = existing == nil ? "添加路线" : "编辑路线"; panel.isReleasedWhenClosed = false; editorPanel = panel
        let root = WindowSurface(); root.wantsLayer = true; panel.contentView = root
        editorName = NSTextField(string: existing?.name ?? "")
        editorDestination = NSTextField(string: existing?.destination ?? "")
        editorGateway = NSTextField(string: existing?.gateway ?? "")
        editorName.placeholderString = "例如：公司服务器、公司内网"
        editorGateway.placeholderString = "选择上方网关，或手动填写，例如 192.168.1.1"
        editorName.setAccessibilityLabel("路线名称"); editorDestination.setAccessibilityLabel("目标 IP 或网段"); editorGateway.setAccessibilityLabel("网关 IP 地址")
        for field in [editorName, editorDestination, editorGateway] { field.controlSize = .large; field.bezelStyle = .roundedBezel; field.heightAnchor.constraint(equalToConstant: 32).isActive = true }
        editorDestination.delegate = self; editorGateway.delegate = self
        editorScope = NSSegmentedControl(labels: ["单个 IP", "整个网段"], trackingMode: .selectOne, target: self, action: #selector(scopeChanged))
        editorScope.selectedSegment = existing?.profile.target.isNetwork == true ? 1 : 0
        editorScope.segmentStyle = .capsule
        editorScope.setAccessibilityLabel("访问范围"); editorScope.isEnabled = !isActive
        editorDestination.isEnabled = !isActive; editorGateway.isEnabled = !isActive
        editorTargetHelp = wrap("", 11); editorTargetHelp.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        editorGatewayChoice = NSPopUpButton(); editorGatewayChoice.controlSize = .large; editorGatewayChoice.target = self; editorGatewayChoice.action = #selector(gatewayChanged)
        editorGatewayChoice.setAccessibilityLabel("选择网关")
        editorGatewayChoice.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        editorGatewayRefresh = MotionButton(title: "重新检测", target: self, action: #selector(refreshGateways)); GlassTheme.style(editorGatewayRefresh); editorGatewayRefresh.controlSize = .large
        editorGatewayHelp = wrap("正在读取本机网关…", 11); editorGatewayHelp.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        editorWarning = wrap("", 11, secondary: false); editorWarning.isHidden = true
        let title = label(existing == nil ? "添加一条路线" : "编辑这条路线", 21, .semibold)
        let introduction = wrap(isActive ? "这条路线正在使用中。现在可以改名字；要改范围或网关，请先关闭它。" : "起个名字，选择访问范围和网关。保存后，由你决定何时开启。", 12)
        let nameGroup = vstack([label("给它起个名字", 12, .medium), editorName, wrap("例如“公司内网”，方便以后在列表里找到。", 11)], spacing: 6)
        let targetGroup = vstack([hstack([label("要访问什么？", 12, .medium), spacer(), editorScope]), editorDestination, editorTargetHelp], spacing: 6)
        let gatewayRow = hstack([editorGatewayChoice, editorGatewayRefresh], spacing: 10)
        editorGatewayChoice.setContentHuggingPriority(.defaultLow, for: .horizontal)
        editorGatewayRefresh.setContentCompressionResistancePriority(.required, for: .horizontal)
        let gatewayGroup = vstack([label("通过哪个网关？", 12, .medium), gatewayRow, editorGateway, editorGatewayHelp], spacing: 6)
        for group in [nameGroup, targetGroup, gatewayGroup] {
            for item in group.arrangedSubviews { item.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true }
        }
        editorPlatform = NSSegmentedControl(labels: CommandPlatform.allCases.map { $0.name }, trackingMode: .selectOne, target: self, action: #selector(commandPlatformChanged))
        editorPlatform.selectedSegment = 0; editorPlatform.setAccessibilityLabel("命令适用系统")
        editorPlatform.segmentStyle = .capsule
        editorCopyAdd = MotionButton(title: "复制添加命令", target: self, action: #selector(copyEditorCommand))
        editorCopyRemove = MotionButton(title: "复制删除命令", target: self, action: #selector(copyEditorCommand))
        editorCopyAdd.tag = 0; editorCopyRemove.tag = 1
        for button in [editorCopyAdd, editorCopyRemove] { GlassTheme.style(button); button.controlSize = .small }
        editorAddCommand = wrap("", 11, secondary: false); editorRemoveCommand = wrap("", 11, secondary: false)
        for field in [editorAddCommand, editorRemoveCommand] {
            field.font = .monospacedSystemFont(ofSize: 11, weight: .regular); field.isSelectable = true
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 16).isActive = true
        }
        editorAddCommand.setAccessibilityLabel("开启命令"); editorRemoveCommand.setAccessibilityLabel("关闭命令")
        editorCommandHelp = wrap("", 11); editorCommandHelp.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
        editorLifetime = NSSegmentedControl(labels: ["临时生效", "重启后保留"], trackingMode: .selectOne, target: self, action: #selector(commandPlatformChanged))
        editorLifetime.selectedSegment = 0; editorLifetime.setAccessibilityLabel("命令生效时间")
        editorLifetime.segmentStyle = .capsule
        editorMacService = NSTextField(string: ""); editorMacService.placeholderString = "Mac 网络服务名，例如 Wi-Fi"
        editorLinuxConnection = NSTextField(string: ""); editorLinuxConnection.placeholderString = "Linux 连接名称，例如 Wired connection 1"
        for field in [editorMacService, editorLinuxConnection] { field.delegate = self; field.controlSize = .large; field.bezelStyle = .roundedBezel; field.heightAnchor.constraint(equalToConstant: 32).isActive = true }
        editorMacService.setAccessibilityLabel("Mac 网络服务名"); editorLinuxConnection.setAccessibilityLabel("NetworkManager 连接名称")
        editorReadConfiguration = MotionButton(title: "读取配置", target: self, action: #selector(readMacConfiguration)); GlassTheme.style(editorReadConfiguration)
        editorMacService.setContentHuggingPriority(.defaultLow, for: .horizontal)
        editorReadConfiguration.setContentCompressionResistancePriority(.required, for: .horizontal)
        editorMacGroup = vstack([label("保存到 Mac 的哪项网络服务？", 12, .medium), hstack([editorMacService, editorReadConfiguration]), wrap("先读取这项服务的已有路线，再生成保留其他路线的命令。这里只读取，不修改网络。服务名可在系统网络设置中查看。", 11)], spacing: 6)
        editorLinuxGroup = vstack([label("NetworkManager 连接名称", 12, .medium), editorLinuxConnection, wrap("仅适用于使用 NetworkManager 的 Linux。用 nmcli connection show 查看连接名称；填写连接名称，不是网卡编号。使用 Netplan 或 systemd-networkd 的电脑请按其配置方式操作。", 11)], spacing: 6)
        for group in [editorMacGroup, editorLinuxGroup] { for item in group.arrangedSubviews { item.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true } }
        let commandGroup = vstack([
            hstack([label("命令预览", 14, .semibold), spacer(), editorPlatform]),
            hstack([label("生效时间", 12), spacer(), editorLifetime]),
            editorMacGroup, editorLinuxGroup,
            hstack([label("添加路线", 12, .medium), spacer(), editorCopyAdd]), editorAddCommand,
            hstack([label("删除路线", 12, .medium), spacer(), editorCopyRemove]), editorRemoveCommand,
            editorCommandHelp
        ], spacing: 10)
        for item in commandGroup.arrangedSubviews { item.widthAnchor.constraint(equalTo: commandGroup.widthAnchor).isActive = true }
        let fields = vstack([nameGroup, targetGroup, gatewayGroup], spacing: 18)
        for group in fields.arrangedSubviews { group.widthAnchor.constraint(equalTo: fields.widthAnchor).isActive = true }
        let form = vstack([title, introduction, plate(fields, kind: .editor, padding: 16), plate(commandGroup, kind: .editor, padding: 16)], spacing: 16)
        for v in form.arrangedSubviews { v.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true }
        editorScroll = NSScrollView(); editorScroll.hasVerticalScroller = true; editorScroll.drawsBackground = false; editorScroll.autohidesScrollers = false
        let document = FlippedDocument(); editorScroll.documentView = document
        form.translatesAutoresizingMaskIntoConstraints = false; document.addSubview(form)
        document.translatesAutoresizingMaskIntoConstraints = false; editorScroll.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(editorScroll)
        let cancel = MotionButton(title: "取消", target: self, action: #selector(cancelEditor)); GlassTheme.style(cancel); cancel.controlSize = .large; cancel.keyEquivalent = "\u{1b}"
        let save = MotionButton(title: "保存到列表", target: self, action: #selector(saveEditor)); GlassTheme.style(save, primary: true); save.controlSize = .large; save.keyEquivalent = "\r"
        let footerContent = vstack([editorWarning, hstack([wrap("保存只记住填写内容；列表开关是临时生效。", 11), spacer(), cancel, save])], spacing: 12)
        for v in footerContent.arrangedSubviews { v.widthAnchor.constraint(equalTo: footerContent.widthAnchor).isActive = true }
        let footer = plate(footerContent, kind: .footer, padding: 14)
        footer.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(footer)
        NSLayoutConstraint.activate([
            editorScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor), editorScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor), editorScroll.topAnchor.constraint(equalTo: root.topAnchor), editorScroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -12),
            document.widthAnchor.constraint(equalTo: editorScroll.contentView.widthAnchor),
            form.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 28), form.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -28), form.topAnchor.constraint(equalTo: document.topAnchor, constant: 24), form.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -16),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14), footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14), footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12)
        ])
        editorName.nextKeyView = editorScope; editorScope.nextKeyView = editorDestination; editorDestination.nextKeyView = editorGatewayChoice; editorGatewayChoice.nextKeyView = editorGatewayRefresh; editorGatewayRefresh.nextKeyView = editorGateway; editorGateway.nextKeyView = editorPlatform; editorPlatform.nextKeyView = editorLifetime; editorLifetime.nextKeyView = editorMacService; editorMacService.nextKeyView = editorReadConfiguration; editorReadConfiguration.nextKeyView = editorLinuxConnection; editorLinuxConnection.nextKeyView = editorCopyAdd; editorCopyAdd.nextKeyView = editorCopyRemove; editorCopyRemove.nextKeyView = save
        for control in [editorScope, editorGatewayChoice, editorPlatform, editorLifetime] as [NSControl] { Hover.attach(control) }
        for field in [editorName, editorDestination, editorGateway, editorLinuxConnection, editorMacService] {
            field.delegate = self; Hover.attach(field, radius: 9)
        }
        updateScopeHelp(); populateGateways(preferred: existing?.gateway, keepManual: false)
        window.beginSheet(panel); panel.makeFirstResponder(editorName); refreshGateways(nil)
        Motion.reveal(form, offset: -13); Motion.reveal(footer, offset: -8)
    }
    @objc func scopeChanged(_ sender: Any?) {
        editorWarning.stringValue = ""; editorWarning.isHidden = true; updateScopeHelp()
        Motion.pulse(editorScope, radius: 16); Motion.reveal(editorTargetHelp, offset: 8, horizontal: true)
        revealCommands()
    }
    func controlTextDidBeginEditing(_ obj: Notification) {
        if let field = obj.object as? NSTextField { Motion.pulse(field, radius: 9, strength: 0.09, sweep: true) }
    }
    func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSTextField === editorDestination { updateScopeHelp() }
        if obj.object as? NSTextField === editorGateway || obj.object as? NSTextField === editorLinuxConnection { updateCommandPreview() }
        if obj.object as? NSTextField === editorMacService { editorSnapshot = nil; editorSnapshotRequest = nil; editorReadConfiguration.isEnabled = true; updateCommandPreview() }
        if obj.object as? NSTextField === diagnosticAddress, let id = selectedRouteID { diagnosticAddresses[id] = diagnosticAddress.stringValue }
    }
    func updateScopeHelp() {
        let network = editorScope.selectedSegment == 1
        editorDestination.placeholderString = network ? "例如：216.36.0.0/16" : "例如：216.36.123.214"
        let value = editorDestination.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let suggestion = IPv4Target.wildcardNetwork(value) {
            editorTargetHelp.stringValue = "想表示 \(value)？请选择“整个网段”，填写 \(suggestion)。不直接填写 *。"
        } else if let target = try? IPv4Target(value), target.isNetwork == network {
            editorTargetHelp.stringValue = target.explanation
        } else {
            editorTargetHelp.stringValue = network
                ? "示例：216.36.0.0/16 表示 216.36.*.*；192.168.10.0/24 表示 192.168.10.*。请填写斜杠写法，不填 *。"
                : "一台服务器填完整 IP，例如 216.36.123.214。若要 216.36.*.*，选“整个网段”，填 216.36.0.0/16。"
        }
        updateCommandPreview()
    }
    @objc func commandPlatformChanged(_ sender: Any?) {
        suggestMacService(); updateCommandPreview()
        if let choice = sender as? NSSegmentedControl { Motion.pulse(choice, radius: 16) }
        for group in [editorMacGroup, editorLinuxGroup] where !group.isHidden { Motion.reveal(group, offset: -9) }
        revealCommands()
    }
    func revealCommands() {
        for label in [editorAddCommand, editorRemoveCommand, editorCommandHelp] { Motion.reveal(label, offset: 9, horizontal: true) }
    }
    func suggestMacService() {
        let option = gatewayOptions.first(where: { $0.address == editorGateway.stringValue })
        let suggestion = option?.links.count == 1 ? option?.links[0].service : nil
        guard editorMacService.stringValue.isEmpty || editorMacService.stringValue == editorSuggestedService else { return }
        let name = suggestion ?? ""
        if editorMacService.stringValue != name {
            editorMacService.stringValue = name; editorSnapshot = nil; editorSnapshotRequest = nil; editorReadConfiguration.isEnabled = true
        }
        editorSuggestedService = suggestion
    }
    @objc func readMacConfiguration(_ sender: Any?) {
        let name = editorMacService.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 200, !name.contains(where: { $0.isNewline || $0 == "\0" }) else { editorCommandHelp.stringValue = "请填写准确的 Mac 网络服务名，再点读取配置。"; Motion.pulse(editorMacService, color: .systemOrange); return }
        let token = UUID(); editorSnapshotRequest = token; editorSnapshot = nil; editorReadConfiguration.isEnabled = false
        updateCommandPreview(); editorCommandHelp.stringValue = "正在读取“\(name)”的附加路线，不会修改网络…"
        DispatchQueue.global(qos: .userInitiated).async { [self, runner] in
            let result = Result { () throws -> MacRouteSnapshot in
                let response = try runner.run("/usr/sbin/networksetup", ["-getadditionalroutes", name], timeout: 10)
                guard response.status == 0 else { throw AppError("读取未成功，请核对网络服务名。\n" + response.output) }
                return try MacRouteSnapshot(service: name, output: response.output)
            }
            DispatchQueue.main.async { [self] in
                guard editorPanel != nil, editorSnapshotRequest == token else { return }
                editorSnapshotRequest = nil; editorReadConfiguration.isEnabled = true
                switch result {
                case .success(let snapshot): editorSnapshot = snapshot; updateCommandPreview(); revealCommands()
                case .failure(let error): updateCommandPreview(); editorCommandHelp.stringValue = error.localizedDescription; Motion.pulse(editorCommandHelp, color: .systemOrange)
                }
            }
        }
    }
    func updateCommandPreview() {
        Motion.clearPulse(editorAddCommand); Motion.clearPulse(editorRemoveCommand)
        Motion.clearPulse(editorCommandHelp)
        editorCommands = nil; editorCopyAdd.isEnabled = false; editorCopyRemove.isEnabled = false
        editorAddCommand.stringValue = "填写有效的目标和网关后显示。"; editorRemoveCommand.stringValue = "填写有效的目标和网关后显示。"
        let platform = CommandPlatform(rawValue: editorPlatform.selectedSegment) ?? .macOS
        let lifetime = RouteLifetime(rawValue: editorLifetime.selectedSegment) ?? .temporary
        editorMacGroup.isHidden = lifetime != .persistent || platform != .macOS
        editorLinuxGroup.isHidden = lifetime != .persistent || platform != .linux
        editorCommandHelp.stringValue = "仅预览和复制，不会执行。" + platform.instruction
        let destination = editorDestination.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let gateway = editorGateway.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !destination.isEmpty else { return }
        do {
            let target = try IPv4Target(destination)
            guard target.isNetwork == (editorScope.selectedSegment == 1) else {
                throw AppError(target.isNetwork ? "这是网段，请先选“整个网段”。" : "整个网段请带斜杠，例如 216.36.0.0/16。")
            }
            guard !gateway.isEmpty else { editorCommandHelp.stringValue = "请选择或手动填写网关，随后显示命令。仅预览，不会执行。"; return }
            let connection = (platform == .macOS ? editorMacService.stringValue : editorLinuxConnection.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
            let commands = try RouteCommands(profile: Profile(destination: target.canonical, gateway: gateway), platform: platform, lifetime: lifetime, connection: connection, macSnapshot: editorSnapshot)
            editorCommands = commands
            editorAddCommand.stringValue = commands.addAvailable ? commands.annotated(addition: true) : commands.add
            editorRemoveCommand.stringValue = commands.removeAvailable ? commands.annotated(addition: false) : commands.remove
            editorCopyAdd.isEnabled = commands.addAvailable; editorCopyRemove.isEnabled = commands.removeAvailable
            let effect: String
            if lifetime == .temporary { effect = "临时路线在重启后不保留。" }
            else if platform == .linux { effect = "写入连接配置，下次连接时生效；要现在生效，请另用临时添加。软件不自动断开或重连。" }
            else if platform == .macOS { effect = "已读取“\(connection)”的 \(editorSnapshot?.routes.count ?? 0) 条附加路线。命令执行前会核对配置；添加或删除后，请重新读取再生成下一条命令。" }
            else { effect = "添加后重启仍保留；删除命令同时取消已保存的记录。" }
            let instruction = platform == .linux && lifetime == .persistent ? "在 Linux 终端执行，需要 sudo 和 nmcli。" : platform.instruction
            editorCommandHelp.stringValue = instruction + effect + "仅预览和复制，不会执行。网关须在执行的电脑上可达。"
        } catch {
            editorCommandHelp.stringValue = error.localizedDescription
        }
    }
    @objc func copyEditorCommand(_ sender: NSButton) {
        // Revalidate current fields so an old preview can never be copied after an edit.
        updateCommandPreview()
        guard let commands = editorCommands, sender.tag == 0 ? commands.addAvailable : commands.removeAvailable else { return }
        let text = commands.annotated(addition: sender.tag == 0)
        clipboard.clearContents()
        if clipboard.setString(text, forType: .string), clipboard.string(forType: .string) == text {
            editorCommandHelp.stringValue = (sender.tag == 0 ? "添加命令和中文说明" : "删除命令和中文说明") + "已复制。粘贴到对应系统的终端执行；尚未执行命令。"
            Motion.pulse(sender.tag == 0 ? editorAddCommand : editorRemoveCommand, color: .systemGreen, radius: 6, duration: 0.64, sweep: true)
        } else { editorCommandHelp.stringValue = "复制未成功，请选中命令文字手动复制。"; Motion.pulse(editorCommandHelp, color: .systemOrange) }
        Motion.reveal(editorCommandHelp, offset: -5)
    }
    func populateGateways(preferred: String?, keepManual: Bool) {
        editorGatewayChoice.removeAllItems()
        editorGatewayChoice.addItem(withTitle: "请选择一个网关…"); editorGatewayChoice.lastItem?.representedObject = "choose"
        for option in gatewayOptions { editorGatewayChoice.addItem(withTitle: option.title); editorGatewayChoice.lastItem?.representedObject = option.address; editorGatewayChoice.lastItem?.toolTip = option.detail }
        editorGatewayChoice.addItem(withTitle: "手动填写网关 IP…"); editorGatewayChoice.lastItem?.representedObject = "manual"
        if !keepManual, let preferred = preferred, let index = gatewayOptions.firstIndex(where: { $0.address == preferred }) { editorGatewayChoice.selectItem(at: index + 1) }
        else if keepManual || !(preferred ?? "").isEmpty { editorGatewayChoice.selectItem(at: gatewayOptions.count + 1) }
        else { editorGatewayChoice.selectItem(at: 0) }
        editorGatewayChoice.isEnabled = !editorActive
        editorGateway.isHidden = editorGatewayChoice.selectedItem?.representedObject as? String != "manual"
        editorGateway.isEnabled = !editorActive && !editorGateway.isHidden
        suggestMacService(); updateCommandPreview()
    }
    @objc func gatewayChanged(_ sender: Any?) {
        editorWarning.stringValue = ""; editorWarning.isHidden = true
        let key = editorGatewayChoice.selectedItem?.representedObject as? String
        if let option = gatewayOptions.first(where: { $0.address == key }) { editorGateway.stringValue = option.address; editorGatewayHelp.stringValue = option.detail }
        else if key == "manual" { editorGatewayHelp.stringValue = "填写负责转发的设备 IP，通常由网络管理员提供。网关必须能从当前网络到达。" }
        else { editorGateway.stringValue = ""; editorGatewayHelp.stringValue = "网线和 Wi-Fi 各自可能有网关，并不固定为两个。请选择一个，或选择手动填写。" }
        editorGateway.isHidden = key != "manual"
        editorGateway.isEnabled = !editorActive && key == "manual"
        if editorGateway.isEnabled { editorPanel?.makeFirstResponder(editorGateway) }
        suggestMacService(); updateCommandPreview()
        Motion.pulse(editorGatewayChoice, radius: 16); Motion.reveal(editorGateway, offset: -9)
        Motion.reveal(editorGatewayHelp, offset: -5); revealCommands()
    }
    @objc func refreshGateways(_ sender: Any?) {
        let token = UUID(); gatewayRequest = token
        let manual = editorGatewayChoice.selectedItem?.representedObject as? String == "manual"
        editorGatewayRefresh.isEnabled = false; editorGatewayChoice.isEnabled = false; editorGatewayHelp.stringValue = "正在检测本机当前连接中的 IPv4 网关…"
        DispatchQueue.global(qos: .userInitiated).async { [self, runner] in
            let result = Result { try GatewayDiscovery(runner: runner).discover() }
            DispatchQueue.main.async { [self] in
                guard gatewayRequest == token, editorPanel != nil else { return }
                gatewayRequest = nil
                editorGatewayRefresh.isEnabled = true
                let address = editorGateway.stringValue
                switch result {
                case .success(let report):
                    gatewayOptions = report.options; populateGateways(preferred: address, keepManual: manual)
                    let option = gatewayOptions.first { $0.address == address }
                    editorGatewayHelp.stringValue = option?.detail ?? report.note
                    if !address.isEmpty && option == nil { editorGatewayHelp.stringValue = "原地址未在当前网关列表中。已保留为手动填写，请确认连接后使用。" }
                case .failure(let error):
                    gatewayOptions = []; populateGateways(preferred: address, keepManual: true)
                    editorGatewayHelp.stringValue = error.localizedDescription
                }
                Motion.reveal(editorGatewayHelp, offset: -5)
                Motion.pulse(editorGatewayChoice, color: gatewayOptions.isEmpty ? .systemOrange : .controlAccentColor, radius: 16)
            }
        }
    }
    @objc func cancelEditor(_ sender: Any?) { gatewayRequest = nil; editorSnapshotRequest = nil; if let panel = editorPanel { panel.sheetParent?.endSheet(panel); editorPanel = nil } }
    private func editorCandidate() throws -> SavedRoute {
        let destination = editorDestination.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = try IPv4Target(destination)
        guard target.isNetwork == (editorScope.selectedSegment == 1) else { throw AppError(editorScope.selectedSegment == 1 ? "整个网段需要带斜杠，例如 192.168.10.0/24。" : "这里是单个 IP。要填写带斜杠的网段，请先选“整个网段”。") }
        let candidate = SavedRoute(id: editingOriginal?.id ?? UUID(), name: editorName.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), destination: target.canonical, gateway: editorGateway.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        try book.validating(candidate)
        return candidate
    }
    @objc func saveEditor(_ sender: Any?) {
        guard let panel = editorPanel, !busy else { return }
        do {
            let candidate = try editorCandidate()
            if let original = editingOriginal, original.destination != candidate.destination || original.gateway != candidate.gateway {
                setBusy(true)
                editorWarning.stringValue = "正在核对原路线状态…"; editorWarning.isHidden = false
                let save = sender as? NSButton
                save?.isEnabled = false
                Task {
                    let result: Result<Void, Error>
                    do { try await service.requireInactive(original); result = .success(()) }
                    catch { result = .failure(error) }
                    setBusy(false); render()
                    guard editorPanel === panel else { return }
                    save?.isEnabled = true
                    do {
                        try result.get()
                        guard try editorCandidate() == candidate else { throw AppError("填写内容有变化，请确认后重新保存。") }
                        try persistEditor(candidate)
                    } catch { showEditorError(error) }
                }
            } else {
                try persistEditor(candidate)
            }
        } catch { showEditorError(error) }
    }
    private func persistEditor(_ candidate: SavedRoute) throws {
        var next = book
        if let index = next.routes.firstIndex(where: { $0.id == candidate.id }) { next.routes[index] = candidate } else { next.routes.append(candidate) }
        try commit(next); selectedRouteID = candidate.id
        log(editingOriginal == nil ? "添加路线" : "编辑路线", success: true, output: "已保存“\(candidate.name)”，并重新读取配置确认。\n访问 \(candidate.destination) → 网关 \(candidate.gateway)\n没有自动开启。")
        cancelEditor(nil); render(); refreshRoutes(savedID: candidate.id, manual: false)
    }
    private func showEditorError(_ error: Error) {
        editorWarning.stringValue = "无法保存：" + error.localizedDescription; editorWarning.isHidden = false
        editorPanel?.layoutIfNeeded(); Motion.reveal(editorWarning, offset: -6)
        Motion.pulse(editorWarning, color: .systemOrange, radius: 6, duration: 0.65)
    }
}
