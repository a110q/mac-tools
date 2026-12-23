import AppKit

final class DeskHeading: NSView {
    static let reuseID = NSUserInterfaceItemIdentifier("deskHeading")
    let title = NSTextField(labelWithString: "")
    let symbol = NSImageView()
    let count = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        count.textColor = .secondaryLabelColor
        symbol.setAccessibilityElement(false)
        addSubview(title); addSubview(symbol); addSubview(count)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        symbol.frame = NSRect(x: 2, y: bounds.midY - 8, width: 16, height: 16)
        title.sizeToFit(); count.sizeToFit()
        title.frame.origin = NSPoint(x: 23, y: floor(bounds.midY - title.frame.height / 2))
        count.frame.origin = NSPoint(x: title.frame.maxX + 6, y: floor(bounds.midY - count.frame.height / 2))
    }
}

/// Use a real button for single-click launch, keyboard accessibility and drag-out cancellation.
final class DeskButton: ExplorerMenuButton {
    weak var desk: ApplicationDesk?
    private(set) var app: DeskApplication?
    let pin = ExplorerMenuButton()
    var marked = false { didSet { if marked != oldValue { needsDisplay = true; updatePin() } } }
    private var pinned = false
    private var caption = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isBordered = false; focusRingType = .exterior; imagePosition = .imageOnly
        target = self; action = #selector(launch)
        pin.isBordered = false; pin.imagePosition = .imageOnly
        pin.target = self; pin.action = #selector(togglePin)
        makeMenu = { [weak self] in self?.applicationMenu() }
        pin.makeMenu = makeMenu
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ app: DeskApplication, in desk: ApplicationDesk, pinned: Bool, duplicate: Bool) {
        feedback.clear(); pin.feedback.clear()
        self.app = app; self.desk = desk; self.pinned = pinned
        caption = duplicate ? app.name + " · " + desk.location(of: app.url) : app.name
        toolTip = app.name + "\n" + app.url.path
        setAccessibilityLabel(caption); setAccessibilityHelp(app.url.path)
        pin.image = NSImage(systemSymbolName: pinned ? "star.fill" : "star", accessibilityDescription: nil)
        pin.contentTintColor = pinned ? .systemOrange : .secondaryLabelColor
        pin.toolTip = pinned ? "取消固定" : "固定到工作台"
        pin.setAccessibilityLabel((pin.toolTip ?? "") + " " + app.name)
        marked = desk.highlighted == app.url
        updatePin(); needsDisplay = true
    }

    func updatePin() { pin.isHidden = !pinned && !marked && !isHovered }

    override func draw(_ dirtyRect: NSRect) {
        let hovered = isHovered && window?.isKeyWindow == true
        if marked || hovered || isHighlighted {
            let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
            (isHighlighted ? ExplorerStyle.pressed : marked ? ExplorerStyle.selectedControl : ExplorerStyle.hover).setFill()
            outline.fill()
            if marked { ExplorerStyle.iconAccent.withAlphaComponent(0.65).setStroke(); outline.stroke() }
        }
        drawImage(image, in: NSRect(x: floor(bounds.midX - 35), y: 6, width: 70, height: 70))
        let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center; paragraph.lineBreakMode = .byTruncatingTail
        let style: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
                                                    .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
        (caption as NSString).draw(in: NSRect(x: 4, y: 80, width: bounds.width - 8, height: 19), withAttributes: style)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1 { super.mouseDown(with: event) }
    }
    private func applicationMenu() -> NSMenu? {
        guard let app, let desk else { return nil }
        desk.highlight(app.url)
        return desk.onMenu?(app, pinned)
    }
    @objc private func launch(_ sender: Any?) {
        guard let app else { return }
        desk?.highlight(app.url); desk?.onLaunch?(app)
    }
    @objc private func togglePin(_ sender: Any?) { if let app { desk?.pins.toggle(app.url) } }
}

final class DeskItem: NSCollectionViewItem {
    static let reuseID = NSUserInterfaceItemIdentifier("deskItem")
    let button = DeskButton()
    override func loadView() {
        // A button is an accessibility leaf: its pin must be a sibling, not a child.
        let tile = NSView(frame: NSRect(x: 0, y: 0, width: 118, height: 106))
        button.frame = tile.bounds; button.autoresizingMask = [.width, .height]
        button.pin.frame = NSRect(x: tile.bounds.width - 27, y: tile.bounds.height - 28, width: 25, height: 25)
        button.pin.autoresizingMask = [.minXMargin, .minYMargin]
        button.feedback.onHoverChanged = { [weak button] in
            guard let button else { return }
            if button.isHovered { button.desk?.hoveredButton = button }
            button.updatePin()
        }
        tile.addSubview(button); tile.addSubview(button.pin)
        view = tile
    }
}

