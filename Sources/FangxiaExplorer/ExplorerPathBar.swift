import AppKit

/// Each menu keeps the URL that was clicked, even if a search result is recycled.
final class PathMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, url: URL, action: @escaping () -> Void) {
        run = action
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self; representedObject = url; toolTip = url.path
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func invoke() { run() }
}

final class PathSegment: ExplorerMenuButton {
    let url: URL
    let idealWidth: CGFloat
    private let label: String
    private let face: NSFont

    init(_ url: URL, last: Bool) {
        self.url = url
        label = ExplorerPathBar.label(url)
        face = .systemFont(ofSize: 12, weight: last ? .medium : .regular)
        idealWidth = ceil((label as NSString).size(withAttributes: [.font: face]).width) + 30
        super.init(frame: .zero)
        isBordered = false; imagePosition = .imageOnly; toolTip = url.path
        setAccessibilityLabel("路径：" + label); setAccessibilityHelp(url.path)
        if url.path == "/" {
            image = NSImage(systemSymbolName: "internaldrive.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor]))
        } else { image = ExplorerStyle.folderIcon }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        drawInteractionBackground()
        drawImage(image, in: NSRect(x: 5, y: bounds.midY - 8, width: 16, height: 16))
        let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingMiddle
        let style: [NSAttributedString.Key: Any] = [.font: face, .paragraphStyle: paragraph,
            .foregroundColor: isHovered || isHighlighted ? ExplorerStyle.text : ExplorerStyle.secondaryText]
        (label as NSString).draw(in: NSRect(x: 25, y: bounds.midY - 8, width: max(0, bounds.width - 29), height: 17), withAttributes: style)
    }
}

final class PathCopyConfirmation: NSView {
    private var hide: DispatchWorkItem?
    private let tick = NSImageView()
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: 136, height: 116))
        wantsLayer = true; layer?.cornerRadius = 10; isHidden = true
        tick.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 38, weight: .regular))
        tick.contentTintColor = .white; tick.frame = NSRect(x: 42, y: 52, width: 52, height: 48)
        tick.setAccessibilityElement(false); addSubview(tick)
        let text = NSTextField(labelWithString: "已添加到剪贴板")
        text.textColor = .white; text.font = .systemFont(ofSize: 13, weight: .medium)
        text.alignment = .center; text.frame = NSRect(x: 0, y: 20, width: 136, height: 19)
        addSubview(text)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(over pane: NSView) {
        dismiss()
        let workspace = NSWorkspace.shared
        let solid = workspace.accessibilityDisplayShouldReduceTransparency || workspace.accessibilityDisplayShouldIncreaseContrast
        let dark = pane.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.backgroundColor = NSColor(white: dark ? 0.25 : 0.14, alpha: solid ? 1 : 0.88).cgColor
        layer?.borderWidth = dark ? 1 : 0
        layer?.borderColor = NSColor.white.withAlphaComponent(solid ? 0.5 : 0.18).cgColor
        frame.origin = NSPoint(x: floor((pane.bounds.width - frame.width) / 2), y: floor((pane.bounds.height - frame.height) / 2))
        autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        pane.addSubview(self); isHidden = false
        ExplorerMotion.reveal(self); ExplorerMotion.respond(tick, .result)
        let task = DispatchWorkItem { [weak self] in self?.dismiss() }
        hide = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: task)
    }

    func dismiss() {
        hide?.cancel(); hide = nil; isHidden = true; removeFromSuperview()
    }
}

