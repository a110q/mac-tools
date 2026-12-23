import AppKit
import UniformTypeIdentifiers

extension RouteController {
    @objc func routeMenu(_ sender: RouteButton) {
        guard let route = book.routes.first(where: { $0.id == sender.routeID }) else { return }
        let menu = NSMenu()
        for (title, action) in [("编辑名称 / 地址…", #selector(editMenu)), ("查看路线详情…", #selector(routeDetails)), ("复制终端命令", #selector(copyRoute)), ("从列表移除…", #selector(removeRoute))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: ""); item.target = self; item.representedObject = route.id.uuidString; menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 3), in: sender)
    }
    func route(_ sender: NSMenuItem) -> SavedRoute? { book.routes.first { $0.id.uuidString == sender.representedObject as? String } }
    @objc func editMenu(_ sender: NSMenuItem) { if let route = route(sender) { editRoute(route) } }
    @objc func copyRoute(_ sender: NSMenuItem) {
        guard let route = route(sender) else { return }
        do {
            let text = try "sudo " + RouteService.command(.add, route.profile) + "\nsudo " + RouteService.command(.delete, route.profile) + "\n/sbin/route -n get " + route.profile.target.probeAddress
            clipboard.clearContents()
            guard clipboard.setString(text, forType: .string), clipboard.string(forType: .string) == text else { throw AppError("复制未成功，请重试。") }
            feedback("已复制“\(route.name)”的开启、关闭和查询命令。")
            if let row = routeRows[route.id] { Motion.pulse(row, radius: 12, sweep: true) }
        } catch { self.error(error.localizedDescription, title: "复制命令") }
    }
    @objc func routeDetails(_ sender: NSMenuItem) {
        guard let route = route(sender) else { return }
        let target = route.profile.target
        let explanation = target.isNetwork ? "整个网段：\(target.explanation)\n下方查询以 \(target.probeAddress) 为例；更具体的路线优先，VPN也可能影响实际出口。" : "只管理这一个 IP 地址。"
        showDetail("路线详情 · " + route.name, text: "访问范围：\(route.destination)\n网关地址：\(route.gateway)\n\(explanation)\n\n" + (snapshots[route.id]?.routeOutput ?? routeErrors[route.id] ?? "还未读取，请刷新状态。"))
    }
    @objc func removeRoute(_ sender: NSMenuItem) {
        guard let route = route(sender), !busy, let window = root.window else { return }
        guard snapshots[route.id]?.blockingEntries.isEmpty == true else {
            feedback("请先关闭这条路线并刷新状态，再移除。", warning: true)
            return
        }
        let alert = NSAlert(); alert.messageText = "从列表移除“\(route.name)”？"; alert.informativeText = "访问地址：\(route.destination)\n网关：\(route.gateway)\n\n只移除这一条已关闭的本地记录。以后需要时，可以重新添加；不会修改其他路线。"; alert.addButton(withTitle: "移除这条记录"); alert.addButton(withTitle: "保留")
        alert.beginSheetModal(for: window) { [self] response in
            guard response == .alertFirstButtonReturn, !busy, book.routes.contains(route) else { return }
            setBusy(true, "正在核对路线状态…")
            Task {
                do {
                    try await service.requireInactive(route)
                    var next = book; next.routes.removeAll { $0.id == route.id }; try commit(next); snapshots[route.id] = nil
                    if selectedRouteID == route.id { selectedRouteID = book.routes.first?.id }
                    log("移除路线", success: true, output: "已从列表移除 \(route.name)（\(route.destination)）。未修改系统路由。")
                    setBusy(false); render(); feedback("已从列表移除“\(route.name)”。")
                } catch { self.error(error.localizedDescription, title: "移除路线") }
            }
        }
    }
}
