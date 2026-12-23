import AppKit
import ExplorerCore
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Defaults for newly opened tabs. A tab retains its own choices while it is open.
struct BrowserLayout: Codable {
    var expandedCommands = false
    var parent = false
    var preview = true

    @MainActor static var file: URL = {
        let env = ProcessInfo.processInfo.environment
        if let home = env["CFFIXED_USER_HOME"], NSApp.activationPolicy() == .prohibited {
            return URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("BrowserLayout.json")
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("local.fanworkbench.mac/Explorer/BrowserLayout.json")
    }()

    @MainActor private static func read() throws -> Self {
        do { return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Self() }
    }
    @MainActor private(set) static var current = (try? read()) ?? Self()

    @MainActor static func save(_ key: WritableKeyPath<Self, Bool>, _ value: Bool) throws {
        var next = try read() // Leave an unreadable settings file intact.
        next[keyPath: key] = value
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        current = next
    }
}

/// The centre viewport is always the only owner of the actionable selection.
final class ExplorerBrowser: NSView {
    let viewport = FilePaneViewport()
    let parentColumn = DirectoryColumn(label: "上级目录")
    let inspector = FileInspector()
    let pathBar = ExplorerPathBar()
    weak var desk: ApplicationDesk?
    var onNavigate: ((URL, URL?) -> Void)?
    private(set) var showsParent = BrowserLayout.current.parent
    private(set) var showsInspector = BrowserLayout.current.preview
    private var wantsParent = false
    private var current: URL?

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(viewport); addSubview(parentColumn); addSubview(inspector); addSubview(pathBar)
        parentColumn.onPick = { [weak self] entry in
            guard let self, entry.url != self.current else { return }
            if entry.isBrowsableDirectory { self.onNavigate?(entry.url, nil) }
            else { self.onNavigate?(entry.url.deletingLastPathComponent(), entry.url) }
        }
        inspector.contents.onPick = { [weak self] entry in
            self?.onNavigate?(entry.url.deletingLastPathComponent(), entry.url)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func toggleParent() { showsParent.toggle() }
    func toggleInspector() { showsInspector.toggle() }

    func update(directory: URL, entries: [FileEntry], selection: [FileEntry], hidden: Bool, filter: String,
                available: Bool, loaded: Bool, generation: Int, actions: [String: NSButton], suspended: Bool, showingDesk: Bool) {
        current = directory
        wantsParent = !suspended && showsParent && directory.path != "/"
        inspector.isHidden = suspended || !showsInspector
        viewport.isHidden = showingDesk
        needsLayout = true
        parentColumn.table.isEnabled = available
        if !wantsParent { parentColumn.reset() }
        else if loaded && available {
            parentColumn.load(directory.deletingLastPathComponent(), highlight: directory, hidden: hidden, generation: generation)
        }
        if inspector.isHidden || !loaded { inspector.reset() }
        else if available {
            inspector.show(directory: directory, entries: entries, selected: selection, hidden: hidden, filter: filter, generation: generation)
        }
        inspector.updateActions(actions, hasSelection: !selection.isEmpty, available: available && loaded)
    }

    override func layout() {
        super.layout()
        let width = bounds.width, height = bounds.height
        // The sidebar can be dragged to 330 pt even in an 820 pt window.
        parentColumn.isHidden = !wantsParent || (!inspector.isHidden && width < 550)
        let left = parentColumn.isHidden ? 0 : min(258, max(155, floor(width * 0.24)))
        let right = inspector.isHidden ? 0 : min(320, max(200, floor(width * 0.27)))
        let space = max(0, width - 220)
        let preview = min(right, space), parent = min(left, space - preview)
        let bar = pathBar.isHidden ? 0 : ExplorerPathBar.height
        pathBar.frame = NSRect(x: 0, y: 0, width: width - preview, height: bar)
        let content = NSRect(x: 0, y: bar, width: width - preview, height: max(0, height - bar))
        desk?.frame = content
        parentColumn.frame = NSRect(x: 0, y: bar, width: parent, height: content.height)
        viewport.frame = NSRect(x: parent, y: bar, width: max(0, width - parent - preview), height: content.height)
        inspector.frame = NSRect(x: width - preview, y: 0, width: preview, height: height)
    }
}

/// The user can browse one level in either direction without launching files.
final class DirectoryColumn: NSView, NSTableViewDelegate, NSTableViewDataSource {
    var showExtensions = true {
        didSet {
            guard oldValue != showExtensions, !items.isEmpty else { return }
            table.reloadData(forRowIndexes: IndexSet(items.indices), columnIndexes: IndexSet(integer: 0))
        }
    }
    private struct Request: Equatable {
        let url: URL, highlight: URL?, hidden: Bool, generation: Int
    }
    private var request: Request?
    private var ticket = 0
    private let queue = OperationQueue()
    private let heading = NSTextField(labelWithString: "")
    private let note = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    let table = NSTableView()
    private(set) var items: [FileEntry] = []
    var onPick: ((FileEntry) -> Void)?
    var onCount: ((Int) -> Void)?
    override var isFlipped: Bool { true }