/// Unlike the editable address at the top, this row follows the selection.
final class ExplorerPathBar: NSView {
    var onMenu: ((URL) -> NSMenu?)?
    var onPick: ((URL) -> Void)?
    let copyButton = ExplorerMenuButton()
    private let more = ExplorerMenuButton()
    private var segments: [PathSegment] = []
    private let arrow = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold).applying(.init(paletteColors: [.secondaryLabelColor])))
    var url: URL? { segments.last?.url }
    static let height: CGFloat = 29

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityLabel("底部路径栏")
        for (button, name) in [(more, "ellipsis"), (copyButton, "doc.on.doc")] {
            button.isBordered = false; button.imagePosition = .imageOnly
            button.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            button.contentTintColor = .secondaryLabelColor
            addSubview(button)
        }
        more.target = self; more.action = #selector(showParents)
        more.toolTip = "上级文件夹"; more.setAccessibilityLabel(more.toolTip)
        more.makeMenu = { [weak self] in self?.parentMenu() }
    }
    required init?(coder: NSCoder) { fatalError() }

    static func label(_ url: URL) -> String {
        switch url.path {
        case "/": return "Macintosh HD"
        case "/Applications", "/System/Applications": return "应用程序"
        case "/Users": return "用户"
        case "/System": return "系统"
        default: return url.lastPathComponent
        }
    }

    func show(_ target: URL?, count: Int, canCopy: Bool) {
        copyButton.isEnabled = canCopy
        let title = count > 1 ? "复制所选 \(count) 项的路径" : "复制路径"
        copyButton.toolTip = title + "（⌘⌥C）"; copyButton.setAccessibilityLabel(title)
        guard target != url else { return }
        segments.forEach { $0.removeFromSuperview() }; segments.removeAll()
        defer { needsLayout = true; needsDisplay = true }
        guard let target else { return }
        var parts = [target]
        while let url = parts.last, url.path != "/" { parts.append(url.deletingLastPathComponent()) }
        for part in parts.reversed() {
            let button = PathSegment(part, last: part == target)
            button.target = self; button.action = #selector(pick(_:))
            button.makeMenu = { [weak self] in self?.onMenu?(part) }
            segments.append(button); addSubview(button)
        }
    }

    func setIcon(_ image: NSImage?, for item: URL) {
        if url == item, let image { segments.last?.image = image }
    }

    @objc private func pick(_ sender: PathSegment) { onPick?(sender.url) }
    private func parentMenu() -> NSMenu {
        let menu = NSMenu()
        for segment in segments.reversed() where segment.isHidden {
            let item = menu.addItem(withTitle: Self.label(segment.url), action: nil, keyEquivalent: "")
            item.toolTip = segment.url.path; item.image = segment.image?.copy() as? NSImage
            item.image?.size = NSSize(width: 16, height: 16)
            item.submenu = onMenu?(segment.url)
        }
        return menu
    }
    @objc private func showParents() {
        parentMenu().popUp(positioning: nil, at: NSPoint(x: more.frame.minX, y: bounds.maxY), in: self)
    }

    override func layout() {
        super.layout()
        copyButton.frame = NSRect(x: bounds.width - 34, y: 2, width: 28, height: 24)
        copyButton.isHidden = segments.isEmpty
        more.isHidden = true
        guard let last = segments.last else { return }
        let space = max(0, copyButton.frame.minX - 11)
        // Reserve the leaf first. Fit as many of its nearest parents as possible.
        var used = min(last.idealWidth, max(0, space - (segments.count > 1 ? 36 : 0)))
        var skipped = segments.count - 1
        for part in segments.dropLast().reversed() {
            let width = min(158, part.idealWidth)
            if used + width + 10 + (part === segments.first ? 0 : 36) > space { break }
            skipped -= 1; used += width + 10
        }
        var x: CGFloat = 6
        if skipped > 0 {
            more.isHidden = false; more.frame = NSRect(x: x, y: 2, width: 26, height: 24); x += 36
        }
        for (index, part) in segments.enumerated() {
            part.isHidden = index < skipped
            if part.isHidden { continue }
            let width = part === last ? min(part.idealWidth, max(0, copyButton.frame.minX - x - 5)) : min(158, part.idealWidth)
            part.frame = NSRect(x: x, y: 2, width: width, height: 24); x += width + 10
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill(); bounds.fill()
        NSColor.separatorColor.setFill(); NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
        for part in segments where !part.isHidden && part.frame.minX > 6 {
            arrow?.draw(in: NSRect(x: part.frame.minX - 8, y: 9, width: 6, height: 10), from: .zero, operation: .sourceOver, fraction: 0.90)
        }
    }
}
