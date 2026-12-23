import AppKit

/// A single strip belongs to the window. Buttons keep their identity when its content changes.
final class FolderTabStrip: NSView {
    static let height: CGFloat = 36
    weak var group: ExplorerTabGroup?
    private(set) var items: [FolderTabItem] = []
    let addButton = TabIconButton(symbol: "plus", label: "新建标签页")
    let listButton = TabIconButton(symbol: "chevron.down", label: "所有标签页")
    private var firstVisible = 0
    var selectedFrame: NSRect? { items.first { $0.button.selected && !$0.isHidden }?.frame }
    private var insertionX: CGFloat? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("文件夹标签页")
        addButton.toolTip = "新建标签页（⌘T / Ctrl+T）"
        addButton.target = self; addButton.action = #selector(addTab)
        listButton.target = self; listButton.action = #selector(showList)
        listButton.isHidden = true
        addSubview(addButton); addSubview(listButton)
    }
    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        guard let group else { return }
        let existing = Dictionary(uniqueKeysWithValues: items.compactMap { item in
            item.page.map { (ObjectIdentifier($0), item) }
        })
        var inserted: [FolderTabItem] = []
        let next = group.pages.map { page -> FolderTabItem in
            let item: FolderTabItem
            if let found = existing[ObjectIdentifier(page)] { item = found }
            else { item = FolderTabItem(page: page); addSubview(item); inserted.append(item) }
            item.configure(selected: page === group.selected)
            return item
        }
        for item in items where item.page?.group !== group || !group.pages.contains(where: { $0 === item.page }) {
            item.removeFromSuperview()
        }
        let changed = !items.isEmpty && items.count != next.count
        items = next
        needsLayout = true
        // Publish a changed title and its new hit area together, even between display passes.
        if window != nil, items.contains(where: { !$0.isHidden && $0.frame.width != $0.preferredWidth }) {
            layoutSubtreeIfNeeded()
        }
        if changed {
            for item in inserted where !item.isHidden { ExplorerMotion.reveal(item) }
            ExplorerMotion.respond(addButton, .hover)
        }
    }

    override func layout() {
        super.layout()
        guard !items.isEmpty else { return }
        let gap: CGFloat = 2, buttonWidth: CGFloat = 28
        // Leave the system buttons and a draggable title area clear even with many tabs.
        let lights = window?.standardWindowButton(.zoomButton)
        let inset: CGFloat = group?.embedded == true ? 10 : max(86, (lights.map { convert($0.bounds, from: $0).maxX } ?? 0) + 14)
        var widths = items.map { $0.preferredWidth + gap }
        let dragSpace: CGFloat = group?.embedded == true ? 6 : 52
        let available = bounds.width - inset - dragSpace - buttonWidth - gap
        // Keep short titles intact and share the remaining room among longer ones.
        if widths.reduce(0, +) > available, CGFloat(items.count) * (104 + gap) <= available {
            var remaining = available
            for (offset, index) in widths.indices.sorted(by: { widths[$0] < widths[$1] }).enumerated() {
                widths[index] = min(widths[index], floor(remaining / CGFloat(widths.count - offset)))
                remaining -= widths[index]
            }
        }
        let overflow = widths.reduce(0, +) > available
        let overflowWidth: CGFloat = 76
        let room = overflow ? available - overflowWidth - gap : available
        let selected = items.firstIndex { $0.page === group?.selected } ?? 0
        var start = overflow ? min(firstVisible, selected) : 0
        var used = widths[start...selected].reduce(0, +)
        while used > room && start < selected { used -= widths[start]; start += 1 }
        var end = selected + 1
        while end < widths.count && used + widths[end] <= room { used += widths[end]; end += 1 }
        while start > 0 && used + widths[start - 1] <= room { start -= 1; used += widths[start] }
        firstVisible = start
        var x = inset
        for (index, item) in items.enumerated() {
            item.isHidden = !(start..<end).contains(index)
            if !item.isHidden {
                item.frame = NSRect(x: x, y: 4, width: widths[index] - gap, height: 28)
                item.showsDivider = index + 1 < end && index != selected && index + 1 != selected
                x += widths[index]
            }
        }
        addButton.frame = NSRect(x: x + gap, y: 4, width: buttonWidth, height: 28)
        listButton.isHidden = !overflow
        let hidden = items.count - (end - start)
        let label = overflow ? "另 \(hidden) 个" : ""
        if listButton.title != label {
            listButton.title = label
            listButton.setAccessibilityLabel("所有标签页，另有 \(hidden) 个未显示")
        }
        let help = "所有标签页（共 \(items.count) 个）"
        if listButton.toolTip != help { listButton.toolTip = help }
        listButton.frame = NSRect(x: addButton.frame.maxX + gap, y: 4, width: overflowWidth, height: 28)
        // Navigating within a tab can lay out just this strip, without redrawing the canvas behind it.
        (group?.selected?.view as? ExplorerGlassCanvas)?.syncSurfaces()
    }

    fileprivate func insertionGap(at x: CGFloat) -> Int {
        let shown = items.indices.filter { !items[$0].isHidden }
        return shown.first { x < items[$0].frame.midX } ?? shown.last.map { $0 + 1 } ?? 0
    }
    fileprivate func markInsertion(_ gap: Int?) {
        guard let gap else { insertionX = nil; return }
        if items.indices.contains(gap), !items[gap].isHidden { insertionX = items[gap].frame.minX - 2 }
        else { insertionX = items.last { !$0.isHidden }.map { $0.frame.maxX } }
    }

    override func accessibilityChildren() -> [Any]? {
        var controls: [NSButton] = []
        for item in items where !item.isHidden {
            controls.append(item.button)
            if !item.closeButton.isHidden { controls.append(item.closeButton) }
        }
        controls.append(addButton)
        if !listButton.isHidden { controls.append(listButton) }
        return controls
    }
    override func accessibilityTabs() -> [Any]? { items.filter { !$0.isHidden }.map(\.button) }
    override func accessibilitySelectedChildren() -> [Any]? {
        items.filter { $0.button.selected }.map(\.button)
    }

    override func draw(_ dirtyRect: NSRect) {
        if let insertionX {
            ExplorerStyle.accent.setFill()
            NSBezierPath(roundedRect: NSRect(x: insertionX, y: 8, width: 2, height: 20), xRadius: 1, yRadius: 1).fill()
        }
    }

    @objc private func addTab() { group?.selected?.newFolderTab(nil) }
    func listMenu() -> NSMenu {
        let menu = NSMenu()
        for item in items {
            guard let page = item.page else { continue }
            let entry = menu.addItem(withTitle: page.tabTitle, action: #selector(FolderTabItem.selectPage), keyEquivalent: "")
            entry.target = item; entry.toolTip = page.current.path
            entry.state = page === group?.selected ? .on : .off
        }
        return menu
    }
    @objc private func showList() {
        listMenu().popUp(positioning: nil, at: NSPoint(x: listButton.frame.minX, y: bounds.maxY), in: self)
    }
}