final class ApplicationDesk: NSView, NSCollectionViewDataSource, NSSearchFieldDelegate {
    var onLaunch: ((DeskApplication) -> Void)?
    var onBrowse: ((URL?) -> Void)?
    var onMenu: ((DeskApplication, Bool) -> NSMenu?)?
    var onPathChange: (() -> Void)?
    var onIcon: ((URL, NSImage) -> Void)?
    var onBack: (() -> Void)?
    var onStatus: ((String) -> Void)?
    let catalog: ApplicationCatalog
    let pins: ApplicationPins
    let search = NSSearchField()
    let grid = NSCollectionView()
    weak var hoveredButton: DeskButton? {
        willSet { if newValue !== hoveredButton { hoveredButton?.feedback.clear() } }
    }
    private let scroll = NSScrollView()
    private let empty = NSTextField(wrappingLabelWithString: "")
    private let warning = NSTextField(labelWithString: "")
    private let toolbar = NSStackView()
    private let separator = NSBox()
    private let iconQueue = OperationQueue()
    private let icons = NSCache<NSString, NSImage>()
    private var pending = Set<String>()
    private var generation = 0
    private(set) var reading = false
    private(set) var apps: [DeskApplication] = []
    private(set) var highlighted: URL? {
        didSet { if oldValue != highlighted { onPathChange?() } }
    }
    private var duplicates = Set<String>()
    private var fixed = Set<String>()
    private var sections: [(title: String, symbol: String, items: [DeskApplication])] = []
    private var query: String { DeskApplication.fold(search.stringValue) }
    private(set) var status = "" { didSet { onStatus?(status) } }
    override var isFlipped: Bool { true }

