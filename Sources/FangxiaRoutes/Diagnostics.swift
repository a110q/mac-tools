import AppKit
import UniformTypeIdentifiers

extension RouteController {
    func renderDiagnostics() {
        let choice = NSPopUpButton(); choice.target = self; choice.action = #selector(selectDiagnosticRoute(_:)); choice.controlSize = .large; Hover.attach(choice)
        choice.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        choice.cell?.lineBreakMode = .byTruncatingMiddle
        if book.routes.isEmpty { choice.addItem(withTitle: "未添加路线") }
        for route in book.routes { choice.addItem(withTitle: route.name + " · " + route.destination) }
        if let index = book.routes.firstIndex(where: { $0.id == selectedRouteID }) { choice.selectItem(at: index) }
        choice.isEnabled = !busy && !book.routes.isEmpty; controls.append(choice)
        add(hstack([label("检查路线", 12, .medium), choice])); add(line())
        func checkRow(_ title: String, detail: String, icon: String, buttonTitle: String, action: Selector, needsRoute: Bool = true) {
            let b = button(buttonTitle, action: action); if needsRoute && book.routes.isEmpty { b.isEnabled = false }
            add(hstack([symbol(icon), vstack([label(title, 13, .medium), wrap(detail, 11)], spacing: 4), spacer(), b], spacing: 12))
        }
        let currentRoute = try? selected()
        if let route = currentRoute, route.profile.target.isNetwork {
            diagnosticAddress = NSTextField(string: diagnosticAddresses[route.id] ?? route.profile.target.probeAddress)
            diagnosticAddress.controlSize = .large; diagnosticAddress.delegate = self; diagnosticAddress.setAccessibilityLabel("网段内要检测的设备 IP"); controls.append(diagnosticAddress); Hover.attach(diagnosticAddress, radius: 8)
            diagnosticAddress.widthAnchor.constraint(equalToConstant: 220).isActive = true
            add(hstack([symbol("scope"), vstack([label("检测网段里的一台设备", 13, .medium), diagnosticAddress, wrap("填写 \(route.destination) 里的一台设备 IP；路径追踪也使用这个地址。", 11)], spacing: 4), spacer(), button("检测目标", action: #selector(pingTarget))], spacing: 12))
        } else {
            checkRow("目标能回应吗？", detail: "向要访问的地址发送 4 次小请求。部分服务器会拒绝回应。", icon: "scope", buttonTitle: "检测目标", action: #selector(pingTarget))
        }
        checkRow("网关能回应吗？", detail: "先确认负责转发的设备是否有回应。", icon: "network", buttonTitle: "检测网关", action: #selector(pingGateway))
        checkRow("中间经过哪些设备？", detail: "最多查看前 8 跳。星号表示这一跳没有回应。", icon: "point.topleft.down.to.point.bottomright.curvepath", buttonTitle: "追踪路径", action: #selector(trace))
        domainField = NSTextField(string: book.domain); domainField.placeholderString = "例如 apple.com"; domainField.controlSize = .large; domainField.setAccessibilityLabel("要查询的域名"); controls.append(domainField)
        domainField.delegate = self; Hover.attach(domainField, radius: 8)
        add(hstack([label("域名对应哪个 IP？", 12, .medium), domainField, button("查询 DNS", action: #selector(dns))]))
        add(hstack([button("查看本机网络", symbol: "desktopcomputer", action: #selector(networkInfo)), button("打开系统网络设置", symbol: "gearshape", action: #selector(openSettings)), spacer()]))
        let output = textScroll(diagnosticOutput); diagnosticResult = output
        add(line()); add(wrap(diagnosticSummary, 13, secondary: false)); add(output)
    }
    @objc func selectDiagnosticRoute(_ sender: NSPopUpButton) {
        if book.routes.indices.contains(sender.indexOfSelectedItem) {
            selectedRouteID = book.routes[sender.indexOfSelectedItem].id; render()
            Motion.reveal(content, offset: 9, horizontal: true)
        }
    }
    func selected() throws -> SavedRoute { guard let route = book.routes.first(where: { $0.id == selectedRouteID }) ?? book.routes.first else { throw AppError("请先到“我的路线”添加一条路线。") }; return route }
    func diagnostic(_ title: String, commands: [(String, [String], TimeInterval)], summary: @escaping @Sendable ([CommandResult]) -> String) {
        guard !busy else { return }; setBusy(true, "\(title)中，请稍等…")
        DispatchQueue.global(qos: .userInitiated).async { [self, runner] in
            do {
                var results: [CommandResult] = []; var text: [String] = []
                for (path, args, timeout) in commands {
                    let result = try runner.run(path, args, timeout: timeout); results.append(result)
                    text.append("$ \(path) \(args.joined(separator: " "))\n退出码：\(result.status)\n\(result.output)")
                }
                let outputs = text.joined(separator: "\n\n"); let message = summary(results)
                let successful = results.allSatisfy { $0.status == 0 } && !results.contains(where: { $0.output.contains("status: NXDOMAIN") || $0.output.contains("status: SERVFAIL") || $0.output.contains("status: REFUSED") })
                DispatchQueue.main.async { [self] in
                    diagnosticSummary = message; diagnosticOutput = outputs; setBusy(false); log(title, success: successful, output: message + "\n\n" + outputs); render()
                    feedback("检查结束，结果来自这台 Mac 的实际网络。", warning: !successful)
                    if let result = diagnosticResult { Motion.reveal(result, offset: -12) }
                }
            } catch { DispatchQueue.main.async { self.error(error.localizedDescription, title: title) } }
        }
    }
    func diagnosticTarget(_ route: SavedRoute) throws -> String {
        if !route.profile.target.isNetwork { return route.profile.target.address }
        let text = diagnosticAddress.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        diagnosticAddresses[route.id] = text
        return try route.profile.target.validatedProbe(text)
    }
    @objc func pingTarget(_ sender: Any?) { ping(gateway: false) }
    @objc func pingGateway(_ sender: Any?) { ping(gateway: true) }
    func ping(gateway: Bool) {
        do { let route = try selected(); let target = try gateway ? route.gateway : diagnosticTarget(route)
            diagnostic(gateway ? "检测网关" : "检测目标", commands: [("/sbin/ping", ["-n", "-c", "4", "-W", "1000", target], 12)]) { results in results[0].status == 0 ? "\(gateway ? "网关" : "目标")有回应。具体丢包和延迟见下方。" : "没有收到正常回应。对方可能拒绝检测，也可能暂时无法连接。" }
        } catch { self.error(error.localizedDescription, title: "网络检测") }
    }
    @objc func trace(_ sender: Any?) {
        do { let route = try selected(); let target = try diagnosticTarget(route); diagnostic("追踪路径", commands: [("/usr/sbin/traceroute", ["-n", "-m", "8", "-q", "1", "-w", "1", target], 15)]) { $0[0].status == 0 ? "路径追踪已结束。星号表示对应设备没有回应。" : "追踪未完整结束，请查看下方结果。" } } catch { self.error(error.localizedDescription, title: "追踪路径") }
    }
    @objc func dns(_ sender: Any?) {
        let domain = domainField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validDomain(domain) else { error("请输入域名，例如 apple.com。不要带 https:// 或网页路径。", title: "查询域名"); return }
        do { var next = book; next.domain = domain; try commit(next) } catch { self.error(error.localizedDescription, title: "保存查询域名"); return }
        diagnostic("查询域名", commands: [("/usr/bin/dig", ["+time=2", "+tries=1", domain, "A"], 8)]) { results in
            let r = results[0]
            if r.status != 0 { return "没有收到 DNS 查询结果，请检查网络后重试。" }
            if r.output.contains("status: NXDOMAIN") { return "没有找到这个域名，请检查是否拼写正确。" }
            if !r.output.contains("status: NOERROR") { return "DNS 服务没有正常回答，请查看下方原因。" }
            let ips = r.output.components(separatedBy: .newlines).compactMap { line -> String? in
                let fields = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                guard fields.count >= 5, fields[2] == "IN", fields[3] == "A", validIPv4(fields[4]) else { return nil }
                return fields[4]
            }
            return ips.isEmpty ? "查询已完成，但没有返回 IPv4 地址。" : "\(domain) 对应的 IP：" + ips.joined(separator: "、")
        }
    }
    @objc func networkInfo(_ sender: Any?) { diagnostic("查看本机网络", commands: [("/sbin/route", ["-n", "get", "default"], 8), ("/usr/sbin/networksetup", ["-listallhardwareports"], 8)]) { results in "当前默认网关：\(Snapshot.value("gateway", in: results[0].output) ?? "未查到")。网卡信息见下方。" } }
    @objc func openSettings(_ sender: Any?) {
        let ok = NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension")!)
        feedback(ok ? "已请求 macOS 打开网络设置。" : "无法打开，请手动进入“系统设置 → 网络”。", warning: !ok)
    }
    func textScroll(_ text: String) -> NSScrollView {
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.borderType = .noBorder; scroll.wantsLayer = true; scroll.layer?.cornerRadius = 14; scroll.layer?.masksToBounds = true
        let tv = NSTextView(); tv.isEditable = false; tv.isSelectable = true; tv.font = .monospacedSystemFont(ofSize: 11, weight: .regular); tv.textColor = .labelColor; tv.backgroundColor = .textBackgroundColor; tv.textContainerInset = NSSize(width: 14, height: 14)
        tv.isVerticallyResizable = true; tv.isHorizontallyResizable = false; tv.autoresizingMask = [.width]; tv.textContainer?.widthTracksTextView = true; tv.string = text; scroll.documentView = tv
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 110).isActive = true; return scroll
    }
}
