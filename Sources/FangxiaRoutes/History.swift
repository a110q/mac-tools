import AppKit
import UniformTypeIdentifiers

extension RouteController {
    func renderHistory() {
        let export = button("导出记录", symbol: "square.and.arrow.up", action: #selector(exportLog))
        export.isEnabled = !book.history.isEmpty && !busy
        add(hstack([label("最近 \(book.history.count) 条记录", 13, .medium), spacer(), export]))
        add(line())
        if book.history.isEmpty {
            add(wrap("还没有操作记录。添加路线或运行一次网络检查后，记录就会出现在这里。", 13)); let space = NSView(); add(space); return
        }
        let rows = vstack([], spacing: 0); let formatter = DateFormatter(); formatter.dateFormat = "MM-dd HH:mm:ss"
        for (index, item) in book.history.enumerated().reversed() {
            let title = label(item.title, 13, .medium)
            title.lineBreakMode = .byTruncatingTail; title.toolTip = item.title
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let state = label(item.success ? "完成" : "未完成", 11, .medium)
            let stateIcon = symbol(item.success ? "checkmark.circle.fill" : "exclamationmark.circle.fill", size: 12)
            stateIcon.contentTintColor = item.success ? .systemGreen : .systemOrange
            let time = label(formatter.string(from: item.date), 11, secondary: true)
            let detail = button("查看详情", action: #selector(historyDetails(_:))); detail.tag = index
            let firstLine = item.output.components(separatedBy: .newlines).first ?? ""
            let summary = label(firstLine, 11, secondary: true); summary.lineBreakMode = .byTruncatingTail; summary.maximumNumberOfLines = 1; summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let left = vstack([hstack([title, stateIcon, state, time], spacing: 10), summary], spacing: 7)
            let row = hstack([left, detail]); row.heightAnchor.constraint(equalToConstant: 82).isActive = true
            for part in left.arrangedSubviews { part.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true }
            detail.setContentCompressionResistancePriority(.required, for: .horizontal)
            detail.widthAnchor.constraint(equalToConstant: 98).isActive = true
            left.setContentHuggingPriority(.defaultLow, for: .horizontal)
            Hover.attach(row, radius: 12, row: true)
            rows.addArrangedSubview(row); row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
            let l = line(); rows.addArrangedSubview(l); l.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        add(plate(scroll(rows)))
    }
    @objc func historyDetails(_ sender: NSButton) { guard book.history.indices.contains(sender.tag) else { return }; let item = book.history[sender.tag]; showDetail(item.title, text: item.output) }
    func showDetail(_ title: String, text: String) {
        guard let window = root.window else { return }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 430), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false); panel.title = title
        panel.contentView = WindowSurface(); panel.titlebarAppearsTransparent = true
        let close = MotionButton(title: "完成", target: nil, action: nil)
        GlassTheme.style(close)
        let stack = vstack([textScroll(text), hstack([spacer(), close])], spacing: 14); stack.translatesAutoresizingMaskIntoConstraints = false; panel.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: panel.contentView!.leadingAnchor, constant: 20), stack.trailingAnchor.constraint(equalTo: panel.contentView!.trailingAnchor, constant: -20), stack.topAnchor.constraint(equalTo: panel.contentView!.topAnchor, constant: 20), stack.bottomAnchor.constraint(equalTo: panel.contentView!.bottomAnchor, constant: -20)])
        close.target = self; close.action = #selector(closeDetail(_:)); close.keyEquivalent = "\r"
        window.beginSheet(panel); Motion.reveal(stack, offset: -15)
    }
    @objc func closeDetail(_ sender: NSButton) { if let sheet = sender.window { sheet.sheetParent?.endSheet(sheet) } }
    func historyText() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return book.history.reversed().map { "[\(f.string(from: $0.date))] \($0.success ? "完成" : "未完成") · \($0.title)\n\($0.output)" }.joined(separator: "\n\n────────────────────\n\n")
    }
    @objc func exportLog(_ sender: Any?) {
        guard let window = root.window else { return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = "路由助手-操作记录.txt"; panel.allowedContentTypes = [.plainText]
        panel.beginSheetModal(for: window) { [self] response in
            guard response == .OK, let url = panel.url else { return }
            do { let text = historyText(); try text.write(to: url, atomically: true, encoding: .utf8); guard try String(contentsOf: url, encoding: .utf8) == text else { throw AppError("导出后读取不一致。") }; feedback("记录已导出，并重新读取确认。") } catch { self.error(error.localizedDescription, title: "导出记录") }
        }
    }
}