    init(catalog: ApplicationCatalog, pins: ApplicationPins = .shared) {
        self.catalog = catalog; self.pins = pins
        super.init(frame: .zero)
        iconQueue.maxConcurrentOperationCount = 2; iconQueue.qualityOfService = .userInitiated; icons.countLimit = 256
        NotificationCenter.default.addObserver(self, selector: #selector(pinsChanged), name: ApplicationPins.changed, object: pins)
        setupToolbar()
        grid.backgroundColors = [.textBackgroundColor]; grid.isSelectable = false
        grid.collectionViewLayout = Self.makeLayout()
        grid.register(DeskItem.self, forItemWithIdentifier: DeskItem.reuseID)
        grid.register(DeskHeading.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: DeskHeading.reuseID)
        grid.dataSource = self
        grid.setAccessibilityLabel("工作台应用列表")
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.backgroundColor = .textBackgroundColor; scroll.documentView = grid
        NotificationCenter.default.addObserver(self, selector: #selector(clearHover), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        addSubview(scroll)
        empty.alignment = .center; empty.textColor = .secondaryLabelColor; empty.font = .systemFont(ofSize: 14)
        warning.font = .systemFont(ofSize: 12); warning.textColor = .systemOrange; warning.isHidden = true
        addSubview(empty); addSubview(warning)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { iconQueue.cancelAllOperations() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill(); dirtyRect.fill()
    }

    private func setupToolbar() {
        toolbar.spacing = 9; toolbar.alignment = .centerY
        func button(_ symbol: String, _ hint: String, _ action: Selector) {
            let button = ExplorerButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!, target: self, action: action)
            button.bezelStyle = .texturedRounded; button.toolTip = hint; button.setAccessibilityLabel(hint)
            button.widthAnchor.constraint(equalToConstant: 32).isActive = true
            toolbar.addArrangedSubview(button)
        }
        button("chevron.backward", "返回文件", #selector(back))
        let title = NSTextField(labelWithString: "应用工作台")
        title.font = .systemFont(ofSize: 19, weight: .semibold)
        toolbar.addArrangedSubview(title); toolbar.addArrangedSubview(NSView())
        search.delegate = self; search.sendsSearchStringImmediately = true
        search.placeholderString = "搜索应用或拼音"; search.setAccessibilityLabel("搜索应用")
        search.controlSize = .large; search.font = .systemFont(ofSize: 13)
        toolbar.addArrangedSubview(search)
        // Let the window drive the field width. A proportional equality would shrink a wide window at the cap.
        search.widthAnchor.constraint(lessThanOrEqualTo: toolbar.widthAnchor, multiplier: 0.40).isActive = true
        let width = search.widthAnchor.constraint(equalToConstant: 340)
        width.priority = NSLayoutConstraint.Priority(260); width.isActive = true
        search.widthAnchor.constraint(greaterThanOrEqualToConstant: 152).isActive = true
        button("arrow.clockwise", "刷新应用", #selector(refresh))
        button("folder", "打开应用程序文件夹", #selector(browse))
        toolbar.translatesAutoresizingMaskIntoConstraints = false; addSubview(toolbar)
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            toolbar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            toolbar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            toolbar.heightAnchor.constraint(equalToConstant: 42)
        ])
        separator.boxType = .separator; addSubview(separator)
    }

    override func layout() {
        super.layout()
        separator.frame = NSRect(x: 0, y: 59, width: bounds.width, height: 1)
        warning.frame = NSRect(x: 20, y: 64, width: max(0, bounds.width - 40), height: 19)
        let top: CGFloat = warning.isHidden ? 60 : 86
        scroll.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        empty.frame = NSRect(x: 22, y: top + scroll.frame.height * 0.37, width: max(0, bounds.width - 44), height: 56)
    }

    private static func columns(_ width: CGFloat) -> Int { max(1, Int((width - 36) / 116)) }
    private static func makeLayout() -> NSCollectionViewLayout {
        NSCollectionViewCompositionalLayout { _, environment in
            let count = columns(environment.container.effectiveContentSize.width)
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / CGFloat(count)), heightDimension: .absolute(106)))
            let row = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(106)), subitem: item, count: count)
            row.interItemSpacing = .fixed(4)
            let section = NSCollectionLayoutSection(group: row)
            section.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 18, bottom: 14, trailing: 18)
            section.interGroupSpacing = 6
            section.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(39)),
                elementKind: NSCollectionView.elementKindSectionHeader, alignment: .top)]
            return section
        }
    }

    @objc private func back() { onBack?() }
    @objc private func browse() { onBrowse?(nil) }
    @objc private func clearHover() { hoveredButton = nil }

    func location(of url: URL) -> String {
        let parent = url.deletingLastPathComponent()
        if parent == catalog.personal { return "个人" }
        if parent == catalog.applications { return "本机" }
        if parent == catalog.system { return "系统" }
        return parent.lastPathComponent
    }

    var highlightedIcon: NSImage? {
        guard let app = apps.first(where: { $0.url == highlighted }) else { return nil }
        return icons.object(forKey: iconKey(app) as NSString) ?? NSImage(named: NSImage.applicationIconName)
    }
    private func iconKey(_ app: DeskApplication) -> String {
        app.url.path + "|" + String(app.modified.timeIntervalSince1970)
    }

    @objc func refresh() {
        generation += 1
        let id = generation
        reading = true; status = "正在读取应用…"
        if apps.isEmpty { empty.stringValue = status; empty.isHidden = false }
        DispatchQueue.global(qos: .userInitiated).async { [weak self, catalog] in
            let snapshot = catalog.read()
            DispatchQueue.main.async {
                guard let self, self.generation == id else { return }
                self.reading = false
                self.warning.isHidden = snapshot.failures.isEmpty
                self.warning.stringValue = "有 \(snapshot.failures.count) 个位置未能读取"
                self.warning.toolTip = snapshot.failures.joined(separator: "\n")
                self.needsLayout = true
                let changed = self.apps != snapshot.apps
                self.apps = snapshot.apps
                self.duplicates = Set(Dictionary(grouping: snapshot.apps, by: \.name).filter { $0.value.count > 1 }.keys)
                self.updateResults(reset: changed, reload: changed || self.sections.isEmpty)
            }
        }
    }

    @objc private func pinsChanged() {
        updateResults(reset: query.isEmpty)
        if query.isEmpty { ExplorerMotion.reveal(grid, distance: 9) }
    }

    private func updateResults(reset: Bool, reload: Bool = true) {
        let term = query
        let paths = pins.paths
        fixed = Set(paths)
        sections = []
        if term.isEmpty {
            let byPath = Dictionary(uniqueKeysWithValues: apps.map { ($0.url.path, $0) })
            let pinned = paths.compactMap { byPath[$0] }
            let others = apps.filter { !fixed.contains($0.url.path) }
            if !pinned.isEmpty { sections.append(("已固定", "star.fill", pinned)) }
            if !others.isEmpty { sections.append((pinned.isEmpty ? "全部应用" : "其他应用", "square.grid.2x2.fill", others)) }
            if reset { highlighted = nil }
            status = "\(apps.count) 个应用" + (pinned.isEmpty ? "" : "    已固定 \(pinned.count) 个")
        } else {
            let matches = apps.compactMap { app in app.rank(for: term).map { ($0, app) } }
                .sorted { $0.0 < $1.0 }.map(\.1)
            if !matches.isEmpty { sections.append(("搜索结果", "magnifyingglass", matches)) }
            if reset || highlighted == nil { highlighted = matches.first?.url }
            status = "匹配 \(matches.count) 个，共 \(apps.count) 个应用"
        }
        if reload { grid.reloadData() }
        if reset { scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView) }
        empty.isHidden = !sections.isEmpty
        if reading { empty.stringValue = "正在读取应用…" }
        else if apps.isEmpty { empty.stringValue = warning.isHidden ? "未找到应用" : "无法读取应用，请刷新重试" }
        else { empty.stringValue = "没有匹配的应用" }
    }

    func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        sections[section].items.count
    }
    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                        at indexPath: IndexPath) -> NSView {
        let heading = grid.makeSupplementaryView(ofKind: kind, withIdentifier: DeskHeading.reuseID, for: indexPath) as! DeskHeading
        let section = sections[indexPath.section]
        heading.title.stringValue = section.title; heading.count.stringValue = "\(section.items.count)"
        heading.symbol.image = NSImage(systemSymbolName: section.symbol, accessibilityDescription: nil)
        heading.symbol.contentTintColor = section.symbol == "star.fill" ? .systemOrange : .systemBlue
        heading.needsLayout = true
        return heading
    }
    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let item = grid.makeItem(withIdentifier: DeskItem.reuseID, for: path) as! DeskItem
        let app = sections[path.section].items[path.item]
        item.button.configure(app, in: self, pinned: fixed.contains(app.url.path), duplicate: duplicates.contains(app.name))
        let key = iconKey(app)
        let image = icons.object(forKey: key as NSString)
        item.button.image = image ?? NSImage(named: NSImage.applicationIconName)
        if image == nil, pending.insert(key).inserted {
            iconQueue.addOperation { [weak self] in
                let icon = NSWorkspace.shared.icon(forFile: app.url.path)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.pending.remove(key); self.icons.setObject(icon, forKey: key as NSString)
                    if app.url == self.highlighted { self.onIcon?(app.url, icon) }
                    for case let item as DeskItem in self.grid.visibleItems() where item.button.app == app { item.button.image = icon }
                }
            }
        }
        return item
    }

    func focusSearch() { window?.makeFirstResponder(search); search.selectText(nil) }
    func controlTextDidChange(_ obj: Notification) { updateResults(reset: true) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            if let app = apps.first(where: { $0.url == highlighted }) { onLaunch?(app) }
        case #selector(NSResponder.cancelOperation(_:)): escape()
        case #selector(NSResponder.moveDown(_:)): move(by: 1)
        case #selector(NSResponder.moveUp(_:)): move(by: -1)
        default: return false
        }
        return true
    }

    func escape() {
        if search.stringValue.isEmpty { back() }
        else { search.stringValue = ""; updateResults(reset: true); focusSearch() }
    }

    func highlight(_ url: URL) {
        highlighted = url
        for case let item as DeskItem in grid.visibleItems() { item.button.marked = item.button.app?.url == url }
    }

    private func move(by step: Int) {
        let list = sections.flatMap(\.items)
        guard !list.isEmpty else { return }
        let previous = list.firstIndex { $0.url == highlighted } ?? -1
        let next = min(list.count - 1, max(0, previous + step))
        highlight(list[next].url)
        for (section, group) in sections.enumerated() {
            if let index = group.items.firstIndex(where: { $0.url == highlighted }) {
                let path = IndexPath(item: index, section: section)
                grid.scrollToItems(at: [path], scrollPosition: .nearestVerticalEdge)
                if let button = (grid.item(at: path) as? DeskItem)?.button { ExplorerMotion.respond(button, .select) }
                return
            }
        }
    }
}