    init(label: String) {
        super.init(frame: .zero)
        wantsLayer = true; layer?.masksToBounds = true
        queue.maxConcurrentOperationCount = 2; queue.qualityOfService = .userInitiated
        heading.font = .systemFont(ofSize: 12, weight: .semibold)
        heading.lineBreakMode = .byTruncatingMiddle
        note.font = .systemFont(ofSize: 12); note.textColor = .secondaryLabelColor; note.alignment = .center
        let column = NSTableColumn(identifier: .init("entry")); column.minWidth = 1
        table.addTableColumn(column); table.headerView = nil; table.rowHeight = 27
        table.style = .plain; table.intercellSpacing = .zero; table.focusRingType = .none
        table.setAccessibilityLabel(label); table.delegate = self; table.dataSource = self
        table.target = self; table.action = #selector(pick)
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        addSubview(heading); addSubview(scroll); addSubview(note)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { queue.cancelAllOperations() }

    override func layout() {
        super.layout()
        let inset = request?.highlight != nil ? CGFloat(10) : 4
        heading.frame = NSRect(x: inset, y: 6, width: max(0, bounds.width - 2 * inset), height: 18)
        scroll.frame = NSRect(x: 0, y: 30, width: max(0, bounds.width - 1), height: max(0, bounds.height - 30))
        note.frame = NSRect(x: 0, y: 44, width: bounds.width, height: 18)
        if scroll.contentSize.width > 0 { table.tableColumns[0].width = scroll.contentSize.width }
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill(); bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 29, width: bounds.width, height: 1).fill()
        if request?.highlight != nil { NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill() }
    }
    func reset() {
        guard request != nil || !items.isEmpty else { return }
        ticket &+= 1; queue.cancelAllOperations(); request = nil; items = []; table.reloadData()
        heading.stringValue = ""; heading.toolTip = nil; note.stringValue = ""; note.toolTip = nil
    }
    func showRecent(_ entries: [FileEntry]) {
        reset()
        // Bounded shortlist: do not sort the directory again or touch the disk.
        for entry in entries where !entry.isDirectory && !entry.isSymbolicLink && entry.modified != .distantPast {
            if items.count == 5, entry.modified <= items[4].modified { continue }
            let index = items.firstIndex { $0.modified < entry.modified } ?? items.endIndex
            items.insert(entry, at: index)
            if items.count > 5 { items.removeLast() }
        }
        heading.stringValue = "最近修改"; note.isHidden = true
        table.reloadData(); if !items.isEmpty { table.scrollRowToVisible(0) }
    }
    func load(_ url: URL, highlight: URL? = nil, hidden: Bool, generation: Int) {
        let key = Request(url: url, highlight: highlight, hidden: hidden, generation: generation)
        guard request != key else { return }
        reset(); request = key; needsLayout = true; needsDisplay = true
        heading.stringValue = highlight == nil ? "包含项目" : (url.path == "/" ? "这台 Mac" : url.lastPathComponent)
        heading.toolTip = url.path
        note.isHidden = false; note.stringValue = "正在读取…"
        let id = ticket
        queue.addOperation { [weak self] in
            let result = Result { try FileService().entries(at: url, showHidden: hidden) }
            DispatchQueue.main.async {
                guard let self, self.ticket == id, self.request == key else { return }
                switch result {
                case .success(let entries):
                    self.items = entries; self.table.reloadData()
                    self.note.isHidden = !entries.isEmpty; self.note.stringValue = "此文件夹为空"
                    if let highlight, let row = entries.firstIndex(where: { $0.url == highlight }) {
                        self.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                        self.table.scrollRowToVisible(row)
                    } else if !entries.isEmpty { self.table.scrollRowToVisible(0) }
                    self.onCount?(entries.count)
                case .failure(let error):
                    self.note.stringValue = "无法读取此文件夹"; self.note.toolTip = error.localizedDescription
                }
            }
        }
    }
    @objc private func pick() {
        let index = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard table.isEnabled, items.indices.contains(index) else { return }
        onPick?(items[index])
    }
    func numberOfRows(in tableView: NSTableView) -> Int { items.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { ExplorerSidebarRow() }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let entry = items[row]
        let cell = tableView.makeView(withIdentifier: .init("entry"), owner: self) as? ColumnCell ?? ColumnCell()
        cell.configure(entry, showExtensions: showExtensions); return cell
    }
}

private final class ColumnCell: NSTableCellView {
    let arrow = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)!)
    override init(frame: NSRect) {
        super.init(frame: frame)
        let label = NSTextField(labelWithString: ""), icon = NSImageView()
        identifier = .init("entry"); textField = label; imageView = icon
        textField?.lineBreakMode = .byTruncatingMiddle; textField?.font = .systemFont(ofSize: 12.5)
        arrow.contentTintColor = .tertiaryLabelColor
        addSubview(icon); addSubview(label); addSubview(arrow)
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(_ entry: FileEntry, showExtensions: Bool) {
        textField?.stringValue = entry.displayName(showExtensions: showExtensions)
        textField?.setAccessibilityLabel(entry.name)
        toolTip = entry.url.path; arrow.isHidden = !entry.isBrowsableDirectory
        imageView?.image = entry.isBrowsableDirectory ? ExplorerStyle.folderIcon : NSWorkspace.shared.icon(for: UTType(filenameExtension: entry.url.pathExtension) ?? .data)
    }
    override func layout() {
        super.layout()
        imageView?.frame = NSRect(x: 9, y: bounds.midY - 8.5, width: 17, height: 17)
        textField?.frame = NSRect(x: 32, y: bounds.midY - 8.5, width: max(0, bounds.width - 52), height: 17)
        arrow.frame = NSRect(x: bounds.width - 16, y: bounds.midY - 5, width: 8, height: 10)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class FileInspector: NSView {
    var showExtensions = true {
        didSet {
            contents.showExtensions = showExtensions
            recent.showExtensions = showExtensions
            if let selection = snapshot?.selection, selection.count == 1 { showName(selection[0]) }
        }
    }

    private func showName(_ item: FileEntry) {
        name.stringValue = QuickAccessStore.shared.presetTitle(for: item.url) ?? item.displayName(showExtensions: showExtensions)
        name.toolTip = item.name
    }

    private struct Snapshot: Equatable {
        let directory: URL, selection: [FileEntry], hidden: Bool, filter: String, generation: Int
    }
    private var snapshot: Snapshot?
    private let queue = OperationQueue()
    private var request: QLThumbnailGenerator.Request?
    private var ticket = UUID()
    private let image = NSImageView()
    private let excerpt = NSTextField(wrappingLabelWithString: "")
    private let name = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let separator = NSBox()
    private var details: [(NSTextField, NSTextField)] = []
    private var tools: [(String, NavigationButton)] = []
    private var breakdown: SelectionBreakdown?
    let contents = DirectoryColumn(label: "文件夹内容")
    let recent = DirectoryColumn(label: "最近修改")
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true; layer?.masksToBounds = true
        queue.maxConcurrentOperationCount = 2; queue.qualityOfService = .userInitiated
        image.imageScaling = .scaleProportionallyUpOrDown
        name.font = .systemFont(ofSize: 15, weight: .semibold)
        subtitle.font = .systemFont(ofSize: 12); subtitle.textColor = .secondaryLabelColor
        for field in [name, subtitle] { field.alignment = .center; field.lineBreakMode = .byTruncatingMiddle }
        separator.boxType = .separator
        excerpt.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        excerpt.lineBreakMode = .byCharWrapping; excerpt.isHidden = true
        excerpt.setAccessibilityLabel("文本预览")
        contents.isHidden = true
        contents.onCount = { [weak self] count in self?.subtitle.stringValue = "文件夹 · \(count) 个项目" }
        recent.isHidden = true
        for child in [image, excerpt, name, subtitle, contents, separator, recent] as [NSView] { addSubview(child) }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit {
        queue.cancelAllOperations()
        if let request { QLThumbnailGenerator.shared.cancel(request) }
    }

    func configureActions(controller: ExplorerWindowController) {
        typealias Page = ExplorerWindowController
        let commands: [(String, String, String, Selector)] = [
            ("cut", "scissors", "剪切", #selector(Page.cutSelected)),
            ("copy", "doc.on.doc", "复制", #selector(Page.copySelected)),
            ("paste", "doc.on.clipboard", "粘贴到当前目录", #selector(Page.pasteFiles)),
            ("rename", "pencil", "重命名", #selector(Page.renameSelected)),
            ("path", "link", "复制路径", #selector(Page.copyPath)),
            ("quick", "eye", "快速查看", #selector(Page.quickLookSelected)),
            ("tab", "plus.square.on.square", "在新标签页中打开", #selector(Page.openSelectedInNewTab))
        ]
        for (key, symbol, label, action) in commands {
            let button = NavigationButton()
            button.configure(symbol, label: label, help: label, target: controller, action: action)
            button.tint = ExplorerStyle.symbolColor(symbol)
            tools.append((key, button)); addSubview(button)
        }
    }

    func updateActions(_ actions: [String: NSButton], hasSelection: Bool, available: Bool) {
        contents.table.isEnabled = available
        recent.table.isEnabled = available
        for (key, button) in tools {
            let enabled = actions[key]?.isEnabled ?? hasSelection
            switch key {
            case "path": button.isHidden = hasSelection
            case "paste": if available { button.isHidden = !enabled }
            case "rename": button.isHidden = snapshot?.selection.count != 1
            case "tab": button.isHidden = !hasSelection || snapshot?.selection.count != 1 || contents.isHidden
            case "quick": button.isHidden = !hasSelection || !contents.isHidden
            default: button.isHidden = !hasSelection
            }
            if snapshot == nil { button.isHidden = true }
            button.isEnabled = available && enabled
        }
        needsLayout = true
    }

    func reset() {
        guard snapshot != nil else { return }
        ticket = UUID(); queue.cancelAllOperations()
        if let request { QLThumbnailGenerator.shared.cancel(request); self.request = nil }
        snapshot = nil; contents.reset(); contents.isHidden = true
        recent.reset(); recent.isHidden = true
        image.image = nil; image.isHidden = false; excerpt.isHidden = true; excerpt.stringValue = ""
        name.stringValue = ""; name.toolTip = nil; subtitle.stringValue = ""
        details.forEach { $0.0.removeFromSuperview(); $0.1.removeFromSuperview() }; details.removeAll()
        breakdown?.removeFromSuperview(); breakdown = nil
    }

    func show(directory: URL, entries: [FileEntry], selected: [FileEntry], hidden: Bool, filter: String, generation: Int) {
        let next = Snapshot(directory: directory, selection: selected, hidden: hidden, filter: filter, generation: generation)
        guard snapshot != next else { return }
        let changed = snapshot?.selection != selected || snapshot?.directory != directory
        reset(); snapshot = next
        let location = directory.path == "/" ? "这台 Mac" : directory.pathComponents.filter { $0 != "/" }.suffix(2).joined(separator: "  ›  ")
        if selected.count == 1, let item = selected.first {
            showName(item)
            subtitle.stringValue = item.isDirectory ? item.kind : "\(item.kind) · \(Self.size(item.size))"
            if item.isBrowsableDirectory && !item.isSymbolicLink {
                image.image = ExplorerStyle.folderIcon
                contents.isHidden = false; contents.load(item.url, hidden: hidden, generation: generation)
            } else {
                image.image = NSWorkspace.shared.icon(for: UTType(filenameExtension: item.url.pathExtension) ?? .data)
                preview(item)
                addDetail("位置", location, help: directory.path)
                addDetail("修改日期", item.modified == .distantPast ? "—" : Self.date.string(from: item.modified))
                addDetail("添加日期", item.added.map(Self.date.string(from:)) ?? "—")
            }
        } else {
            let empty = selected.isEmpty, items = empty ? entries : selected
            let folders = items.filter(\.isBrowsableDirectory).count
            let bytes = items.lazy.filter { !$0.isDirectory && !$0.isSymbolicLink }.reduce(Int64(0)) { $0 + $1.size }
            image.image = empty ? ExplorerStyle.folderIcon : NSImage(named: NSImage.multipleDocumentsName)
            let title = directory.path == "/" ? "这台 Mac" : QuickAccessStore.shared.presetTitle(for: directory) ?? directory.lastPathComponent
            name.stringValue = empty ? title : "已选择 \(items.count) 项"
            name.toolTip = name.stringValue
            subtitle.stringValue = empty ? (filter.isEmpty ? "\(items.count) 个项目" : "匹配 \(items.count) 项") : "来自 \(title)"
            if empty { recent.showRecent(items) }
            if !items.isEmpty {
                let chart = SelectionBreakdown(files: items.count - folders, folders: folders)
                breakdown = chart; addSubview(chart)
            }
            addDetail("位置", location, help: directory.path)
            addDetail("文件合计", Self.size(bytes), help: "仅合计当前层的普通文件，不含文件夹、文件包和符号链接")
        }
        needsLayout = true
        if changed { ExplorerMotion.reveal(image, distance: 6) }
    }
    private static let date: DateFormatter = {
        let date = DateFormatter(); date.dateFormat = "yyyy/MM/dd HH:mm"; return date
    }()
    private static func size(_ bytes: Int64) -> String {
        bytes < 1000 ? "\(bytes) 字节" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    private func preview(_ item: FileEntry) {
        let id = ticket, url = item.url
        queue.addOperation { [weak self] in
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
            let local = !item.isSymbolicLink && info?.isRegularFile == true &&
                (info?.isUbiquitousItem != true || info?.ubiquitousItemDownloadingStatus != .notDownloaded)
            let type = UTType(filenameExtension: url.pathExtension)
            var text: String?
            if local, type?.conforms(to: .plainText) == true || ["md", "json", "csv", "log", "yaml", "xml"].contains(url.pathExtension.lowercased()),
               let handle = try? FileHandle(forReadingFrom: url) {
                defer { try? handle.close() }
                if let data = try? handle.read(upToCount: 4096), !data.contains(0) {
                    text = String(decoding: data, as: UTF8.self)
                }
            }
            let excerptText = text
            DispatchQueue.main.async {
                guard let self, self.ticket == id else { return }
                self.image.image = icon
                guard local else { return }
                if let excerptText, !excerptText.isEmpty {
                    self.excerpt.stringValue = excerptText; self.excerpt.isHidden = false; self.image.isHidden = true
                    ExplorerMotion.reveal(self.excerpt, distance: 5)
                    return
                }
                let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 300, height: 260),
                    scale: self.window?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
                self.request = request
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
                    DispatchQueue.main.async {
                        guard let self, self.ticket == id else { return }
                        self.request = nil
                        if let representation { self.image.image = representation.nsImage }
                    }
                }
            }
        }
    }
    private func addDetail(_ label: String, _ value: String, help: String? = nil) {
        let key = NSTextField(labelWithString: label), field = NSTextField(labelWithString: value)
        key.font = .systemFont(ofSize: 11.5); key.textColor = .secondaryLabelColor; key.toolTip = help
        field.font = .systemFont(ofSize: 11.5); field.lineBreakMode = .byTruncatingMiddle
        field.toolTip = help ?? value; field.alignment = .right
        addSubview(key); addSubview(field); details.append((key, field))
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill(); bounds.fill()
        NSColor.separatorColor.setFill(); NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
    }
    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height, width = max(0, w - 28)
        let artwork: CGFloat
        if !contents.isHidden { artwork = min(94, floor(h * 0.17)) }
        else if snapshot?.selection.count != 1 { artwork = min(116, floor(h * 0.18)) }
        else { artwork = min(max(68, floor(h * 0.36)), min(width, 254)) }
        image.frame = NSRect(x: 14, y: 18, width: width, height: artwork)
        excerpt.frame = image.frame
        name.frame = NSRect(x: 12, y: image.frame.maxY + 10, width: max(0, w - 24), height: 21)
        subtitle.frame = NSRect(x: 12, y: name.frame.maxY + 3, width: name.frame.width, height: 17)
        let buttons = tools.map(\.1).filter { !$0.isHidden }
        let spacing = min(42, floor(width / CGFloat(max(1, buttons.count))))
        let start = floor((w - CGFloat(buttons.count) * spacing) * 0.5)
        for (index, button) in buttons.enumerated() {
            button.frame = NSRect(x: start + spacing * CGFloat(index) + (spacing - 34) * 0.5, y: subtitle.frame.maxY + 8, width: 34, height: 30)
        }
        var top = subtitle.frame.maxY + 52
        contents.frame = NSRect(x: 8, y: top, width: max(0, w - 16), height: max(0, h - top - 8))
        separator.isHidden = !contents.isHidden
        separator.frame = NSRect(x: 14, y: top, width: width, height: 1); top += 13
        if let breakdown {
            breakdown.frame = NSRect(x: 14, y: top, width: width, height: 33); top += 46
        }
        for (key, value) in details {
            key.frame = NSRect(x: 14, y: top, width: 50, height: 18)
            value.frame = NSRect(x: 66, y: top, width: max(0, w - 80), height: 18)
            top += 25
        }
        top += 8
        recent.frame = NSRect(x: 8, y: top, width: max(0, w - 16), height: max(0, h - top - 8))
        recent.isHidden = recent.items.isEmpty || recent.frame.height < 57
    }
}