final class FolderTabItem: NSView {
    weak var page: ExplorerWindowController?
    let button = FolderTabButton()
    let closeButton = TabIconButton(symbol: "xmark", label: "关闭标签页")
    private var tracking: NSTrackingArea?
    private var hovered = false
    private var selected = false
    private weak var markedStrip: FolderTabStrip?
    var showsDivider = false { didSet { if showsDivider != oldValue { needsDisplay = true } } }
    private(set) var preferredWidth: CGFloat = 104
    override var isFlipped: Bool { true }

    init(page: ExplorerWindowController) {
        self.page = page
        super.init(frame: .zero)
        button.isBordered = false; button.target = self; button.action = #selector(selectPage)
        button.setAccessibilityRole(.radioButton)
        let drag = NSPanGestureRecognizer(target: self, action: #selector(dragTab(_:)))
        drag.delaysPrimaryMouseButtonEvents = true
        button.addGestureRecognizer(drag)
        closeButton.target = self; closeButton.action = #selector(closePage)
        addSubview(button); addSubview(closeButton)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(selected: Bool) {
        guard let page else { return }
        self.selected = selected
        button.selected = selected
        button.title = page.tabTitle; button.toolTip = page.showingDesk ? "应用工作台" : page.current.path
        button.isDesk = page.showingDesk
        button.setAccessibilityTitle(page.tabTitle); button.setAccessibilityValue(NSNumber(value: selected))
        let closeLabel = "关闭“\(page.tabTitle)”标签页"
        closeButton.setAccessibilityLabel(closeLabel); closeButton.toolTip = closeLabel
        let width = (page.tabTitle as NSString).size(withAttributes: [.font: FolderTabButton.activeFont]).width
        preferredWidth = min(216, max(104, ceil(width) + 64))
        updateAppearance()
    }

    override func layout() {
        super.layout(); button.frame = bounds
        closeButton.frame = NSRect(x: bounds.maxX - 25, y: 3, width: 22, height: bounds.height - 6)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        tracking = area; addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; updateAppearance() }
    override func mouseExited(with event: NSEvent) { hovered = false; updateAppearance() }
    override func viewDidHide() { super.viewDidHide(); hovered = false; updateAppearance() }
    private func updateAppearance() {
        let hidden = closeButton.isHidden
        closeButton.isHidden = !selected && !hovered
        if hovered && hidden && !closeButton.isHidden { ExplorerMotion.reveal(closeButton, distance: 4) }
        button.hovered = hovered; button.needsDisplay = true; needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        if showsDivider && !hovered {
            ExplorerStyle.border.setFill()
            NSRect(x: bounds.maxX - 1, y: 7, width: 1, height: 14).fill()
        }
    }
    @objc private func dragTab(_ gesture: NSPanGestureRecognizer) {
        guard let window, let page, let source = page.group else { return }
        let point = window.convertPoint(toScreen: gesture.location(in: nil))
        let front = NSApp.orderedWindows.first { $0.isVisible && !$0.isMiniaturized && $0.frame.contains(point) }
        var target: FolderTabStrip?
        var gap = 0
        if let front, let group = page.manager?.groups.first(where: { $0.hostWindow === front }), front.attachedSheet == nil {
            let strip = group.strip
            let local = strip.convert(front.convertPoint(fromScreen: point), from: nil)
            if strip.bounds.contains(local) { target = strip; gap = strip.insertionGap(at: local.x) }
        }
        markedStrip?.markInsertion(nil); markedStrip = nil
        switch gesture.state {
        case .began, .changed:
            target?.markInsertion(gap); markedStrip = target
        case .ended:
            if let group = target?.group { group.place(page, at: gap) }
            else if abs(gesture.translation(in: source.strip).y) > FolderTabStrip.height {
                page.manager?.detach(page, at: point)
            }
        default: break
        }
    }
    @objc func selectPage() { if let page { page.group?.select(page) } }
    @objc func closePage() { if let page { page.group?.closeTab(page) } }
    @objc private func detachPage() { if let page { page.manager?.detach(page) } }
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu(); menu.autoenablesItems = false
        let move = menu.addItem(withTitle: "将标签页移到新窗口", action: #selector(detachPage), keyEquivalent: "")
        move.target = self; move.isEnabled = (page?.group?.pages.count ?? 0) > 1
        menu.addItem(withTitle: "关闭标签页", action: #selector(closePage), keyEquivalent: "").target = self
        return menu
    }
}

final class FolderTabButton: ExplorerHoverButton {
    var isDesk = false
    static let activeFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let standardFont = NSFont.systemFont(ofSize: 12)
    var selected = false, hovered = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { superview?.menu(for: event) }
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { (superview as? FolderTabItem)?.closePage() }
        else { super.otherMouseDown(with: event) }
    }
    override func draw(_ dirtyRect: NSRect) {
        if !selected && (hovered || isHighlighted) {
            (isHighlighted ? ExplorerStyle.pressed : ExplorerStyle.hover).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
        }
        let symbol = isDesk ? (selected ? "square.grid.2x2.fill" : "square.grid.2x2") : (selected ? "folder.fill" : "folder")
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [selected ? ExplorerStyle.iconAccent : ExplorerStyle.secondaryText])))
        drawImage(icon, in: NSRect(x: 10, y: 6, width: 16, height: 16))
        let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingMiddle
        let label = NSAttributedString(string: title, attributes: [.font: selected ? Self.activeFont : Self.standardFont,
            .foregroundColor: selected ? ExplorerStyle.text : ExplorerStyle.secondaryText, .paragraphStyle: style])
        label.draw(in: NSRect(x: 32, y: floor((bounds.height - label.size().height) / 2), width: max(0, bounds.width - 59), height: ceil(label.size().height) + 1))
    }
}

final class TabIconButton: ExplorerHoverButton {
    private let symbol: String
    init(symbol: String, label: String) {
        self.symbol = symbol
        super.init(frame: .zero); isBordered = false
        setAccessibilityLabel(label); toolTip = label
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (isHovered || isHighlighted) {
            (isHighlighted ? ExplorerStyle.pressed : ExplorerStyle.hover).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill()
        }
        let size: CGFloat = symbol == "xmark" ? 9 : (symbol == "plus" ? 14 : 11)
        let labeled = symbol == "chevron.down" && !title.isEmpty
        if labeled {
            let text = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: ExplorerStyle.secondaryText])
            text.draw(at: NSPoint(x: 6, y: floor((bounds.height - text.size().height) / 2)))
        }
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [ExplorerStyle.secondaryText])))
        drawImage(icon, in: NSRect(x: labeled ? bounds.width - size - 6 : (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size))
    }
}
