import AppKit
import ExplorerCore
import Darwin

final class SidebarNode {
    let title: String
    let url: URL?
    let symbol: String
    let group: Bool
    let fileShortcut: Bool
    let volume: MountedVolume?
    var children: [SidebarNode]?
    var isLoading = false
    var loadGeneration = UUID()
    var loadFailed = false
    func invalidate() {
        loadGeneration = UUID(); isLoading = false; loadFailed = false; children = nil
    }
    init(_ title: String, url: URL? = nil, symbol: String = "folder", group: Bool = false, children: [SidebarNode]? = nil, volume: MountedVolume? = nil, fileShortcut: Bool = false) {
        self.title = title; self.url = url; self.symbol = symbol; self.group = group; self.children = children
        self.volume = volume; self.fileShortcut = fileShortcut
    }
}

final class ExplorerTable: NSTableView {
    weak var explorer: ExplorerWindowController?
    private var lastViewportWidth: CGFloat = -1
    private var compact: Bool?
    override func layout() {
        if let width = enclosingScrollView?.contentView.bounds.width, let name = tableColumns.first,
           width > 0, abs(width - lastViewportWidth) > 0.5 {
            lastViewportWidth = width
            let narrow = width < 690
            if compact != narrow {
                compact = narrow
                for column in tableColumns where ["modified", "added"].contains(column.identifier.rawValue) {
                    if column.width == 120 || column.width == 96 { column.width = narrow ? 96 : 120 }
                }
            }
            // Keep the sorted column a little longer when side panes compete for space.
            let order = ["size", "modified", "kind", "added"]
            let key = sortDescriptors.first?.key
            var free = width - 220 - intercellSpacing.width
            for id in order.filter({ $0 == key }) + order.filter({ $0 != key }) {
                guard let column = tableColumns.first(where: { $0.identifier.rawValue == id }) else { continue }
                let cost = column.width + intercellSpacing.width
                let hide = free < cost
                if column.isHidden != hide { column.isHidden = hide }
                if !hide { free -= cost }
            }
            name.width = max(name.minWidth, free + 220)
        }
        super.layout()
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        explorer?.beginNameClick(event, in: self)
        if event.clickCount == 2, event.modifierFlags.intersection([.option, .shift, .control, .command]).isEmpty {
            let index = row(at: convert(event.locationInWindow, from: nil))
            if index >= 0 { explorer?.openFileItem(at: index, in: self); return }
        }
        let previous = selectedRow
        super.mouseDown(with: event)
        if event.clickCount == 1 && selectedRow != previous { explorer?.selectionFeedback() }
        explorer?.finishTrackedClickIfReleased(event, in: self)
    }
    override func mouseUp(with event: NSEvent) {
        let previous = selectedRow
        super.mouseUp(with: event)
        if event.clickCount == 1 && selectedRow != previous { explorer?.selectionFeedback() }
        explorer?.finishNameClick(at: event.locationInWindow, in: self)
    }
    override func mouseDragged(with event: NSEvent) {
        explorer?.cancelClickRename()
        super.mouseDragged(with: event)
    }
    override func canDragRows(with rowIndexes: IndexSet, at mouseDownPoint: NSPoint) -> Bool {
        explorer?.canDragFiles(at: rowIndexes) == true && super.canDragRows(with: rowIndexes, at: mouseDownPoint)
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        explorer?.clearFileDrop()
    }
    override func keyDown(with event: NSEvent) {
        if explorer?.handleKey(event) == true { return }
        let previous = selectedRow
        super.keyDown(with: event)
        if !event.isARepeat && selectedRow != previous { explorer?.selectionFeedback() }
    }
    @objc func copy(_ sender: Any?) { explorer?.copySelected() }
    @objc func cut(_ sender: Any?) { explorer?.cutSelected() }
    @objc func paste(_ sender: Any?) { explorer?.pasteFiles() }
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        if row >= 0, !selectedRowIndexes.contains(row) { selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        else if row < 0 { deselectAll(nil) }
        return explorer?.contextMenu(clickedRow: row)
    }
}

final class ExplorerWindowController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate, NSMenuItemValidation {
    private let service = FileService()
    private let archiveService: ArchiveService
    private var archiveCancellation: ArchiveCancellation?
    private let archiveCancel = ExplorerButton(title: "取消", target: nil, action: nil)
    private var alertButtons: [ExplorerButtonFeedback] = []
    private let archiveProgress = NSProgressIndicator()
    private let clipboard: ExplorerClipboard
    private var clipboardObserver: NSObjectProtocol?
    weak var group: ExplorerTabGroup?
    var manager: ExplorerWindowManager? { group?.manager }
    var window: NSWindow? { view.window }
    lazy var fileCommands = makeFileCommands()
    var loadedFolder: URL? { didLoadDirectory ? current : nil }
    var tabTitle = ""
    let tabSlot = NSView()
    private var pendingError: (String, String)?
    private var history: NavigationHistory
    private var entries: [FileEntry] = []
    private var directoryEntries: [FileEntry] = []
    private struct FolderViewState {
        var selection: [URL]
        var origin: NSPoint
        var mode: FileDisplayMode = .details
    }
    private var folderStates: [URL: FolderViewState] = [:]
    private var loadingURL: URL?
    private var loadNotice: DispatchWorkItem?
    private var filterWork: DispatchWorkItem?
    private var displayedFilter = ""
    private let directoryQueue: OperationQueue = {
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 2; queue.qualityOfService = .userInitiated
        return queue
    }()
    private let sidebarQueue: OperationQueue = {
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 2; queue.qualityOfService = .userInitiated
        return queue
    }()
    private let iconQueue: OperationQueue = {
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 2; queue.qualityOfService = .utility
        return queue
    }()
    private let icons = NSCache<NSString, NSImage>()
    private var pendingIcons: Set<String> = []
    private var openingURLs: Set<URL> = []
    private var showHidden = explorerDefaults.bool(forKey: "showHidden")
    private var showExtensions = true
    private var sort: FileSort = .name
    private var ascending = true
    private var loadingGeneration = 0
    private var fileOperationInProgress = false
    private var resolvedDirectory: String
    private var departedVolume: MountedVolume?
    private var busy: Bool { showingDesk || fileOperationInProgress || departedVolume != nil || volumes.pendingVolume(at: resolvedDirectory) != nil }
    private weak var responderBeforeBusy: NSResponder?
    private var watcher: DispatchSourceFileSystemObject?
    private var watchRefresh: DispatchWorkItem?
    private let files = NSView()
    private let browser = ExplorerBrowser()
    private let pathConfirmation = PathCopyConfirmation()
    private let columnsButton = NavigationButton()
    private let previewButton = NavigationButton()
    private let newButton = NavigationButton()
    private var ribbonExpanded = BrowserLayout.current.expandedCommands
    private let catalog: ApplicationCatalog
    private lazy var appsNode = SidebarNode("应用程序", url: catalog.applications, symbol: "square.grid.2x2")
    private var fileBars: [NSView] = []
    private var desk: ApplicationDesk?
    private var deskReturnPosition: (folder: URL, mode: FileDisplayMode, origin: NSPoint)?
    var showingDesk: Bool { desk?.isHidden == false }
    private let table = ExplorerTable()
    private let grid = ExplorerFileGrid()
    private let gridScroll = NSScrollView()
    private var displayMode = FileDisplayMode.details
    private var layoutButtons: [LayoutChoiceButton] = []
    private let layoutPicker = ExplorerPopUpButton(frame: .zero, pullsDown: false)
    private var fileView: NSView { displayMode == .details ? table : grid }
    private var selectedIndexes: IndexSet {
        displayMode == .details ? table.selectedRowIndexes : IndexSet(grid.selectionIndexPaths.map(\.item))
    }
    private let outline = ExplorerOutline()
    private let breadcrumb = BreadcrumbAddressView()
    private var address: NSTextField { breadcrumb.editor }
    private let search = ExplorerSearchField()
    private let status = NSTextField(labelWithString: "")
    private let activity = NSTextField(labelWithString: "")
    private let activityIcon = NSImageView()
    private enum ActivityKind {
        case info, working, rename, cut, copy, paste, success, failure
        var icon: (symbol: String, color: NSColor) {
            switch self {
            case .info: return ("info.circle", .secondaryLabelColor)
            case .working: return ("clock", .systemBlue)
            case .rename: return ("pencil", .systemOrange)
            case .cut: return ("scissors", .systemOrange)
            case .copy: return ("doc.on.doc", .systemBlue)
            case .paste: return ("doc.on.clipboard", .systemOrange)
            case .success: return ("checkmark.circle.fill", .systemGreen)
            case .failure: return ("exclamationmark.circle.fill", .systemRed)
            }
        }
    }
    private var activityKind: ActivityKind?
    private var notice: (text: String, kind: ActivityKind)?
    private var clearNotice: DispatchWorkItem?
    private var operation = ""
    private var reading = false
    private var closingDuringOperation = false
    private var ejectingName: String?
    private var readFailure: String?
    private let emptyLabel = ExplorerEmptyFolderLabel(wrappingLabelWithString: "")
    private let back = NavigationButton()
    private let forward = NavigationButton()
    private let up = NavigationButton()
    private var actionButtons: [String: NSButton] = [:]
    private let ribbon = NSStackView()
    private let homeRibbon = NSStackView()
    private let viewRibbon = NSStackView()
    private var ribbonTabs: [RibbonTabButton] = []
    private let underline = RibbonUnderline()
    private let hiddenButton = ExplorerButton(checkboxWithTitle: "显示隐藏项目", target: nil, action: nil)
    private let extensionsButton = ExplorerButton(checkboxWithTitle: "显示所有文件扩展名", target: nil, action: nil)
    private var roots: [SidebarNode] = []
    private let quickRoot = SidebarNode("快速访问", group: true, children: [])
    private let quickAccess: QuickAccessStore
    private var quickObserver: NSObjectProtocol?
    private var fileDrag: FilePaneDrag?
    private var highlightedFileDestination: URL?
    private weak var dropPulse: NSView?
    private weak var dropIcon: NSImageView?
    private var dragCache: (sequence: Int, changeCount: Int, payload: QuickAccessDrag?)?
    private var didLoadDirectory = false
    private var renameTarget: URL?
    private var renameIssue: String?
    private weak var renameField: NSTextField?
    private var renameAfterLoad: URL?
    private var clickRename: DispatchWorkItem?
    private var namePress: (url: URL, point: NSPoint)?
    private var deferredRefresh = false
    private var inputMonitor: Any?
    private var externalNode: SidebarNode?
    private let volumes = ExplorerVolumes.shared

    init(initial: URL, clipboard: ExplorerClipboard = .shared, archiveService: ArchiveService = ArchiveService(), quickAccess: QuickAccessStore = .shared,
         catalog: ApplicationCatalog = ApplicationCatalog()) {
        self.catalog = catalog
        self.quickAccess = quickAccess
        self.clipboard = clipboard
        self.archiveService = archiveService
        resolvedDirectory = initial.path
        history = NavigationHistory(initial)
        super.init(nibName: nil, bundle: nil)
        view = ExplorerGlassCanvas(frame: NSRect(x: 0, y: 0, width: 1180, height: 760))
        tabTitle = folderName
        setupUI()
        volumes.observe(self)
        quickObserver = NotificationCenter.default.addObserver(forName: QuickAccessStore.didChange, object: quickAccess, queue: .main) { [weak self] note in
            if let change = note.userInfo?["change"] as? QuickAccessStore.Change { self?.updateQuickAccess(change) }
        }
        clipboardObserver = NotificationCenter.default.addObserver(forName: ExplorerClipboard.didChange, object: clipboard, queue: .main) { [weak self] _ in
            self?.notice = nil
            self?.pathConfirmation.dismiss()
            self?.reloadPreservingSelection(); self?.updateState()
        }
        inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
            guard let self, let window = self.window else { return event }
            if event.type == .leftMouseDown, event.window?.sheetParent === window {
                self.alertButtons.forEach { $0.highlightIfHit(event) }
            }
            guard event.window === window else { return event }
            self.cancelClickRename()
            self.finishArrival()
            guard event.type == .keyDown, window.attachedSheet == nil else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let modifiers = flags.intersection([.command, .control, .option, .shift])
            let key = event.charactersIgnoringModifiers?.lowercased()
            if modifiers.contains(.command) {
                // A disabled close command must not fall through to SwiftUI's Close Window.
                if modifiers == .command, key == "w" {
                    if !event.isARepeat { self.closeFolderTab(nil) }
                    return nil
                }
                if self.fileCommands.performKeyEquivalent(with: event) { return nil }
            }
            if modifiers == [.command, .shift], key == "a" {
                self.showApplicationDesk(); return nil
            }
            if modifiers == [.command, .option], key == "c", self.canUsePathShortcut {
                self.copyPath(); return nil
            }
            if self.showingDesk, let desk = self.desk {
                if (window.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }
                if event.keyCode == 53 || (modifiers == .option && event.keyCode == 123) {
                    desk.escape(); return nil
                }
                if event.keyCode == 96 { desk.refresh(); return nil }
                if modifiers == .control && key == "f" { desk.focusSearch(); return nil }
            }
            if (flags.contains(.option) && key == "d") || (flags.contains(.control) && key == "l") {
                self.focusAddress(); return nil
            }
            if flags.contains(.control) && flags.contains(.shift) && key == "n" {
                self.newFolder(); return nil
            }
            if modifiers == .control {
                if key == "t" { self.newFolderTab(nil); return nil }
                if key == "n" { self.newWindow(); return nil }
                if key == "w" { self.closeFolderTab(nil); return nil }
            }
            if event.keyCode == 48, modifiers == .control || modifiers == [.control, .shift],
               let group = self.group, group.pages.count > 1 {
                group.cycle(by: modifiers.contains(.shift) ? -1 : 1); return nil
            }
            if flags.contains(.option) && event.keyCode == 36 && self.renameTarget == nil {
                self.showProperties(); return nil
            }
            return event
        }
        load(initial)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    deinit {
        watchRefresh?.cancel(); watcher?.cancel(); loadNotice?.cancel(); filterWork?.cancel()
        directoryQueue.cancelAllOperations(); sidebarQueue.cancelAllOperations(); iconQueue.cancelAllOperations()
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        if let quickObserver { NotificationCenter.default.removeObserver(quickObserver) }
        if let clipboardObserver { NotificationCenter.default.removeObserver(clipboardObserver) }
    }
    var current: URL { history.current }
    var folderName: String {
        if showingDesk { return "应用工作台" }
        return current.path == "/" ? "Macintosh HD" : current.path == "/Applications" ? "应用程序" : current.lastPathComponent
    }
    private var selected: [FileEntry] { selectedIndexes.compactMap { entries.indices.contains($0) ? entries[$0] : nil } }

    var previewSelection: [URL] {
        guard group?.selected === self, let window, window.attachedSheet == nil, !busy, renameTarget == nil,
              didLoadDirectory, loadingURL == nil || loadingURL == current else { return [] }
        return selected.map(\.url)
    }

    @objc func quickLookSelected() { manager?.quickLook.toggle(from: self) }

    func moveQuickLookSelection(with event: NSEvent) { fileView.keyDown(with: event) }

    private func setupUI() {
        let content = view as! ExplorerGlassCanvas
        let outer = NSStackView(); outer.orientation = .vertical; outer.spacing = 0; outer.alignment = .leading
        outer.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(outer)
        NSLayoutConstraint.activate([outer.leadingAnchor.constraint(equalTo: content.leadingAnchor), outer.trailingAnchor.constraint(equalTo: content.trailingAnchor), outer.topAnchor.constraint(equalTo: content.topAnchor), outer.bottomAnchor.constraint(equalTo: content.bottomAnchor)])

        let titleBand = NSStackView(); titleBand.spacing = 6
        titleBand.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 12)
        titleBand.addArrangedSubview(tabSlot)
        outer.addArrangedSubview(titleBand); fullWidth(titleBand, in: outer)
        tabSlot.heightAnchor.constraint(equalToConstant: FolderTabStrip.height).isActive = true

        let tabs = NSStackView(); tabs.spacing = 0; tabs.alignment = .centerY
        let file = NavigationButton()
        file.configure("folder", label: "选择文件夹", help: "选择文件夹（⌘O）", target: self, action: #selector(chooseFolder))
        actionButtons["choose"] = file
        for (index, title) in ["主页", "查看"].enumerated() {
            let tab = RibbonTabButton(title: title, target: self, action: #selector(tabChanged(_:)))
            tab.isBordered = false; tab.tag = index; tab.state = ribbonExpanded && index == 0 ? .on : .off
            tab.toolTip = "展开或收起\(title)功能区"; tab.setAccessibilityLabel(title)
            tab.setButtonType(.pushOnPushOff)
            tab.widthAnchor.constraint(equalToConstant: 56).isActive = true
            tab.heightAnchor.constraint(equalToConstant: 30).isActive = true
            ribbonTabs.append(tab); tabs.addArrangedSubview(tab)
        }
        titleBand.addArrangedSubview(tabs)
        content.addSurface(radius: 16, insetX: -2, insetY: -1) { [weak tabs] in [tabs].compactMap { $0 } }
        let apps = RibbonButton(title: "应用工作台", target: self, action: #selector(showApplicationDesk))
        apps.symbolName = "square.grid.2x2.fill"; apps.isBordered = false; apps.updateLabel()
        apps.toolTip = "应用工作台（⌘⇧A）"; apps.setAccessibilityLabel("应用工作台")
        apps.widthAnchor.constraint(equalToConstant: 105).isActive = true
        apps.heightAnchor.constraint(equalToConstant: 26).isActive = true
        titleBand.addArrangedSubview(apps); actionButtons["desk"] = apps
        let commands = NavigationButton()
        commands.configure("ellipsis.circle", label: "文件操作", help: "文件操作与显示选项", target: self, action: #selector(showFileCommands(_:)))
        titleBand.addArrangedSubview(commands)
        underline.translatesAutoresizingMaskIntoConstraints = false
        tabs.addSubview(underline)
        NSLayoutConstraint.activate([
            underline.widthAnchor.constraint(equalToConstant: 28), underline.heightAnchor.constraint(equalToConstant: 2),
            underline.bottomAnchor.constraint(equalTo: tabs.bottomAnchor, constant: -1)
        ])
        underline.follow(ribbonTabs[0])
        underline.isHidden = !ribbonExpanded

        ribbon.orientation = .vertical; ribbon.alignment = .leading; ribbon.spacing = 0
        homeRibbon.spacing = 6; homeRibbon.alignment = .centerY
        homeRibbon.edgeInsets = NSEdgeInsets(top: 2, left: 10, bottom: 2, right: 10)
        homeRibbon.addArrangedSubview(commandGroup([
            [("剪切", "scissors", #selector(cutSelected), "cut", 76), ("复制", "doc.on.doc", #selector(copySelected), "copy", 76),
             ("粘贴", "doc.on.clipboard", #selector(pasteFiles), "paste", 76), ("重命名", "pencil", #selector(renameSelected), "rename", 96)],
            [("新建文件夹", "folder.badge.plus", #selector(newFolder), "new", 108), ("复制路径", "link", #selector(copyPath), "path", 96),
             ("移到废纸篓…", "trash", #selector(trashSelected), "trash", 124)]
        ]))
        homeRibbon.addArrangedSubview(verticalLine())
        homeRibbon.addArrangedSubview(commandGroup([
            [("打开", "arrow.up.forward.square", #selector(openSelected), "open", 76), ("属性", "info.circle", #selector(showProperties), "properties", 76)],
            [("全选", "checkmark.square", #selector(selectEverything), "all", 76)]
        ]))
        homeRibbon.addArrangedSubview(verticalLine())
        homeRibbon.addArrangedSubview(commandGroup([
            [("压缩…", "archivebox", #selector(compressSelected), "compress", 86)],
            [("解压…", "arrow.up.bin", #selector(extractSelected), "extract", 86)]
        ]))
        homeRibbon.addArrangedSubview(NSView())
        ribbon.addArrangedSubview(homeRibbon)
        fullWidth(homeRibbon, in: ribbon)
        viewRibbon.spacing = 6; viewRibbon.alignment = .centerY
        viewRibbon.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        for mode in FileDisplayMode.allCases {
            let button = LayoutChoiceButton(mode, target: self, action: #selector(chooseLayout(_:)))
            layoutButtons.append(button); viewRibbon.addArrangedSubview(button)
        }
        viewRibbon.addArrangedSubview(verticalLine(height: 36))
        let options = NSStackView(); options.orientation = .vertical; options.alignment = .leading; options.spacing = 4
        extensionsButton.target = self; extensionsButton.action = #selector(toggleFileExtensions)
        extensionsButton.state = .on; extensionsButton.font = .systemFont(ofSize: 12)
        extensionsButton.toolTip = "仅改变方匣中的名称显示，重命名时始终显示完整文件名"
        options.addArrangedSubview(extensionsButton)
        hiddenButton.target = self; hiddenButton.action = #selector(toggleHidden); hiddenButton.state = showHidden ? .on : .off
        hiddenButton.font = .systemFont(ofSize: 12)
        options.addArrangedSubview(hiddenButton)
        viewRibbon.addArrangedSubview(options)
        viewRibbon.addArrangedSubview(NSView())
        viewRibbon.isHidden = true; ribbon.addArrangedSubview(viewRibbon)
        fullWidth(viewRibbon, in: ribbon)
        for band in [ribbon, homeRibbon, viewRibbon] { band.heightAnchor.constraint(equalToConstant: 60).isActive = true }
        content.addSurface(radius: 13, followsTab: true) { [weak self] in
            guard let tab = self?.group?.strip.items.first(where: { $0.button.selected }) else { return [] }
            return [tab]
        }

        let nav = NSStackView(); nav.distribution = .fill; nav.spacing = 10; nav.alignment = .centerY
        nav.edgeInsets = NSEdgeInsets(top: 5, left: 12, bottom: 9, right: 12)
        nav.heightAnchor.constraint(equalToConstant: 46).isActive = true
        func tools(_ items: [NSView]) {
            let group = NSStackView(views: items); group.spacing = 0; group.alignment = .centerY
            group.setHuggingPriority(.required, for: .horizontal)
            nav.addArrangedSubview(group)
            content.addSurface(radius: 16, insetX: -2, insetY: -1) { [weak group] in [group].compactMap { $0 } }
        }
        let reload = NavigationButton()
        back.configure("chevron.left", label: "后退", help: "后退（Alt+左方向键）", target: self, action: #selector(goBack))
        forward.configure("chevron.right", label: "前进", help: "前进（Alt+右方向键）", target: self, action: #selector(goForward))
        up.configure("arrow.up", label: "上一级", help: "上一级（Alt+上方向键）", target: self, action: #selector(goUp))
        reload.configure("arrow.clockwise", label: "刷新", help: "刷新（F5）", target: self, action: #selector(refresh))
        tools([back, forward, up, reload])
        address.placeholderString = "输入文件夹路径，按回车打开"; address.font = .systemFont(ofSize: 12)
        address.target = self; address.action = #selector(addressEntered); address.delegate = self
        address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        address.setAccessibilityLabel("文件夹地址")
        breadcrumb.onNavigate = { [weak self] url in self?.navigate(url) }
        breadcrumb.onMenu = { [weak self] url in self?.pathMenu(for: url) }
        browser.pathBar.onMenu = breadcrumb.onMenu
        browser.pathBar.onPick = { [weak self] url in self?.pickPath(url) }
        browser.pathBar.copyButton.target = self
        browser.pathBar.copyButton.action = #selector(copyPath)
        breadcrumb.setContentHuggingPriority(.init(1), for: .horizontal)
        nav.addArrangedSubview(breadcrumb)
        newButton.configure("folder.badge.plus", label: "新建文件夹", help: "新建文件夹（⌘⇧N）", target: self, action: #selector(newFolder))
        newButton.tint = .systemBlue
        columnsButton.configure("rectangle.split.3x1", label: "分栏浏览", help: "分栏浏览（⌥⌘3）", target: self, action: #selector(toggleColumns))
        previewButton.configure("sidebar.right", label: "预览窗格", help: "显示或隐藏预览窗格（⌘⇧P）", target: self, action: #selector(toggleInspector))
        tools([file, newButton])
        tools([columnsButton, previewButton])
        search.placeholderString = "筛选当前文件夹"; search.delegate = self; search.sendsSearchStringImmediately = true
        search.font = .systemFont(ofSize: 12); search.focusRingType = .exterior
        search.isBezeled = true; search.bezelStyle = .roundedBezel; search.drawsBackground = false
        search.heightAnchor.constraint(equalToConstant: 32).isActive = true
        (search.cell as? NSSearchFieldCell)?.placeholderAttributedString = NSAttributedString(string: "筛选当前文件夹", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: ExplorerStyle.secondaryText])
        search.setAccessibilityLabel("筛选当前文件夹，按文件名匹配")
        let searchWidth = search.widthAnchor.constraint(equalToConstant: 166)
        searchWidth.priority = .defaultHigh; searchWidth.isActive = true
        search.widthAnchor.constraint(greaterThanOrEqualToConstant: 112).isActive = true
        breadcrumb.widthAnchor.constraint(greaterThanOrEqualToConstant: 118).isActive = true
        nav.addArrangedSubview(search)
        outer.addArrangedSubview(nav); fullWidth(nav, in: outer)
        outer.addArrangedSubview(ribbon); fullWidth(ribbon, in: outer)
        ribbon.isHidden = !ribbonExpanded
        fileBars = [tabs, apps, nav]
        content.addSurface(radius: 16) { [breadcrumb] in [breadcrumb] }
        content.addSurface(radius: 16) { [search] in [search] }
        addSeparator(to: outer)
        let split = ExplorerSplitView(); split.isVertical = true; split.dividerStyle = .thin
        let sidePanel = NSView()
        let sidebarScroll = NSScrollView(); sidebarScroll.hasVerticalScroller = true; sidebarScroll.autohidesScrollers = true
        sidebarScroll.drawsBackground = false
        sidebarScroll.contentView.drawsBackground = false
        outline.backgroundColor = .clear
        let sideColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("sidebar")); sideColumn.title = "位置"
        sideColumn.width = 210
        outline.autoresizesOutlineColumn = false
        outline.columnAutoresizingStyle = .noColumnAutoresizing
        outline.addTableColumn(sideColumn); outline.outlineTableColumn = sideColumn
        outline.headerView = nil; outline.rowHeight = 31; outline.indentationPerLevel = 12
        outline.style = .plain
        outline.dataSource = self; outline.delegate = self; outline.selectionHighlightStyle = .regular
        outline.target = self; outline.action = #selector(sidebarClicked)
        outline.setAccessibilityLabel("导航侧栏")
        outline.registerForDraggedTypes([.fileURL, QuickAccessDrag.filenamesType, QuickAccessDrag.pinType])
        outline.verticalMotionCanBeginDrag = true
        outline.setDraggingSourceOperationMask([.move, .link, .copy], forLocal: true)
        outline.setDraggingSourceOperationMask([], forLocal: false)
        outline.menuForRow = { [weak self] row in self?.sidebarMenu(row: row) }
        sidebarScroll.documentView = outline
        split.addSubview(sidePanel)
        sidebarScroll.translatesAutoresizingMaskIntoConstraints = false
        sidePanel.addSubview(sidebarScroll)
        NSLayoutConstraint.activate([
            sidebarScroll.leadingAnchor.constraint(equalTo: sidePanel.leadingAnchor, constant: 9),
            sidebarScroll.trailingAnchor.constraint(equalTo: sidePanel.trailingAnchor, constant: -8),
            sidebarScroll.topAnchor.constraint(equalTo: sidePanel.topAnchor, constant: 13),
            sidebarScroll.bottomAnchor.constraint(equalTo: sidePanel.bottomAnchor, constant: -13)
        ])
        content.addSurface(radius: 0, material: .sidebar) { [sidePanel] in [sidePanel] }
        let viewport = browser.viewport
        files.frame = viewport.bounds; files.autoresizingMask = [.width, .height]
        viewport.addSubview(files)
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true; scroll.autohidesScrollers = true
        scroll.drawsBackground = true; scroll.backgroundColor = .textBackgroundColor
        table.backgroundColor = .textBackgroundColor
        table.explorer = self; table.delegate = self; table.dataSource = self
        table.rowHeight = 27; table.intercellSpacing = NSSize(width: 9, height: 0)
        table.style = .plain
        if let header = table.headerView { table.headerView = ExplorerColumnHeader(frame: header.frame) }
        table.allowsMultipleSelection = true; table.usesAlternatingRowBackgroundColors = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.setAccessibilityLabel("文件列表")
        table.verticalMotionCanBeginDrag = true
        table.registerForDraggedTypes([FilePaneDrag.type])
        table.setDraggingSourceOperationMask([.move, .link, .copy], forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)
        for (id, title, width, minimum) in [("name", "名称", 360.0, 160.0), ("modified", "修改日期", 120.0, 96.0),
                                            ("added", "添加日期", 120.0, 96.0), ("kind", "类型", 76.0, 60.0), ("size", "大小", 65.0, 56.0)] {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id)); col.title = title; col.minWidth = minimum; col.width = width
            let header = NSMutableParagraphStyle()
            header.alignment = id == "size" ? .right : .left
            col.headerCell.attributedStringValue = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: ExplorerStyle.secondaryText, .paragraphStyle: header])
            if id == "added" { col.headerToolTip = "项目加入当前文件夹的时间，点击可查看最近添加的文件和文件夹。" }
            col.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: id != "added")
            table.addTableColumn(col)
        }
        table.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        scroll.documentView = table; scroll.translatesAutoresizingMaskIntoConstraints = false; files.addSubview(scroll)
        NSLayoutConstraint.activate([scroll.leadingAnchor.constraint(equalTo: files.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: files.trailingAnchor), scroll.topAnchor.constraint(equalTo: files.topAnchor), scroll.bottomAnchor.constraint(equalTo: files.bottomAnchor)])
        grid.explorer = self; grid.isSelectable = true; grid.allowsMultipleSelection = true; grid.allowsEmptySelection = true
        grid.configureLayout(.list)
        grid.dataSource = self; grid.delegate = self; grid.backgroundColors = [.textBackgroundColor]
        grid.registerForDraggedTypes([FilePaneDrag.type])
        grid.setDraggingSourceOperationMask([.move, .link, .copy], forLocal: true)
        grid.setDraggingSourceOperationMask([], forLocal: false)
        gridScroll.hasVerticalScroller = true; gridScroll.autohidesScrollers = true
        gridScroll.backgroundColor = .textBackgroundColor; gridScroll.documentView = grid
        gridScroll.translatesAutoresizingMaskIntoConstraints = false; files.addSubview(gridScroll)
        NSLayoutConstraint.activate([gridScroll.leadingAnchor.constraint(equalTo: files.leadingAnchor), gridScroll.trailingAnchor.constraint(equalTo: files.trailingAnchor), gridScroll.topAnchor.constraint(equalTo: files.topAnchor), gridScroll.bottomAnchor.constraint(equalTo: files.bottomAnchor)])
        gridScroll.isHidden = true
        emptyLabel.textColor = ExplorerStyle.secondaryText; emptyLabel.alignment = .center; emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false; files.addSubview(emptyLabel)
        let upper = NSLayoutGuide(); files.addLayoutGuide(upper)
        emptyLabel.maximumNumberOfLines = 4
        NSLayoutConstraint.activate([
            upper.topAnchor.constraint(equalTo: files.topAnchor), upper.heightAnchor.constraint(equalTo: files.heightAnchor, multiplier: 0.36),
            upper.leadingAnchor.constraint(equalTo: files.leadingAnchor), upper.trailingAnchor.constraint(equalTo: files.trailingAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: files.centerXAnchor), emptyLabel.centerYAnchor.constraint(equalTo: upper.bottomAnchor),
            emptyLabel.widthAnchor.constraint(equalTo: files.widthAnchor, constant: -50)
        ])
        browser.onNavigate = { [weak self] directory, item in
            guard let self, !self.busy, self.renameTarget == nil, self.loadingURL == nil else { return }
            self.search.stringValue = ""
            self.load(directory, visit: true, select: item.map { [$0] })
            self.window?.makeFirstResponder(self.fileView)
        }
        browser.inspector.configureActions(controller: self)
        browser.inspector.recent.onPick = { [weak self] entry in
            guard let self, !self.busy, self.renameTarget == nil, self.loadingURL == nil,
                  let row = self.entries.firstIndex(where: { $0.url == entry.url }) else { return }
            self.restoreSelection(IndexSet(integer: row)); self.revealFile(at: row)
            self.window?.makeFirstResponder(self.fileView)
            self.updateState(); self.selectionFeedback()
        }
        split.addSubview(browser); split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        outer.addArrangedSubview(split); fullWidth(split, in: outer)
        split.heightAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        sidePanel.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
        sidePanel.widthAnchor.constraint(lessThanOrEqualToConstant: 330).isActive = true
        let sidebarWidth = sidePanel.widthAnchor.constraint(equalToConstant: 210)
        sidebarWidth.priority = NSLayoutConstraint.Priority(751); sidebarWidth.isActive = true
        split.defaultWidth = sidebarWidth
        addSeparator(to: outer)
        let footer = NSStackView(); footer.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 12)
        footer.heightAnchor.constraint(equalToConstant: 26).isActive = true
        status.font = .systemFont(ofSize: 11); activity.font = .systemFont(ofSize: 11)
        status.textColor = ExplorerStyle.secondaryText; activity.textColor = ExplorerStyle.secondaryText
        activity.lineBreakMode = .byTruncatingMiddle
        activityIcon.isHidden = true; activityIcon.setAccessibilityElement(false)
        activityIcon.widthAnchor.constraint(equalToConstant: 14).isActive = true
        footer.addArrangedSubview(status); footer.addArrangedSubview(NSView())
        footer.addArrangedSubview(activityIcon); footer.setCustomSpacing(4, after: activityIcon)
        footer.addArrangedSubview(activity)
        archiveProgress.style = .bar; archiveProgress.isIndeterminate = true
        archiveProgress.widthAnchor.constraint(equalToConstant: 90).isActive = true
        archiveProgress.heightAnchor.constraint(equalToConstant: 5).isActive = true
        archiveProgress.isHidden = true; archiveProgress.setAccessibilityLabel("压缩或解压进度")
        archiveCancel.bezelStyle = .inline; archiveCancel.font = .systemFont(ofSize: 11)
        archiveCancel.target = self; archiveCancel.action = #selector(cancelArchive)
        archiveCancel.isHidden = true; archiveCancel.setAccessibilityLabel("取消压缩或解压")
        footer.addArrangedSubview(archiveProgress); footer.addArrangedSubview(archiveCancel)
        layoutPicker.font = .systemFont(ofSize: 11); layoutPicker.controlSize = .small; layoutPicker.isBordered = false
        layoutPicker.setAccessibilityLabel("文件显示方式"); layoutPicker.toolTip = "切换文件显示方式"
        for mode in FileDisplayMode.allCases {
            layoutPicker.addItem(withTitle: mode.title)
            let symbol = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil)
            layoutPicker.lastItem?.image = symbol?.withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        }
        layoutPicker.target = self; layoutPicker.action = #selector(chooseLayoutFromPicker(_:))
        footer.addArrangedSubview(layoutPicker)
        updateLayoutControls()
        activity.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        outer.addArrangedSubview(footer); fullWidth(footer, in: outer)
        buildSidebar()
        window?.makeFirstResponder(fileView)
    }

    private func fullWidth(_ view: NSView, in stack: NSStackView) {
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    private func addSeparator(to stack: NSStackView) {
        let line = NSBox(); line.boxType = .separator
        stack.addArrangedSubview(line); fullWidth(line, in: stack)
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
    }
    private func verticalLine(height: CGFloat = 44) -> NSView {
        let v = NSBox(); v.boxType = .separator
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true; v.heightAnchor.constraint(equalToConstant: height).isActive = true
        return v
    }
    private func commandGroup(_ rows: [[(String, String, Selector, String, CGFloat)]]) -> NSView {
        let group = NSStackView(); group.orientation = .vertical; group.alignment = .leading; group.spacing = 4
        let hints = ["paste": "粘贴（Ctrl+V / ⌘V）", "copy": "复制（Ctrl+C / ⌘C）", "cut": "剪切（Ctrl+X / ⌘X）",
                     "rename": "重命名（F2）", "new": "新建文件夹（Ctrl+Shift+N / ⌘⇧N）", "properties": "属性（Alt+Enter）",
                     "trash": "移到废纸篓（可从废纸篓恢复）", "all": "全选（Ctrl+A / ⌘A）", "path": "复制路径（⌘⌥C）"]
        for items in rows {
            let row = NSStackView(); row.spacing = 4
            for (name, symbol, action, key, width) in items {
                let button = RibbonButton(title: name, target: self, action: action)
                button.symbolName = symbol; button.isBordered = false; button.toolTip = hints[key] ?? name
                button.widthAnchor.constraint(equalToConstant: width).isActive = true
                button.heightAnchor.constraint(equalToConstant: 26).isActive = true
                button.updateLabel(); row.addArrangedSubview(button); actionButtons[key] = button
            }
            group.addArrangedSubview(row)
        }
        return group
    }
    private func rememberLayout(_ key: WritableKeyPath<BrowserLayout, Bool>, _ value: Bool) {
        do { try BrowserLayout.save(key, value) }
        catch { showNotice("布局已切换，但未能保存到本机", kind: .failure) }
    }

    @objc private func tabChanged(_ sender: RibbonTabButton) {
        let changed = homeRibbon.isHidden != (sender.tag != 0)
        ribbonExpanded = changed || !ribbonExpanded
        rememberLayout(\.expandedCommands, ribbonExpanded)
        ribbonTabs.forEach { $0.state = ribbonExpanded && $0 === sender ? .on : .off }
        ribbon.isHidden = !ribbonExpanded
        underline.isHidden = !ribbonExpanded
        homeRibbon.isHidden = sender.tag != 0; viewRibbon.isHidden = sender.tag == 0
        view.layoutSubtreeIfNeeded()
        if ribbonExpanded {
            underline.follow(sender)
            if changed { ExplorerMotion.arrive(ribbon, .ribbon(home: sender.tag == 0)) }
            else { ExplorerMotion.reveal(ribbon) }
        }
        view.needsDisplay = true
    }

    @objc func toggleColumns() {
        guard !busy, renameTarget == nil else { return }
        browser.toggleParent()
        rememberLayout(\.parent, browser.showsParent)
        syncBrowser(); view.layoutSubtreeIfNeeded()
        if browser.showsParent { ExplorerMotion.reveal(browser.parentColumn) }
    }

    @objc func toggleInspector() {
        guard !busy, renameTarget == nil else { return }
        browser.toggleInspector()
        rememberLayout(\.preview, browser.showsInspector)
        syncBrowser(); view.layoutSubtreeIfNeeded()
        if browser.showsInspector { ExplorerMotion.reveal(browser.inspector) }
    }

    private func syncBrowser() {
        columnsButton.active = browser.showsParent
        previewButton.active = browser.showsInspector
        columnsButton.isEnabled = !busy && renameTarget == nil
        previewButton.isEnabled = columnsButton.isEnabled
        browser.update(directory: current, entries: entries, selection: selected,
                       hidden: showHidden, filter: displayedFilter, available: !busy && loadingURL == nil && renameTarget == nil,
                       loaded: didLoadDirectory, generation: loadingGeneration, actions: actionButtons,
                       suspended: showingDesk || departedVolume != nil || volumes.pendingVolume(at: resolvedDirectory) != nil,
                       showingDesk: showingDesk)
    }

    private func updateLayoutControls() {
        for button in layoutButtons { button.state = button.mode == displayMode ? .on : .off }
        layoutPicker.selectItem(withTitle: displayMode.title)
    }

    @discardableResult private func applyDisplayMode(_ mode: FileDisplayMode) -> Bool {
        guard mode != displayMode else { return false }
        cancelClickRename()
        let hadFocus = window?.firstResponder === fileView
        displayMode = mode
        table.enclosingScrollView?.isHidden = mode != .details
        if mode == .details {
            gridScroll.isHidden = true
            grid.reloadData()
        } else {
            table.reloadData()
            grid.configureLayout(mode)
            gridScroll.isHidden = false
        }
        updateLayoutControls()
        if hadFocus { window?.makeFirstResponder(fileView) }
        return true
    }

    private func changeLayout(to mode: FileDisplayMode) {
        guard !busy, loadingURL == nil, didLoadDirectory, renameTarget == nil else { updateLayoutControls(); return }
        let previous = displayMode
        let indexes = selectedIndexes
        let firstVisible = displayMode == .details ? table.rows(in: table.visibleRect).location
            : grid.indexPathsForVisibleItems().map(\.item).min()
        if applyDisplayMode(mode) {
            // No directory read or sort: both presentations use the same ordered entries.
            reloadFileView()
            restoreSelection(indexes)
            if let anchor = indexes.first ?? firstVisible, entries.indices.contains(anchor) { revealFile(at: anchor) }
            mode.save(for: current)
            let order = FileDisplayMode.allCases
            if let from = order.firstIndex(of: previous), let to = order.firstIndex(of: mode) {
                ExplorerMotion.arrive(files, .layout(enlarging: to > from))
            }
        }
        updateLayoutControls(); updateState(); window?.makeFirstResponder(fileView)
    }
    @objc private func chooseLayout(_ sender: LayoutChoiceButton) { changeLayout(to: sender.mode) }
    @objc private func chooseLayoutFromPicker(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        if FileDisplayMode.allCases.indices.contains(index) { changeLayout(to: FileDisplayMode.allCases[index]) }
    }
    @objc func chooseLayoutFromMenu(_ sender: NSMenuItem) {
        if let key = sender.representedObject as? String, let mode = FileDisplayMode(rawValue: key) { changeLayout(to: mode) }
    }
    private func reloadFileView() {
        if displayMode == .details { table.reloadData() } else { grid.reloadData() }
        fileView.layoutSubtreeIfNeeded()
    }
    private func restoreSelection(_ rows: IndexSet) {
        if displayMode == .details { table.selectRowIndexes(rows, byExtendingSelection: false) }
        else { grid.selectionIndexPaths = Set(rows.map { IndexPath(item: $0, section: 0) }) }
    }
    private func revealFile(at row: Int) {
        if displayMode == .details { table.scrollRowToVisible(row) }
        else { grid.scrollToItems(at: [IndexPath(item: row, section: 0)], scrollPosition: .nearestVerticalEdge) }
    }

    private func buildSidebar() {
        quickRoot.children = quickAccess.paths.map(quickAccess.node)
        let disks = SidebarNode("外置磁盘", symbol: "externaldrive", children: [])
        externalNode = disks
        roots = [
            quickRoot,
            SidebarNode("这台 Mac", group: true, children: [
                SidebarNode("Macintosh HD", url: URL(fileURLWithPath: "/"), symbol: "internaldrive"),
                disks,
                appsNode
            ])
        ]
        outline.reloadData(); roots.forEach { outline.expandItem($0) }
        outline.expandItem(disks)
    }
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { nodes(item).count }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { nodes(item)[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? SidebarNode, !node.fileShortcut else { return false }
        return node === externalNode || node.group || node.isLoading || node.loadFailed || (node.children.map { !$0.isEmpty } ?? (node.url != nil))
    }
    private func nodes(_ item: Any?) -> [SidebarNode] {
        guard let node = item as? SidebarNode else { return roots }
        if let children = node.children { return children }
        guard let url = node.url, !node.fileShortcut else { return [] }
        // AppKit asks for children on the main thread. Return immediately and read only this branch in the background.
        node.children = []; node.isLoading = true; node.loadFailed = false
        let generation = UUID(); node.loadGeneration = generation
        let hidden = showHidden
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self, weak node] in
            guard let self, let node, node.loadGeneration == generation, node.isLoading,
                  self.outline.isItemExpanded(node), node.children?.isEmpty == true else { return }
            node.children = [SidebarNode("正在读取…", symbol: "clock", children: [])]
            self.outline.insertItems(at: IndexSet(integer: 0), inParent: node, withAnimation: [])
        }
        sidebarQueue.addOperation { [weak self, weak node] in
            let result = Result { try FileService().entries(at: url, showHidden: hidden).filter { $0.isBrowsableDirectory && !$0.isSymbolicLink } }
            DispatchQueue.main.async {
                guard let self, let node, node.loadGeneration == generation else { return }
                node.isLoading = false
                let children: [SidebarNode]
                switch result {
                case .success(let entries): children = entries.map { SidebarNode($0.name, url: $0.url) }
                case .failure(let error):
                    node.loadFailed = true
                    children = [SidebarNode("无法读取 · 收起后重试", symbol: "exclamationmark.circle", children: [])]
                    self.showNotice("无法展开“\(node.title)”：\(error.localizedDescription)", kind: .failure)
                }
                if self.outline.isItemExpanded(node) {
                    ExplorerMotion.perform {
                        self.outline.beginUpdates()
                        let oldCount = node.children?.count ?? 0
                        node.children = []
                        if oldCount > 0 { self.outline.removeItems(at: IndexSet(integersIn: 0..<oldCount), inParent: node, withAnimation: []) }
                        node.children = children
                        if !children.isEmpty {
                            let animation: NSTableView.AnimationOptions = ExplorerMotion.duration() > 0 && children.count <= 60 ? .slideDown : []
                            self.outline.insertItems(at: IndexSet(integersIn: 0..<children.count), inParent: node, withAnimation: animation)
                        }
                        self.outline.endUpdates()
                    }
                } else { node.children = children }
                self.outline.reloadItem(node)
                self.synchronizeSidebarSelection()
            }
        }
        return []
    }
    func outlineViewItemDidCollapse(_ notification: Notification) {
        if let node = notification.userInfo?["NSObject"] as? SidebarNode, node.loadFailed { node.invalidate() }
    }
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { (item as? SidebarNode)?.url != nil }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode else { return nil }
        let cell = outlineView.makeView(withIdentifier: NSUserInterfaceItemIdentifier("sidebar"), owner: self) as? SidebarCell ?? SidebarCell()
        cell.textField?.stringValue = node.fileShortcut ? node.url?.fileCaption(showExtensions: showExtensions) ?? node.title : node.title
        cell.textField?.setAccessibilityLabel(node.title)
        cell.imageView?.image = NSImage(systemSymbolName: node.symbol, accessibilityDescription: nil)
        cell.imageView?.contentTintColor = ExplorerStyle.symbolColor(node.symbol)
        cell.toolTip = node === quickRoot ? "拖入文件或文件夹以固定，原件位置不变" : node.url?.path ?? node.title
        cell.textField?.toolTip = cell.toolTip
        let canEject = node.volume?.canEject == true
        let ejecting = node.volume.map(volumes.isEjecting) == true
        cell.configure(group: node.group, canEject: canEject, ejecting: ejecting)
        if ejecting { cell.toolTip = "正在推出“\(node.title)”…" }
        cell.eject.volume = node.volume
        if let volume = node.volume, canEject {
            let eject = cell.eject
            eject.target = self; eject.action = #selector(ejectButtonClicked(_:))
            eject.isEnabled = !fileOperationInProgress && renameTarget == nil && !ejecting
            eject.toolTip = "推出“\(volume.name)”"
            eject.setAccessibilityLabel("推出 " + volume.name)
        }
        return cell
    }
    @objc private func sidebarClicked() {
        guard !fileOperationInProgress, let node = outline.item(atRow: outline.selectedRow) as? SidebarNode, let url = node.url else { return }
        outline.emphasize(row: outline.selectedRow)
        if node === appsNode { showApplicationDesk(); return }
        if showingDesk { returnToFiles() }
        if node.fileShortcut {
            synchronizeSidebarSelection()
            guard pathActionsAvailable, !busy else { return }
            do {
                let entry = try FileService().entry(at: url)
                guard !entry.isDirectory else { throw FileServiceError.missingSource(node.title) }
                openEntries([entry])
            } catch { showNotice("无法打开“\(node.title)”：\(error.localizedDescription)", kind: .failure) }
            return
        }
        guard url.standardizedFileURL != current || !search.stringValue.isEmpty || loadingURL != nil else { return }
        navigate(url)
    }

    func displayMountedVolumes(_ snapshot: [MountedVolume]) {
        guard let node = externalNode else { return }
        let oldChildren = node.children ?? []
        guard oldChildren.compactMap(\.volume) != snapshot else { return }
        node.children = snapshot.map { volume in
            if let old = oldChildren.first(where: { $0.volume == volume }) { return old }
            return SidebarNode(volume.name, url: volume.url, symbol: "externaldrive", volume: volume)
        }
        outline.reloadItem(node, reloadChildren: true)
    }

    private func sidebarMenu(row: Int) -> NSMenu? {
        guard let node = outline.item(atRow: row) as? SidebarNode, let url = node.url else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        if node === appsNode {
            let browse = menu.addItem(withTitle: "作为文件夹打开", action: #selector(browseApplications), keyEquivalent: "")
            browse.target = self; browse.isEnabled = !fileOperationInProgress
        }
        if node.fileShortcut {
            let item = PathMenuItem("在所在文件夹中显示", url: url) { [weak self] in self?.revealPath(url) }
            item.isEnabled = pathActionsAvailable
            menu.addItem(item)
        } else {
            for (title, action) in [("在新标签页中打开", #selector(openSidebarInNewTab(_:))),
                                    ("在新窗口中打开", #selector(openSidebarInNewWindow(_:)))] {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.target = self; item.representedObject = url; item.isEnabled = manager != nil
                menu.addItem(item)
            }
        }
        let pinned = outline.parent(forItem: node) as? SidebarNode === quickRoot
        menu.addItem(copyPathItem(for: url))
        if pinned || !quickAccess.paths.contains(url.standardizedFileURL.path) {
            let item = NSMenuItem(title: pinned ? "从快速访问取消固定" : "固定到快速访问",
                                  action: pinned ? #selector(unpinSidebarItem(_:)) : #selector(pinSidebarItem(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = url; item.isEnabled = !busy && renameTarget == nil
            menu.addItem(item)
        }
        if let volume = node.volume, volume.canEject {
            menu.addItem(.separator())
            let ejecting = volumes.isEjecting(volume)
            let title = ejecting ? "正在推出“\(volume.name)”…" : "推出“\(volume.name)”"
            let item = NSMenuItem(title: title, action: #selector(ejectMenuClicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = volume
            item.isEnabled = !fileOperationInProgress && renameTarget == nil && !ejecting
            menu.addItem(item)
        }
        return menu
    }

    @objc private func openSidebarInNewTab(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { manager?.open(url, relativeTo: self, as: .tab) }
    }

    @objc private func openSidebarInNewWindow(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { manager?.open(url, relativeTo: self) }
    }

    @objc func newWindow() { manager?.open(current, relativeTo: self) }

    @objc func showApplicationDesk() {
        if showingDesk { desk?.focusSearch(); return }
        guard !busy, loadingURL == nil, renameTarget == nil, window?.attachedSheet == nil,
              files.superview != nil else { synchronizeSidebarSelection(); return }
        let viewport = browser
        cancelClickRename(); manager?.quickLook.dismiss(from: self)
        let panel = desk ?? ApplicationDesk(catalog: catalog)
        if desk == nil {
            browser.desk = panel; panel.frame = viewport.bounds
            panel.onLaunch = { [weak self] app in self?.launchApplication(app.url, name: app.name) }
            panel.onMenu = { [weak self] app, pinned in self?.applicationMenu(for: app, pinned: pinned) }
            panel.onPathChange = { [weak self] in self?.updatePathBar() }
            panel.onIcon = { [weak self] url, image in self?.browser.pathBar.setIcon(image, for: url) }
            panel.onBack = { [weak self] in self?.returnToFiles() }
            panel.onBrowse = { [weak self] app in
                guard let self else { return }
                self.returnToFiles(); self.search.stringValue = ""
                self.load(app?.deletingLastPathComponent() ?? self.catalog.applications, visit: true, select: app.map { [$0] })
            }
            panel.onStatus = { [weak self] text in
                guard let self, self.showingDesk else { return }
                self.status.stringValue = text
            }
            viewport.addSubview(panel); desk = panel
        }
        // Hiding the ribbon enlarges the file viewport and can clamp a scroll near the end.
        deskReturnPosition = (current, displayMode, fileScrollOrigin)
        panel.isHidden = false
        fileBars.forEach { $0.isHidden = true }; ribbon.isHidden = true; files.isHidden = true; layoutPicker.isHidden = true
        notice = nil; updatePageChrome()
        panel.refresh(); panel.focusSearch()
        ExplorerMotion.arrive(panel, .folder(back: false))
    }

    @objc private func browseApplications() { navigate(catalog.applications) }

    @objc func focusSearch() {
        if showingDesk { desk?.focusSearch() }
        else if !busy, renameTarget == nil { window?.makeFirstResponder(search); search.selectText(nil) }
    }

    private func returnToFiles() {
        guard showingDesk else { return }
        window?.makeFirstResponder(nil)
        desk?.isHidden = true
        fileBars.forEach { $0.isHidden = false }; ribbon.isHidden = !ribbonExpanded; files.isHidden = false; layoutPicker.isHidden = false
        updatePageChrome(); window?.makeFirstResponder(fileView)
        if let position = deskReturnPosition, position.folder == current, position.mode == displayMode {
            scrollFiles(to: position.origin)
        }
        deskReturnPosition = nil
        ExplorerMotion.arrive(files, .folder(back: true))
    }

    private func updatePageChrome() {
        manager?.updateTabTitles(); group?.syncTitle(); synchronizeSidebarSelection(); updateState()
        view.layoutSubtreeIfNeeded(); (view as? ExplorerGlassCanvas)?.syncSurfaces()
    }

    @objc func closeFolderTab(_ sender: Any?) { group?.closeTab(self) }
    @objc func mergeFolderWindows(_ sender: Any?) { manager?.mergeIntoToolbox() }
    @objc func newFolderTab(_ sender: Any?) { manager?.open(current, relativeTo: self, as: .tab) }

    private var selectedFolder: URL? {
        guard !busy, loadingURL == nil, renameTarget == nil,
              selected.count == 1, let entry = selected.first, entry.isBrowsableDirectory else { return nil }
        return entry.url
    }

    @objc func openSelectedInNewTab() {
        if let url = selectedFolder { manager?.open(url, relativeTo: self, as: .tab) }
    }

    @objc func openSelectedInNewWindow() {
        if let url = selectedFolder { manager?.open(url, relativeTo: self) }
    }

    private var canOpenTerminal: Bool {
        didLoadDirectory && !busy && loadingURL == nil && renameTarget == nil
    }

    @objc func openTerminal(_ sender: NSMenuItem) {
        guard canOpenTerminal, group?.selected === self, let window, window.attachedSheet == nil else { return }
        let target = sender.representedObject as? URL ?? current
        let directory = URL(fileURLWithPath: target.path, isDirectory: true)
        let workspace = NSWorkspace.shared
        guard let terminal = workspace.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            showError("无法打开终端", "找不到 macOS 自带的“终端”应用。")
            return
        }
        // Recheck the folder off the main thread in case a disk was removed while the menu was open.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) && isDirectory.boolValue
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard exists else {
                    self.showError("无法打开终端", "找不到可访问的文件夹：\n" + directory.path)
                    return
                }
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                workspace.open([directory], withApplicationAt: terminal, configuration: configuration) { [weak self] _, error in
                    if let error {
                        DispatchQueue.main.async { self?.showError("无法打开终端", error.localizedDescription) }
                    }
                }
            }
        }
    }

    private func finishArrival() {
        files.layer?.removeAnimation(forKey: ExplorerMotion.arrivalKey)
        desk?.layer?.removeAnimation(forKey: ExplorerMotion.arrivalKey)
        ribbon.layer?.removeAnimation(forKey: ExplorerMotion.arrivalKey)
    }
    func didSelectTab(movingLeft: Bool?) {
        finishArrival()
        if showingDesk { desk?.focusSearch() } else { window?.makeFirstResponder(fileView) }
        reloadPreservingSelection(); updateState()
        if let (title, detail) = pendingError {
            pendingError = nil; showError(title, detail)
        } else {
            beginPendingRenameIfVisible()
            if let movingLeft, renameTarget == nil, didLoadDirectory {
                ExplorerMotion.arrive(showingDesk ? desk! : files, .tab(left: movingLeft))
            }
        }
    }
    private func beginPendingRenameIfVisible() {
        guard window != nil, loadingURL == nil, let pending = renameAfterLoad else { return }
        renameAfterLoad = nil
        if selected.first?.url == pending { renameSelected() }
    }

    @objc private func ejectButtonClicked(_ sender: VolumeEjectButton) {
        if let volume = sender.volume { eject(volume) }
    }
    @objc private func ejectMenuClicked(_ sender: NSMenuItem) {
        if let volume = sender.representedObject as? MountedVolume { eject(volume) }
    }
    private func eject(_ volume: MountedVolume) {
        guard !fileOperationInProgress, renameTarget == nil else { return }
        if manager?.controllers.contains(where: {
            ($0.fileOperationInProgress || $0.renameTarget != nil) && volume.containsResolvedPath($0.resolvedDirectory)
        }) == true {
            showError("磁盘正在使用中", "请先完成“\(volume.name)”中的文件操作，再点推出。")
            return
        }
        volumes.eject(volume, from: self)
    }

    private func updateEjectRow(_ volume: MountedVolume) {
        if let node = externalNode?.children?.first(where: { $0.volume?.url == volume.url }) {
            outline.reloadItem(node)
        }
        updateState()
    }

    func willEject(_ volume: MountedVolume, requestedHere: Bool) {
        let inside = volume.containsResolvedPath(resolvedDirectory)
        if inside {
            watchRefresh?.cancel(); watcher?.cancel(); watcher = nil
            manager?.quickLook.dismiss(from: self)
        }
        if let loadingURL, volume.containsResolvedPath(loadingURL.path) || (inside && loadingURL == current) {
            loadingGeneration += 1; self.loadingURL = nil; loadNotice?.cancel(); directoryQueue.cancelAllOperations()
        }
        if requestedHere || inside { ejectingName = volume.name }
        updateEjectRow(volume)
    }

    func didEject(_ volume: MountedVolume, result: Result<Void, Error>, requestedHere: Bool) {
        let inside = volume.containsResolvedPath(resolvedDirectory)
        if ejectingName == volume.name { ejectingName = nil }
        switch result {
        case .success:
            if inside { departedVolume = volume; recoverDepartedFolder() }
            if requestedHere && !fileOperationInProgress { showNotice("已推出“\(volume.name)”", kind: .success) }
        case .failure(let error):
            if inside {
                if didLoadDirectory { watchDirectory() }
                else if loadingURL == nil { load(current) }
            }
            if requestedHere {
                if !fileOperationInProgress { showNotice("未能推出“\(volume.name)”", kind: .failure) }
                let hint = error is VolumeServiceError ? "" : "\n\n请关闭正在使用此磁盘的文件或应用，然后重试。"
                showError("无法推出“\(volume.name)”", error.localizedDescription + hint)
            } else if inside { showNotice("未能推出“\(volume.name)”", kind: .failure) }
        }
        updateEjectRow(volume)
    }

    /// Only redirect a page that is still on the removed disk. A navigation already in progress wins.
    private func recoverDepartedFolder() {
        guard let volume = departedVolume, loadingURL == nil, !fileOperationInProgress else { return }
        let candidates = Array(history.urls.prefix(history.index).reversed())
        let generation = loadingGeneration
        directoryQueue.addOperation { [weak self] in
            let files = FileManager.default
            let fallback = candidates.first { url in
                var directory: ObjCBool = false
                return !volume.contains(url) && files.fileExists(atPath: url.path, isDirectory: &directory)
                    && directory.boolValue && files.isReadableFile(atPath: url.path)
            } ?? files.homeDirectoryForCurrentUser
            DispatchQueue.main.async {
                guard let self, self.departedVolume == volume, self.loadingGeneration == generation else { return }
                self.search.stringValue = ""
                self.load(fallback, visit: true, message: "已推出“\(volume.name)”", kind: .success)
            }
        }
    }

    private var fileScrollOrigin: NSPoint {
        guard let clip = fileView.enclosingScrollView?.contentView else { return .zero }
        // Store the visible content position without AppKit's overlaid table header.
        return NSPoint(x: clip.bounds.minX + clip.contentInsets.left, y: clip.bounds.minY + clip.contentInsets.top)
    }

    private func scrollFiles(to origin: NSPoint) {
        guard let scroll = fileView.enclosingScrollView else { return }
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: origin.x - clip.contentInsets.left, y: origin.y - clip.contentInsets.top))
        scroll.reflectScrolledClipView(clip)
    }

    private func rememberFolderState() {
        guard didLoadDirectory else { return }
        folderStates[current] = FolderViewState(selection: selected.map(\.url), origin: fileScrollOrigin, mode: displayMode)
        if folderStates.count > 100 {
            let historyURLs = Set(history.urls)
            folderStates = folderStates.filter { historyURLs.contains($0.key) }
        }
    }

    private func displayEntries(selection: [URL], origin: NSPoint, revealSelection: Bool = false, layoutChanged: Bool = false) {
        let filter = search.stringValue
        let values = service.ordered(directoryEntries, filter: filter, sort: sort, ascending: ascending)
        displayedFilter = filter
        if entries != values || layoutChanged {
            entries = values
            reloadFileView()
        }
        let selectedURLs = Set(selection)
        let indexes = IndexSet(values.indices.filter { selectedURLs.contains(values[$0].url) })
        restoreSelection(indexes)
        fileView.layoutSubtreeIfNeeded()
        scrollFiles(to: origin)
        if revealSelection, let row = indexes.first { revealFile(at: row) }
        updateState()
    }

    private func load(_ requested: URL, visit: Bool = false, historyIndex: Int? = nil, select urls: [URL]? = nil,
                      message: String? = nil, kind: ActivityKind = .info, onLoaded: (() -> Void)? = nil) {
        guard !fileOperationInProgress else { return }
        cancelClickRename()
        if renameTarget != nil { deferredRefresh = true; return }
        let url = requested.standardizedFileURL
        if let pending = volumes.pendingVolume(at: url == current ? resolvedDirectory : url.path) {
            showNotice("正在推出“\(pending.name)”…")
            return
        }
        rememberFolderState()
        let changingFolder = url != current
        let movingBack = historyIndex.map { $0 < history.index } ?? current.path.hasPrefix(url.path == "/" ? "/" : url.path + "/")
        if changingFolder { finishArrival() }
        if changingFolder { notice = nil }
        reading = false
        let state = folderStates[url] ?? FolderViewState(selection: [], origin: .zero)
        loadingGeneration += 1; let generation = loadingGeneration
        loadingURL = url
        loadNotice?.cancel(); filterWork?.cancel(); watchRefresh?.cancel()
        directoryQueue.cancelAllOperations()
        let hidden = showHidden
        let notice = DispatchWorkItem { [weak self] in
            guard let self, self.loadingGeneration == generation, self.loadingURL != nil else { return }
            self.reading = true; self.updateActivity()
        }
        loadNotice = notice
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: notice)
        updateState()
        directoryQueue.addOperation { [weak self] in
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
            let result = Result { try FileService().entries(at: url, showHidden: hidden) }
            DispatchQueue.main.async {
                guard let self, self.loadingGeneration == generation else { return }
                self.loadNotice?.cancel(); self.loadingURL = nil; self.reading = false
                if let pending = self.volumes.pendingVolume(at: resolved) {
                    self.showNotice("正在推出“\(pending.name)”…")
                    self.updateState()
                    self.recoverDepartedFolder()
                    return
                }
                switch result {
                case .success(let values):
                    self.resolvedDirectory = resolved
                    self.departedVolume = nil
                    if visit { self.history.visit(url) }
                    if let index = historyIndex {
                        if index < self.history.index { self.history.back() } else { self.history.forward() }
                    }
                    self.directoryEntries = values
                    let mode = (changingFolder || !self.didLoadDirectory) ? FileDisplayMode.saved(for: url) : self.displayMode
                    let layoutChanged = self.applyDisplayMode(mode)
                    self.didLoadDirectory = true
                    self.readFailure = nil
                    self.displayEntries(selection: urls ?? state.selection, origin: state.mode == mode ? state.origin : .zero, revealSelection: urls != nil || state.mode != mode, layoutChanged: layoutChanged)
                    self.breadcrumb.showPath(self.current)
                    if changingFolder { ExplorerMotion.light(self.breadcrumb, strength: 0.15) }
                    if changingFolder { self.manager?.updateTabTitles() }
                    if self.group?.selected === self { self.group?.syncTitle() }
                    if let message { self.showNotice(message, kind: kind) }
                    if changingFolder || self.watcher == nil { self.watchDirectory() }
                    self.synchronizeSidebarSelection()
                    self.beginPendingRenameIfVisible()
                    if changingFolder, self.group?.selected === self, self.renameTarget == nil {
                        ExplorerMotion.arrive(self.files, .folder(back: movingBack))
                    }
                    onLoaded?()
                case .failure(let error):
                    self.breadcrumb.showPath(self.current)
                    let hint = self.folderErrorHint(error, url: url)
                    if !self.didLoadDirectory { self.readFailure = hint }
                    self.showNotice("无法读取“\(url.lastPathComponent)”", kind: .failure)
                    self.updateState()
                    if message == nil { self.recoverDepartedFolder() }
                    self.showError("无法打开文件夹", error.localizedDescription + "\n\n" + hint + "\n" + url.path)
                }
            }
        }
    }
    private func folderErrorHint(_ error: Error, url: URL) -> String {
        let ns = error as NSError
        let cause = ns.userInfo[NSUnderlyingErrorKey] as? NSError ?? ns
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError ||
            cause.domain == NSPOSIXErrorDomain && [EACCES, EPERM].contains(Int32(cause.code)) {
            return "请检查文件夹权限，或在系统设置的“隐私与安全性”中检查“文件与文件夹”。"
        }
        if departedVolume?.containsResolvedPath(url.path) == true ||
            cause.domain == NSPOSIXErrorDomain && [ENODEV, ENXIO, ENOTCONN].contains(Int32(cause.code)) {
            return "请重新连接磁盘或网络位置后再试。"
        }
        if case FileServiceError.invalidDirectory = error { return "请检查路径，或打开上一级文件夹查看。" }
        if ns.domain == NSCocoaErrorDomain && [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(ns.code) {
            return "位置可能已更改，请打开上一级文件夹查看。"
        }
        return "请重新选择可访问的文件夹。"
    }
    private func navigate(_ url: URL) {
        guard !fileOperationInProgress else { return }
        returnToFiles()
        if renameTarget != nil { finishRename(commit: false) }
        search.stringValue = ""; load(url.standardizedFileURL, visit: true)
    }
    private func synchronizeSidebarSelection() {
        // Only inspect already visible nodes; do not expand or scan unrelated folders.
        if showingDesk {
            let row = outline.row(forItem: appsNode)
            if row >= 0 { outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
            else { outline.deselectAll(nil) }
            return
        }
        if let row = (0..<outline.numberOfRows).first(where: { (outline.item(atRow: $0) as? SidebarNode)?.url?.standardizedFileURL == current }) {
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else { outline.deselectAll(nil) }
    }
    private func watchDirectory() {
        watchRefresh?.cancel()
        watcher?.cancel(); watcher = nil
        let fd = Darwin.open(current.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self, (!self.busy || self.showingDesk), self.loadingURL == nil else { return }
            self.watchRefresh?.cancel()
            let refresh = DispatchWorkItem { [weak self] in
                guard let self, (!self.busy || self.showingDesk), self.loadingURL == nil else { return }
                self.load(self.current, select: self.selected.map(\.url))
            }
            self.watchRefresh = refresh
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: refresh)
        }
        source.setCancelHandler { Darwin.close(fd) }; source.resume(); watcher = source
    }
    @objc func refresh() {
        if showingDesk { desk?.refresh(); return }
        for root in roots { for child in root.children ?? [] where child !== externalNode { child.invalidate() } }
        volumes.refresh()
        outline.reloadData(); load(current, select: selected.map(\.url))
    }
    @objc func goBack() {
        if showingDesk { returnToFiles(); return }
        if history.canGoBack { search.stringValue = ""; load(history.urls[history.index - 1], historyIndex: history.index - 1) }
    }
    @objc func goForward() { if history.canGoForward { search.stringValue = ""; load(history.urls[history.index + 1], historyIndex: history.index + 1) } }
    @objc func goUp() { navigate(current.deletingLastPathComponent()) }
    @objc func focusAddress() {
        returnToFiles()
        if renameTarget != nil { finishRename(commit: false) }
        breadcrumb.beginEditing()
    }
    @objc private func addressEntered() {
        let text = address.currentEditor()?.string ?? address.stringValue
        let path = NSString(string: text).expandingTildeInPath
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : current.appendingPathComponent(path)
        navigate(url)
    }
    @objc func chooseFolder() {
        guard !fileOperationInProgress, let window else { return }
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false; panel.prompt = "打开文件夹"; panel.directoryURL = current
        panel.beginSheetModal(for: window) { [weak self] result in
            if result == .OK, let url = panel.url { self?.navigate(url) }
        }
    }
    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSTextField, field === renameField, renameIssue != nil {
            renameIssue = nil; field.toolTip = renameTarget?.lastPathComponent; updateActivity(); return
        }
        guard obj.object as? NSSearchField === search else { return }
        notice = nil
        filterWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.loadingURL == nil else { return }
            self.displayEntries(selection: [], origin: .zero)
        }
        filterWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10, execute: work)
    }
    @objc func toggleFileExtensions() { manager?.toggleFileExtensions() }

    func applyFileExtensions(_ enabled: Bool) {
        guard showExtensions != enabled else { return }
        showExtensions = enabled
        extensionsButton.state = enabled ? .on : .off
        browser.parentColumn.showExtensions = enabled
        browser.inspector.showExtensions = enabled
        for node in quickRoot.children ?? [] where node.fileShortcut { outline.reloadItem(node) }
        guard didLoadDirectory else { return }
        // Another window may have a live editor. Never replace its text mid-rename.
        guard renameTarget == nil else { deferredRefresh = true; return }
        if displayMode == .details {
            table.reloadData(forRowIndexes: IndexSet(entries.indices), columnIndexes: IndexSet(integer: 0))
        } else {
            let indexes = selectedIndexes
            reloadFileView()
            restoreSelection(indexes)
        }
    }

    @objc func toggleHidden() {
        showHidden.toggle(); hiddenButton.state = showHidden ? .on : .off
        explorerDefaults.set(showHidden, forKey: "showHidden")
        for root in roots { for child in root.children ?? [] where child !== externalNode { child.invalidate() } }
        volumes.refresh()
        outline.reloadData(); load(current)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { displayMode == .details ? entries.count : 0 }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = ExplorerRowView()
        view.backgroundColor = row.isMultiple(of: 2) ? .clear : NSColor.labelColor.withAlphaComponent(0.026)
        return view
    }
    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { ExplorerSidebarRow() }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row), let id = tableColumn?.identifier.rawValue else { return nil }
        let entry = entries[row]
        if id == "name" {
            let cell = tableView.makeView(withIdentifier: NSUserInterfaceItemIdentifier("name"), owner: self) as? ExplorerNameCell ?? ExplorerNameCell()
            cell.representedURL = entry.url
            cell.textField?.stringValue = entry.displayName(showExtensions: showExtensions)
            cell.textField?.toolTip = entry.name
            cell.textField?.setAccessibilityLabel(entry.name)
            if let imageView = cell.imageView { configureIcon(imageView, for: entry, preview: false) }
            updateCutAppearance(cell, url: entry.url)
            return cell
        }
        let value: String
        var compact: String?
        switch id {
        case "modified", "added":
            if let date = id == "modified" ? entry.modified : entry.added {
                value = Self.dateFormatter.string(from: date)
                compact = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
                    ? String(value.dropFirst(5)) : String(value.prefix(10))
            } else { value = "—" }
        case "kind": value = entry.kind
        case "size": value = entry.isDirectory ? "—" : Self.fileSize(entry.size)
        default: value = ""
        }
        let identifier = NSUserInterfaceItemIdentifier(id)
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? ExplorerValueCell ?? ExplorerValueCell()
        cell.identifier = identifier; cell.configure(value, compact: compact)
        cell.textField?.alignment = id == "size" ? .right : .left
        return cell
    }
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "yyyy/MM/dd  HH:mm"; return f
    }()
    private static func fileSize(_ bytes: Int64) -> String {
        bytes < 1000 ? "\(bytes) 字节" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    private func visibleFileIcon(at row: Int) -> NSImageView? {
        guard entries.indices.contains(row) else { return nil }
        if displayMode == .details {
            return (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? ExplorerNameCell)?.imageView
        }
        return (grid.item(at: IndexPath(item: row, section: 0)) as? FileGridItem)?.tile.icon
    }
    // Native tracking can consume mouse-up. Only animate a selection made by direct input.
    func selectionFeedback() {
        let indexes = selectedIndexes
        guard indexes.count == 1, let row = indexes.first,
              let icon = visibleFileIcon(at: row) else { return }
        ExplorerMotion.respond(icon, .select)
        let target = displayMode == .details ? table.rowView(atRow: row, makeIfNecessary: false) : icon.superview
        if let target { ExplorerMotion.light(target, strength: 0.18) }
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        updateState()
    }
    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key, let field = FileSort(rawValue: key) else { return }
        sort = field; ascending = descriptor.ascending
        if loadingURL == nil { displayEntries(selection: selected.map(\.url), origin: .zero, revealSelection: true) }
        let index = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier(key))
        if didLoadDirectory, index >= 0, let header = tableView.headerView {
            ExplorerMotion.light(header, in: header.headerRect(ofColumn: index))
        }
    }
    private func showNotice(_ text: String, kind: ActivityKind = .info) {
        clearNotice?.cancel()
        notice = (text, kind)
        updateActivity()
        let clear = DispatchWorkItem { [weak self] in
            self?.notice = nil; self?.updateActivity()
        }
        clearNotice = clear
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: clear)
    }

    private func updateActivity() { updateActivity(pending: clipboard.pending) }
    private func updateActivity(pending: ExplorerClipboard.Pending?) {
        let text: String
        var kind: ActivityKind = .working
        if fileOperationInProgress {
            text = closingDuringOperation ? "“\(folderName)”：\(operation) 完成后可关闭" : operation
        } else if let ejectingName { text = "正在推出“\(ejectingName)”…" }
        else if renameTarget != nil { text = renameIssue ?? "正在重命名"; kind = renameIssue == nil ? .rename : .failure }
        else if let loadingURL { text = reading ? "正在读取“\(loadingURL.lastPathComponent)”…" : "" }
        else if let target = highlightedFileDestination { text = "移到“\(target.lastPathComponent)”"; kind = .cut }
        else if let notice { text = notice.text; kind = notice.kind }
        else if let opening = openingURLs.first { text = "正在打开“\(opening.lastPathComponent)”…" }
        else if let pending { text = pending.label; kind = pending.move ? .cut : (pending.local ? .copy : .paste) }
        else { text = "" }
        let changed = kind != activityKind
        if changed {
            let icon = kind.icon
            activityIcon.image = NSImage(systemSymbolName: icon.symbol, accessibilityDescription: nil)
            activityIcon.contentTintColor = icon.color
            activity.textColor = kind == .failure ? .systemRed : ExplorerStyle.secondaryText
            activityKind = kind
        }
        let appearing = activityIcon.isHidden && !text.isEmpty
        activityIcon.isHidden = text.isEmpty
        if activity.stringValue != text { activity.stringValue = text; activity.toolTip = text.isEmpty ? nil : text }
        if (changed || appearing) && !text.isEmpty {
            ExplorerMotion.respond(activityIcon, .result)
            ExplorerMotion.reveal(activity, distance: 5)
        }
    }

    private func updateEmptyState(pending: ExplorerClipboard.Pending?) {
        let wasHidden = emptyLabel.isHidden
        emptyLabel.isHidden = loadingURL != nil || !entries.isEmpty || (!didLoadDirectory && readFailure == nil)
        guard !emptyLabel.isHidden else { return }
        let title: String, detail: String
        if let readFailure { title = "无法读取文件夹"; detail = readFailure }
        else if !search.stringValue.isEmpty {
            let filter = search.stringValue
            let short = filter.count > 48 ? String(filter.prefix(28)) + "…" + filter.suffix(16) : filter
            title = "没有匹配“\(short)”的项目"; detail = "清除筛选后可查看全部项目"
        } else {
            title = "此文件夹为空"
            if let pending { detail = "可粘贴 \(pending.urls.count) 项到“\(folderName)”" }
            else { detail = "" }
        }
        let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center
        paragraph.paragraphSpacing = 5; paragraph.lineBreakMode = .byCharWrapping
        let message = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: ExplorerStyle.text, .paragraphStyle: paragraph
        ])
        if !detail.isEmpty {
            message.append(NSAttributedString(string: "\n" + detail, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: ExplorerStyle.secondaryText, .paragraphStyle: paragraph
            ]))
        }
        emptyLabel.attributedStringValue = message
        emptyLabel.toolTip = search.stringValue.isEmpty ? current.path : search.stringValue
        if wasHidden { ExplorerMotion.reveal(emptyLabel, distance: 12) }
    }

    private func updateState() {
        manager?.quickLook.selectionChanged(in: self)
        let available = !busy && renameTarget == nil && loadingURL == nil
        back.isEnabled = history.canGoBack && !fileOperationInProgress; forward.isEnabled = history.canGoForward && !fileOperationInProgress
        up.isEnabled = current.path != "/" && !fileOperationInProgress
        let count = selected.count
        let total = search.stringValue.isEmpty ? "\(entries.count) 个项目" : "匹配 \(entries.count) 项，共 \(directoryEntries.count) 项"
        status.stringValue = total + (count > 0 ? "    已选择 \(count) 项" : "") + (showHidden ? "    显示隐藏项目" : "")
        if showingDesk { status.stringValue = desk?.status ?? "" }
        actionButtons["desk"]?.isEnabled = available
        let pending = clipboard.pending
        updateActivity(pending: pending)
        updateEmptyState(pending: available && didLoadDirectory ? pending : nil)
        actionButtons["choose"]?.isEnabled = !fileOperationInProgress
        for key in ["copy", "cut", "trash", "open", "properties"] { actionButtons[key]?.isEnabled = count > 0 && available }
        actionButtons["rename"]?.isEnabled = count == 1 && available
        actionButtons["new"]?.isEnabled = didLoadDirectory && available
        newButton.isEnabled = didLoadDirectory && available
        actionButtons["all"]?.isEnabled = !entries.isEmpty && available
        actionButtons["path"]?.isEnabled = canCopyPath
        updatePathBar()
        actionButtons["paste"]?.isEnabled = pending != nil && available && didLoadDirectory
        actionButtons["compress"]?.isEnabled = count > 0 && available
        actionButtons["extract"]?.isEnabled = count == 1 && selected.first.map { !$0.isDirectory && ArchiveService.canExtract($0.url) } == true && available
        syncBrowser()
        // Keep keyboard focus and scrolling stable while a folder loads; file actions check loadingURL.
        table.isEnabled = !busy
        grid.isSelectable = !busy
        layoutPicker.isEnabled = available && didLoadDirectory
        extensionsButton.isEnabled = !busy && renameTarget == nil
        layoutButtons.forEach { $0.isEnabled = layoutPicker.isEnabled }
        outline.isEnabled = !fileOperationInProgress
        address.isEnabled = !fileOperationInProgress
        for row in 0..<outline.numberOfRows {
            guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) else { continue }
            if let button = (cell as? SidebarCell)?.eject, let volume = button.volume {
                button.isEnabled = !fileOperationInProgress && renameTarget == nil && !volumes.isEjecting(volume)
            }
        }
    }
    private func updateCutAppearance(_ cell: NSTableCellView, url: URL) {
        let cut = clipboard.isCut(url)
        cell.imageView?.alphaValue = cut ? 0.4 : 1
    }
    private func reloadPreservingSelection() {
        guard renameTarget == nil else { return }
        if displayMode != .details {
            for case let item as FileGridItem in grid.visibleItems() {
                if let url = item.representedURL { item.showCut(clipboard.isCut(url)) }
                item.tile.refreshAppearance()
            }
            outline.needsDisplay = true
            return
        }
        let visible = table.rows(in: table.visibleRect)
        guard visible.location != NSNotFound else { return }
        for row in visible.location..<NSMaxRange(visible) {
            if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? ExplorerNameCell,
               let url = cell.representedURL { updateCutAppearance(cell, url: url) }
        }
        table.needsDisplay = true; outline.needsDisplay = true
    }
    private func configureIcon(_ view: NSImageView, for entry: FileEntry, preview: Bool) {
        view.layer?.removeAnimation(forKey: ExplorerMotion.feedbackKey)
        if entry.isBrowsableDirectory && !entry.isSymbolicLink {
            view.image = ExplorerStyle.folderIcon
            view.contentTintColor = nil
        } else {
            view.contentTintColor = nil
            view.image = icon(for: entry, preview: preview)
        }
    }
    private func icon(for entry: FileEntry, preview: Bool) -> NSImage? {
        let isPicture = !entry.isDirectory && !entry.isSymbolicLink && FilePreview.imageExtensions.contains(entry.url.pathExtension.lowercased())
        let thumbnail = preview && isPicture
        let key = entry.url.path + "|" + String(entry.modified.timeIntervalSince1970) + (thumbnail ? "|preview" : "|icon")
        if let image = icons.object(forKey: key as NSString) { return image }
        if pendingIcons.insert(key).inserted {
            iconQueue.addOperation { [weak self] in
                let image = (thumbnail ? FilePreview.thumbnail(at: entry.url) : nil) ?? NSWorkspace.shared.icon(forFile: entry.url.path)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.icons.countLimit = 256
                    self.icons.setObject(image, forKey: key as NSString)
                    self.pendingIcons.remove(key)
                    if !thumbnail { self.browser.pathBar.setIcon(image, for: entry.url) }
                    guard let row = self.entries.firstIndex(where: { $0.url == entry.url && $0.modified == entry.modified }) else { return }
                    // A recycled tile (or a later layout) may now need a different image.
                    if self.displayMode == .details {
                        if !thumbnail, let cell = self.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? ExplorerNameCell,
                           cell.representedURL == entry.url { cell.imageView?.image = image }
                    } else if let item = self.grid.item(at: IndexPath(item: row, section: 0)) as? FileGridItem,
                              item.representedURL == entry.url, thumbnail == (self.displayMode.showsPreviews && isPicture) {
                        item.tile.icon.image = image
                    }
                }
            }
        }
        return NSImage(named: entry.isPackage ? NSImage.applicationIconName : NSImage.multipleDocumentsName)
    }
    func windowDidBecomeKey(_ notification: Notification) { reloadPreservingSelection(); updateState() }
    func windowDidResignKey(_ notification: Notification) {
        cancelClickRename(); grid.hoveredTile = nil; desk?.hoveredButton = nil; reloadPreservingSelection()
    }

    override func viewWillDisappear() {
        cancelClickRename()
        super.viewWillDisappear()
    }

    func openFileItem(at row: Int, in pane: NSView) {
        guard pane === fileView, entries.indices.contains(row) else { return }
        openEntries([entries[row]])
    }
    @objc func openSelected() { openEntries(selected) }
    private func launchApplication(_ url: URL, name: String) {
        guard openingURLs.insert(url).inserted else { return }
        notice = nil; updateActivity()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = NSApp.activationPolicy() != .prohibited
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { [weak self] application, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.openingURLs.remove(url)
                if let error {
                    self.showNotice("打开失败", kind: .failure)
                    self.showError("无法打开“\(name)”", error.localizedDescription)
                } else if application != nil { self.showNotice("已打开“\(name)”", kind: .success) }
                else { self.updateActivity() }
            }
        }
    }

    private func openEntries(_ values: [FileEntry]) {
        guard !busy, loadingURL == nil, renameTarget == nil else { return }
        if values.count == 1, let entry = values.first, entry.isBrowsableDirectory { navigate(entry.url); return }
        if values.count == 1, let entry = values.first, !entry.isDirectory, ArchiveService.canExtract(entry.url) {
            presentExtraction(entry.url, destination: current); return
        }
        for entry in values {
            if entry.isPackage && entry.url.pathExtension.lowercased() == "app" {
                launchApplication(entry.url, name: entry.name)
            } else if !NSWorkspace.shared.open(entry.url) {
                showError("无法打开", "没有可用的应用打开“\(entry.name)”。")
            }
        }
    }
    @objc private func showPackageContents() {
        guard selected.count == 1, let entry = selected.first, entry.isPackage else { return }
        navigate(entry.url)
    }
    @objc func selectEverything() {
        guard !busy, loadingURL == nil, renameTarget == nil else { return }
        if displayMode == .details { table.selectAll(nil) } else { grid.selectAll(nil) }
    }
    @objc func copySelected() { putClipboard(cut: false) }
    @objc func cutSelected() { putClipboard(cut: true) }
    private func putClipboard(cut: Bool) {
        guard !busy, loadingURL == nil, renameTarget == nil, !selected.isEmpty else { return }
        let urls = selected.map(\.url)
        guard clipboard.put(urls, cut: cut) else { showError("无法写入剪贴板", "请重新选择文件后再试。"); return }
    }
    private func updatePathBar() {
        let bar = browser.pathBar
        let items = showingDesk ? [] : selected
        let item = items.count == 1 ? items.first : nil
        let url = showingDesk ? desk?.highlighted : item?.url ?? loadedFolder
        if bar.isHidden != (url == nil) {
            bar.isHidden = url == nil; browser.needsLayout = true
        }
        bar.show(url, count: items.count, canCopy: canCopyPath)
        if showingDesk, let url { bar.setIcon(desk?.highlightedIcon, for: url) }
        else if let item, !item.isBrowsableDirectory { bar.setIcon(icon(for: item, preview: false), for: item.url) }
    }

    private var pathActionsAvailable: Bool {
        !fileOperationInProgress && renameTarget == nil && loadingURL == nil && window?.attachedSheet == nil
    }

    private func pickPath(_ url: URL) {
        guard pathActionsAvailable else { return }
        if showingDesk, desk?.highlighted == url { revealPath(url) }
        else if let row = entries.firstIndex(where: { $0.url == url && !$0.isBrowsableDirectory }), !showingDesk {
            revealFile(at: row); window?.makeFirstResponder(fileView)
        } else { navigate(url) }
    }

    private func revealPath(_ url: URL, then command: (() -> Void)? = nil) {
        guard pathActionsAvailable, url.path != "/" else { return }
        returnToFiles(); search.stringValue = ""
        load(url.deletingLastPathComponent(), visit: true, select: [url]) { [weak self] in
            guard let self, self.group?.selected === self, self.pathActionsAvailable, !self.busy else { return }
            guard self.selected.map(\.url) == [url] else {
                self.showNotice("没有找到“\(url.lastPathComponent)”，请检查位置或显示隐藏项目", kind: .failure)
                return
            }
            self.window?.makeFirstResponder(self.fileView)
            command?()
        }
    }

    private func copyPathItem(for url: URL, named: Bool = false) -> NSMenuItem {
        let name = ExplorerPathBar.label(url)
        let short = name.count > 38 ? String(name.prefix(22)) + "…" + name.suffix(12) : name
        let title = named ? "将“\(short)”拷贝为路径名称" : "复制路径"
        return PathMenuItem(title, url: url) { [weak self] in self?.copyPaths([url]) }
    }

    private func applicationMenu(for app: DeskApplication, pinned: Bool) -> NSMenu {
        let url = app.url, menu = NSMenu()
        func add(_ title: String, _ perform: @escaping (ExplorerWindowController) -> Void) {
            menu.addItem(PathMenuItem(title, url: url) { [weak self] in
                guard let self, self.showingDesk, self.pathActionsAvailable, self.group?.selected === self,
                      self.desk?.apps.contains(app) == true else { return }
                perform(self)
            })
        }
        add("打开") { $0.desk?.onLaunch?(app) }
        add("显示包内容") { $0.navigate(url) }
        add("在所在文件夹中显示") { $0.revealPath(url) }
        add(pinned ? "取消固定" : "固定到工作台") { $0.desk?.pins.toggle(url) }
        menu.addItem(.separator())
        add("复制") { page in
            if !page.clipboard.put([url], cut: false) { page.showError("无法写入剪贴板", "请重新选择应用后再试。") }
        }
        menu.addItem(copyPathItem(for: url))
        menu.addItem(.separator())
        add("显示简介") { $0.inspectPath(url) }
        add("快速查看") { page in page.revealPath(url) { [weak page] in page?.quickLookSelected() } }
        add("重命名") { page in page.revealPath(url) { [weak page] in page?.renameSelected() } }
        add("压缩…") { page in page.revealPath(url) { [weak page] in page?.compressSelected() } }
        menu.addItem(.separator())
        add("移到废纸篓…") { page in page.revealPath(url) { [weak page] in page?.trashSelected() } }
        return menu
    }

    private func pathMenu(for url: URL) -> NSMenu {
        let menu = NSMenu(); menu.autoenablesItems = false
        let app = showingDesk ? desk?.apps.first { $0.url == url } : nil
        let file = showingDesk ? nil : entries.first { $0.url == url }
        let open = PathMenuItem("打开", url: url) { [weak self] in
            guard let self, self.pathActionsAvailable else { return }
            if let app { self.desk?.onLaunch?(app) }
            else if let file { self.openEntries([file]) }
            else { self.navigate(url) }
        }
        open.isEnabled = pathActionsAvailable; menu.addItem(open)
        if url.path != "/" {
            let reveal = PathMenuItem("在上层文件夹中显示", url: url) { [weak self] in self?.revealPath(url) }
            reveal.isEnabled = pathActionsAvailable; menu.addItem(reveal)
        }
        if app != nil || file?.isPackage == true {
            menu.addItem(PathMenuItem("显示包内容", url: url) { [weak self] in self?.navigate(url) })
            menu.items.last?.isEnabled = pathActionsAvailable
        }
        menu.addItem(.separator())
        menu.addItem(PathMenuItem("显示简介", url: url) { [weak self] in self?.inspectPath(url) })
        menu.addItem(copyPathItem(for: url, named: true))
        return menu
    }

    private var canCopyPath: Bool {
        if showingDesk { return desk?.highlighted != nil }
        return didLoadDirectory && !busy && loadingURL == nil && renameTarget == nil
    }

    private var canUsePathShortcut: Bool {
        if let editor = window?.firstResponder as? NSTextView, !showingDesk || editor.hasMarkedText() { return false }
        return canCopyPath
    }

    @objc func copyPath() {
        guard canCopyPath else { return }
        if showingDesk {
            if let app = desk?.highlighted { copyPaths([app]) }
            return
        }
        let urls = selected.map(\.url)
        copyPaths(urls.isEmpty ? [current] : urls)
    }

    private func copyPaths(_ urls: [URL]) {
        guard clipboard.putPaths(urls.map(\.path)) else {
            pathConfirmation.dismiss(); showError("无法复制路径", "请重试。"); return
        }
        showNotice(urls.count == 1 ? "已复制路径" : "已复制 \(urls.count) 项的路径", kind: .copy)
        pathConfirmation.show(over: showingDesk ? browser : browser.viewport)
    }
    @objc func pasteFiles() {
        guard !busy, loadingURL == nil, renameTarget == nil, didLoadDirectory,
              let transfer = clipboard.beginTransfer() else { return }
        performTransfer(transfer, into: current)
    }

    private struct OpenFolderTransfer {
        let sources: [URL]
        let target: URL
        let move: Bool
    }

    // A refresh keeps the destination valid; navigation to a different path does not.
    private var transferDestination: URL? {
        guard !busy, loadingURL == nil || loadingURL == current, renameTarget == nil,
              group?.hostWindow?.attachedSheet == nil else { return nil }
        return loadedFolder
    }

    private func openDestinations(for sources: [URL]) -> [URL] {
        var seen = Set([resolvedDirectory])
        return (manager?.controllers ?? []).compactMap { page in
            guard let target = page.transferDestination,
                  !sources.contains(where: { target.path == $0.path || target.path.hasPrefix($0.path + "/") }),
                  seen.insert(page.resolvedDirectory).inserted else { return nil }
            return target
        }
    }

    @objc private func sendToOpenFolder(_ sender: NSMenuItem) {
        guard let plan = sender.representedObject as? OpenFolderTransfer, !busy, loadingURL == nil,
              renameTarget == nil, group?.selected === self, window?.attachedSheet == nil,
              plan.sources == selected.map(\.url), openDestinations(for: plan.sources).contains(plan.target),
              let transfer = clipboard.beginDirectTransfer(plan.sources, move: plan.move) else {
            showNotice("所选项目或目标目录已变化，请重新选择", kind: .failure); return
        }
        performTransfer(transfer, into: plan.target, toOpenFolder: true)
    }

    private func performTransfer(_ transfer: ExplorerClipboard.Transfer, into destination: URL, toOpenFolder: Bool = false) {
        let clipboard = self.clipboard
        let target = destination.path == "/" ? "Macintosh HD" : destination.lastPathComponent
        setBusy(true, message: transfer.move ? "正在移到“\(target)”…" : "正在复制到“\(target)”…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = FileService().transfer(transfer.urls, to: destination, move: transfer.move)
            DispatchQueue.main.async {
                clipboard.finish(transfer, result: result)
                guard let self else { return }
                self.setBusy(false, message: "")
                let inCurrentFolder = destination == self.current
                let selection: [URL]
                let message: String
                if result.failures.isEmpty {
                    if toOpenFolder { selection = transfer.move ? [] : transfer.urls }
                    else { selection = inCurrentFolder ? result.completed : [destination] }
                    message = "\(transfer.move ? "已移至" : "已复制到")“\(target)” · \(result.completed.count) 项"
                } else {
                    selection = inCurrentFolder ? result.completed : result.remainingSources
                    message = "\(result.completed.count) 项成功，\(result.failures.count) 项未完成"
                }
                self.load(self.current, select: selection, message: message, kind: result.failures.isEmpty ? .success : .failure)
                if toOpenFolder && !result.completed.isEmpty {
                    for page in self.manager?.controllers ?? [] where page.transferDestination == destination {
                        page.load(destination)
                    }
                }
                if !result.failures.isEmpty { self.showError(message, result.failures.joined(separator: "\n")) }
            }
        }
    }
    @objc func newFolder() {
        guard !busy, loadingURL == nil, didLoadDirectory, renameTarget == nil else { return }
        do {
            let url = try service.createFolder(in: current, name: service.availableFolderName(in: current))
            renameAfterLoad = url
            search.stringValue = ""
            load(current, select: [url], message: "已在当前文件夹新增文件夹", kind: .success)
        } catch { showError("无法新建文件夹", error.localizedDescription) }
    }
    @objc func compressSelected() {
        guard !busy, loadingURL == nil, renameTarget == nil, !selected.isEmpty, let window else { return }
        let sources = selected.map(\.url), destination = current
        let options = ArchiveOptionsView(name: ArchiveService.defaultName(sources), destination: destination, count: sources.count)
        options.present(on: window) { [weak self] in
            guard let self else { return }
            let format = options.format, name = options.name, password = options.password, volumes = options.volumeBytes
            self.performCompression(sources: sources, destination: destination, format: format, name: name, password: password, volumeBytes: volumes)
        }
    }
    func performCompression(sources: [URL], destination: URL, format: ArchiveFormat, name: String, password: String, volumeBytes: Int64?) {
        let service = archiveService
        runArchive(success: "已生成压缩结果") { cancellation, progress in
            try service.compress(sources, in: destination, format: format, name: name, password: password, volumeBytes: volumeBytes, cancellation: cancellation, progress: progress)
        }
    }
    @objc func extractSelected() {
        guard let source = extractableSelection else { return }
        presentExtraction(source, destination: current)
    }
    @objc func extractToFolder() {
        guard let source = extractableSelection, let window else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = true; panel.allowsMultipleSelection = false; panel.directoryURL = current
        panel.message = "选择保存位置；将在里面新建解压文件夹。"; panel.prompt = "选择位置"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let destination = panel.url else { return }
            self?.presentExtraction(source, destination: destination)
        }
    }
    private var extractableSelection: URL? {
        guard !busy, loadingURL == nil, renameTarget == nil, selected.count == 1,
              let entry = selected.first, !entry.isDirectory, ArchiveService.canExtract(entry.url) else { return nil }
        return entry.url
    }
    private func presentExtraction(_ source: URL, destination: URL) {
        guard !busy, let window else { return }
        let alert = NSAlert(); alert.messageText = "解压“\(source.lastPathComponent)”"
        alert.informativeText = "原压缩包保留，同名文件夹自动编号。分卷请放在同一目录。"
        let password = NSSecureTextField()
        password.placeholderString = "未加密可留空"; password.setAccessibilityLabel("解压密码")
        alert.accessoryView = detailGrid([("新建文件夹", ArchiveService.extractionName(source)), ("保存到", destination.path)], password: password)
        alert.addButton(withTitle: "解压"); alert.addButton(withTitle: "取消")
        present(alert, on: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            self.performExtraction(source: source, destination: destination, password: password.stringValue)
        }
    }
    func performExtraction(source: URL, destination: URL, password: String) {
        let service = archiveService
        runArchive(success: "已解压到新文件夹") { cancellation, progress in
            try service.extract(source, in: destination, password: password, cancellation: cancellation, progress: progress)
        }
    }
    private func runArchive(success: String, operation: @escaping (ArchiveCancellation, @escaping (ArchiveProgress) -> Void) throws -> URL) {
        guard !busy, loadingURL == nil, renameTarget == nil else { return }
        let cancellation = ArchiveCancellation(); archiveCancellation = cancellation
        archiveCancel.isHidden = false; archiveCancel.isEnabled = true
        archiveProgress.isHidden = false; archiveProgress.isIndeterminate = true; archiveProgress.startAnimation(nil)
        ExplorerMotion.reveal(archiveProgress, distance: 4)
        ExplorerMotion.reveal(archiveCancel, distance: 4)
        setBusy(true, message: "正在准备…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try operation(cancellation) { update in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.archiveCancellation === cancellation, self.archiveCancel.isEnabled else { return }
                    self.operation = update.stage + (update.percent.map { " \($0)%" } ?? "…")
                    self.updateActivity(pending: nil)
                    if let percent = update.percent { self.archiveProgress.isIndeterminate = false; self.archiveProgress.doubleValue = Double(percent) }
                    else { self.archiveProgress.isIndeterminate = true; self.archiveProgress.startAnimation(nil) }
                }
            } }
            DispatchQueue.main.async {
                guard let self else { return }
                self.archiveCancellation = nil; self.archiveCancel.isHidden = true
                self.archiveProgress.stopAnimation(nil); self.archiveProgress.isHidden = true
                self.setBusy(false, message: "")
                switch result {
                case .success(let url):
                    self.search.stringValue = ""
                    self.load(url.deletingLastPathComponent(), visit: url.deletingLastPathComponent() != self.current, select: [url], message: success + "：" + url.lastPathComponent, kind: .success)
                case .failure(let error):
                    if case ArchiveServiceError.cancelled = error { self.load(self.current, message: "已取消，原文件保留") }
                    else { self.load(self.current, message: "压缩／解压未完成", kind: .failure); self.showError("压缩／解压未完成", error.localizedDescription) }
                }
            }
        }
    }
    @objc private func cancelArchive() {
        archiveCancellation?.cancel(); archiveCancel.isEnabled = false
        operation = "正在取消并清理本次临时文件…"; updateActivity(pending: nil)
    }
    private func selectedName(at point: NSPoint, in pane: NSView) -> URL? {
        guard pane === fileView, !busy, loadingURL == nil, renameTarget == nil, window?.attachedSheet == nil,
              selectedIndexes.count == 1, let index = selectedIndexes.first, entries.indices.contains(index) else { return nil }
        let location = pane.convert(point, from: nil)
        guard pane.visibleRect.contains(location) else { return nil }
        let field: ExplorerFilenameField?
        if pane === table {
            guard table.row(at: location) == index else { return nil }
            field = (table.view(atColumn: 0, row: index, makeIfNecessary: false) as? ExplorerNameCell)?.textField as? ExplorerFilenameField
        } else {
            let path = IndexPath(item: index, section: 0)
            guard grid.indexPathForItem(at: location) == path else { return nil }
            field = (grid.item(at: path) as? FileGridItem)?.tile.name
        }
        return field?.containsName(at: point) == true ? entries[index].url : nil
    }

    func cancelClickRename() {
        namePress = nil
        clickRename?.cancel()
        clickRename = nil
    }

    func beginNameClick(_ event: NSEvent, in pane: NSView) {
        cancelClickRename()
        guard event.clickCount == 1, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              let url = selectedName(at: event.locationInWindow, in: pane) else { return }
        namePress = (url, event.locationInWindow)
    }

    // AppKit sometimes consumes the button-up inside its native selection tracking loop.
    // If it returns while the button is still down, the normal mouseUp handles the release.
    func finishTrackedClickIfReleased(_ down: NSEvent, in pane: NSView) {
        guard namePress != nil, NSEvent.pressedMouseButtons & 1 == 0 else { return }
        let last = NSApp.currentEvent
        let up = last?.type == .leftMouseUp && last?.window === pane.window ? last : nil
        finishNameClick(at: up?.locationInWindow ?? down.locationInWindow, in: pane)
    }

    func finishNameClick(at point: NSPoint, in pane: NSView) {
        guard let press = namePress else { return }
        namePress = nil
        guard hypot(point.x - press.point.x, point.y - press.point.y) < 4,
              selectedName(at: point, in: pane) == press.url else { return }
        let work = DispatchWorkItem { [weak self, weak pane] in
            guard let self, let pane, self.fileView === pane, self.group?.selected === self,
                  let window = self.window, window.firstResponder === pane, window.attachedSheet == nil,
                  self.selected.count == 1, self.selected.first?.url == press.url else { return }
            self.renameSelected()
        }
        clickRename = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
    }

    @objc func renameSelected() {
        cancelClickRename()
        guard !busy, loadingURL == nil, renameTarget == nil, selected.count == 1, let entry = selected.first else { return }
        guard let row = selectedIndexes.first else { return }
        revealFile(at: row)
        let field: NSTextField?
        if displayMode == .details {
            field = (table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField
        } else {
            grid.layoutSubtreeIfNeeded()
            field = (grid.item(at: IndexPath(item: row, section: 0)) as? FileGridItem)?.tile.name
        }
        guard let input = field else { return }
        renameTarget = entry.url
        renameField = input
        input.delegate = self
        input.isEditable = true
        if displayMode.showsPreviews {
            input.cell?.usesSingleLineMode = true; input.cell?.isScrollable = true; input.alignment = .left
        }
        input.stringValue = entry.name
        input.isSelectable = true
        input.isBordered = true
        input.drawsBackground = true
        input.backgroundColor = .textBackgroundColor
        input.focusRingType = .exterior
        input.alphaValue = 1
        input.setAccessibilityLabel("重命名文件")
        window?.makeFirstResponder(input)
        ExplorerMotion.focus(input)
        let stem = entry.isBrowsableDirectory || entry.url.pathExtension.isEmpty ? entry.name : entry.url.deletingPathExtension().lastPathComponent
        (input.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: 0, length: (stem as NSString).length))
        notice = nil
        updateState()
    }
    private func finishRename(commit: Bool, correcting: Bool = false) {
        guard let source = renameTarget, let field = renameField else { return }
        let name = field.currentEditor()?.string ?? field.stringValue
        let result = commit ? Result { try service.rename(source, to: name) } : nil
        if correcting, case .failure(let error) = result, error is FileServiceError {
            renameIssue = error.localizedDescription; field.toolTip = renameIssue
            ExplorerMotion.focus(field, error: true)
            updateActivity(); return
        }
        renameTarget = nil; renameField = nil; renameIssue = nil
        field.layer?.removeAnimation(forKey: ExplorerMotion.focusKey)
        field.isEditable = false
        field.isSelectable = false
        field.isBordered = false
        field.drawsBackground = false
        let original = entries.first { $0.url == source }
        field.stringValue = original?.displayName(showExtensions: showExtensions) ?? source.lastPathComponent
        field.toolTip = source.lastPathComponent; field.setAccessibilityLabel(source.lastPathComponent)
        if let tile = field.superview as? FileTileView, let original {
            field.cell?.isScrollable = false
            tile.configure(entry: original, mode: displayMode, showExtensions: showExtensions)
        }
        field.superview?.needsLayout = true
        window?.makeFirstResponder(fileView)
        let needsRefresh = deferredRefresh
        deferredRefresh = false
        if let result {
            do {
                let target = try result.get()
                load(current, select: [target], message: name == source.lastPathComponent ? nil : "已重命名为“\(name)”", kind: .success)
            } catch {
                load(current, select: [source])
                showError("无法重命名", error.localizedDescription)
            }
        } else if needsRefresh {
            load(current, select: [source])
        } else {
            reloadPreservingSelection(); updateState(); showNotice("已取消改名")
        }
    }
    func controlTextDidEndEditing(_ obj: Notification) {
        if let field = obj.object as? NSTextField, field === renameField { finishRename(commit: true) }
        else if obj.object as? NSTextField === address { breadcrumb.showPath(current) }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === renameField {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) { finishRename(commit: true, correcting: true); return true }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) { finishRename(commit: false); return true }
        } else if control === address {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) { addressEntered(); window?.makeFirstResponder(fileView); return true }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) { breadcrumb.showPath(current); window?.makeFirstResponder(fileView); return true }
        }
        return false
    }
    @objc func trashSelected() {
        let values = selected; guard !busy, loadingURL == nil, !values.isEmpty, let window else { return }
        let alert = NSAlert(); alert.alertStyle = .warning
        alert.messageText = "将 \(values.count) 个项目移到废纸篓？"
        let rows = values.prefix(6).enumerated().map { ($0.offset == 0 ? "项目" : "", $0.element.name) }
        let remainder: [(String, String)] = values.count > 6 ? [("", "另有 \(values.count - 6) 项")] : []
        alert.accessoryView = detailGrid(rows + remainder + [("位置", current.path)])
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "移到废纸篓").hasDestructiveAction = true
        present(alert, on: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self else { return }
            self.setBusy(true, message: "正在移到废纸篓…")
            NSWorkspace.shared.recycle(values.map(\.url)) { _, error in
                DispatchQueue.main.async {
                    self.setBusy(false, message: ""); self.load(self.current)
                    if let error { self.showError("部分项目未能移到废纸篓", error.localizedDescription) }
                }
            }
        }
    }
    private func detailGrid(_ rows: [(String, String)], password: NSSecureTextField? = nil, breakdown: SelectionBreakdown? = nil) -> NSView {
        let grid = NSGridView()
        grid.rowSpacing = 7; grid.columnSpacing = 12
        func add(_ title: String, _ value: NSView) {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 12); label.textColor = .secondaryLabelColor
            grid.addRow(with: [label, value])
        }
        if let breakdown { add("数量", breakdown) }
        for (key, text) in rows {
            let value = NSTextField(labelWithString: text)
            value.isSelectable = true; value.toolTip = text
            value.font = .systemFont(ofSize: 12); value.lineBreakMode = .byTruncatingMiddle
            value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            value.setAccessibilityLabel(key.isEmpty ? "项目" : key)
            add(key, value)
        }
        if let password { add("密码", password) }
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .fill; grid.column(at: 1).width = 294
        grid.setFrameSize(grid.fittingSize)
        return grid
    }
    @objc func showProperties() {
        guard !showingDesk else { return }
        presentProperties(selected)
    }

    private func inspectPath(_ url: URL) {
        let generation = loadingGeneration, deskVisible = showingDesk
        directoryQueue.addOperation { [weak self] in
            let result = Result { try FileService().entry(at: URL(fileURLWithPath: url.path, isDirectory: url.hasDirectoryPath)) }
            DispatchQueue.main.async {
                guard let self, self.group?.selected === self, self.loadingGeneration == generation,
                      self.showingDesk == deskVisible, self.window?.attachedSheet == nil else { return }
                switch result {
                case .success(let entry): self.presentProperties([entry])
                case .failure(let error): self.showError("无法显示简介", error.localizedDescription)
                }
            }
        }
    }

    private func presentProperties(_ values: [FileEntry]) {
        guard !values.isEmpty, let window else { return }
        let alert = NSAlert(); alert.messageText = values.count == 1 ? ExplorerPathBar.label(values[0].url) : "\(values.count) 个项目的属性"
        let files = values.filter { !$0.isDirectory }
        let size = Self.fileSize(files.reduce(Int64(0)) { $0 + $1.size })
        let rows: [(String, String)]
        var breakdown: SelectionBreakdown?
        if let item = values.first, values.count == 1 {
            let path = item.url.path
            rows = [("类型", item.kind), ("位置", path), ("大小", item.isDirectory ? "文件夹大小未计算" : size),
                    ("修改日期", Self.dateFormatter.string(from: item.modified)),
                    ("可读", FileManager.default.isReadableFile(atPath: path) ? "是" : "否"),
                    ("可写", FileManager.default.isWritableFile(atPath: path) ? "是" : "否")]
        } else {
            breakdown = SelectionBreakdown(files: files.count, folders: values.count - files.count)
            rows = [("位置", current.path),
                    ("文件合计", size + "（不含文件夹内的内容）")]
        }
        alert.accessoryView = detailGrid(rows, breakdown: breakdown)
        alert.addButton(withTitle: "好"); present(alert, on: window)
        breakdown?.highlightCounts()
    }
    // Keep NSAlert's own button targets, default key, destructive role and return codes intact.
    private func present(_ alert: NSAlert, on window: NSWindow,
                         completion: ((NSApplication.ModalResponse) -> Void)? = nil) {
        alertButtons = alert.buttons.map(ExplorerButtonFeedback.init)
        alert.beginSheetModal(for: window) { [weak self] response in
            self?.alertButtons = []
            completion?(response)
        }
        if let accessory = alert.accessoryView { ExplorerMotion.reveal(accessory) }
    }
    private func setBusy(_ value: Bool, message: String) {
        if value { responderBeforeBusy = window?.firstResponder }
        fileOperationInProgress = value
        if value { loadingGeneration += 1; loadingURL = nil; loadNotice?.cancel(); directoryQueue.cancelAllOperations() }
        operation = message; closingDuringOperation = false; notice = nil; updateState()
        if !value {
            if window?.firstResponder === window,
               responderBeforeBusy === fileView || responderBeforeBusy === outline {
                window?.makeFirstResponder(responderBeforeBusy)
            }
            responderBeforeBusy = nil
        }
    }
    private func showError(_ title: String, _ detail: String) {
        guard let window else { pendingError = (title, detail); return }
        let alert = NSAlert(); alert.alertStyle = .warning; alert.messageText = title; alert.informativeText = detail
        alert.addButton(withTitle: "好"); present(alert, on: window)
    }
    func contextMenu(clickedRow: Int? = nil) -> NSMenu {
        let menu = NSMenu(); menu.autoenablesItems = false
        let values = selected
        let available = !busy && loadingURL == nil && renameTarget == nil
        let folder = clickedRow.flatMap { entries.indices.contains($0) && entries[$0].isBrowsableDirectory ? entries[$0].url : nil }
        @discardableResult func add(_ title: String, _ action: Selector, _ enabled: Bool = true) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self; item.isEnabled = available && enabled
            return item
        }
        func terminal() {
            let item = add(folder == nil ? "在当前目录打开终端" : "在此文件夹打开终端", #selector(openTerminal(_:)), canOpenTerminal)
            item.representedObject = folder ?? current
        }
        let paste = didLoadDirectory && clipboard.canPaste
        if values.isEmpty {
            add("粘贴", #selector(pasteFiles), paste).toolTip = current.path
            add("新建文件夹", #selector(newFolder), didLoadDirectory)
            menu.addItem(.separator())
            add("复制当前路径", #selector(copyPath), didLoadDirectory)
            terminal()
            return menu
        }
        add("打开", #selector(openSelected))
        if values.count == 1, let entry = values.first {
            if entry.isBrowsableDirectory {
                add("在新标签页中打开", #selector(openSelectedInNewTab), manager != nil)
                add("在新窗口中打开", #selector(openSelectedInNewWindow), manager != nil)
            }
            if entry.isPackage { add("显示包内容", #selector(showPackageContents)) }
        }
        add("快速查看", #selector(quickLookSelected))
        if values.allSatisfy({ !$0.isPackage && !$0.isSymbolicLink }) {
            let canAdd = values.contains { !quickAccess.paths.contains($0.url.standardizedFileURL.path) }
            add(canAdd ? "固定到快速访问" : "已固定到快速访问", #selector(pinSelectedItems), canAdd)
        }
        if folder != nil { terminal() }
        menu.addItem(.separator())
        add("剪切", #selector(cutSelected)); add("复制", #selector(copySelected))
        if values.count == 1 { add("重命名", #selector(renameSelected)) }
        add("复制路径", #selector(copyPath))
        let sources = values.map(\.url)
        let destinations = openDestinations(for: sources)
        if !destinations.isEmpty {
            for move in [false, true] {
                let title = move ? "移动到已打开的文件夹" : "复制到已打开的文件夹"
                let parent = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
                parent.isEnabled = available && !clipboard.isTransferring
                let submenu = NSMenu(title: title); submenu.autoenablesItems = false
                for destination in destinations {
                    let name = destination.path == "/" ? "Macintosh HD" : destination.lastPathComponent
                    let path = (destination.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
                    let label = destination.path == "/" ? name : "\(name)  ·  \(path)"
                    let action = submenu.addItem(withTitle: label, action: #selector(sendToOpenFolder(_:)), keyEquivalent: "")
                    action.toolTip = destination.path; action.target = self
                    action.representedObject = OpenFolderTransfer(sources: sources, target: destination, move: move)
                }
                parent.submenu = submenu
            }
        }
        menu.addItem(.separator())
        add("压缩…", #selector(compressSelected))
        if values.count == 1, let entry = values.first, !entry.isDirectory, ArchiveService.canExtract(entry.url) {
            add("解压到新文件夹…", #selector(extractSelected))
            add("解压到…", #selector(extractToFolder))
        }
        menu.addItem(.separator())
        let short = folderName.count > 24 ? String(folderName.prefix(12)) + "…" + folderName.suffix(10) : folderName
        add("粘贴到当前目录“\(short)”", #selector(pasteFiles), paste).toolTip = current.path
        add("新建文件夹", #selector(newFolder), didLoadDirectory)
        if folder == nil { terminal() }
        menu.addItem(.separator())
        add("移到废纸篓…", #selector(trashSelected)); add("属性", #selector(showProperties))
        return menu
    }
    func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.intersection([.command, .control, .option, .shift]) == [.command, .option],
           event.charactersIgnoringModifiers?.lowercased() == "c" {
            copyPath(); return true
        }
        if event.keyCode == 49, flags.intersection([.command, .control, .option, .shift, .function]).isEmpty {
            if !event.isARepeat { quickLookSelected() }
            return true
        }
        if flags.contains(.command) || flags.contains(.control) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": copySelected(); return true
            case "x": cutSelected(); return true
            case "v": pasteFiles(); return true
            case "a": selectEverything(); return true
            case "l": focusAddress(); return true
            case "r": refresh(); return true
            default: break
            }
        }
        if flags.contains(.option) {
            switch event.keyCode { case 123: goBack(); return true; case 124: goForward(); return true; case 126: goUp(); return true; default: break }
        }
        if browser.showsParent, displayMode == .details, !busy, loadingURL == nil, renameTarget == nil,
           flags.intersection([.control, .command, .option, .shift]).isEmpty {
            if event.keyCode == 124, let folder = selectedFolder {
                navigate(folder); return true
            }
            if event.keyCode == 123, current.path != "/" {
                search.stringValue = ""
                load(current.deletingLastPathComponent(), visit: true, select: [current]); return true
            }
        }
        switch event.keyCode {
        case 36, 76: openSelected(); return true
        case 51, 117: trashSelected(); return true
        case 120: renameSelected(); return true
        case 96: refresh(); return true
        default: return false
        }
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let available = !busy && loadingURL == nil && renameTarget == nil
        switch menuItem.action {
        case #selector(copyPath): return canUsePathShortcut
        case #selector(toggleFileExtensions):
            menuItem.state = showExtensions ? .on : .off
            return extensionsButton.isEnabled
        case #selector(showApplicationDesk), #selector(focusSearch): return showingDesk || available
        case #selector(refresh): return showingDesk || !busy
        case #selector(toggleColumns), #selector(toggleInspector):
            menuItem.state = (menuItem.action == #selector(toggleColumns) ? browser.showsParent : browser.showsInspector) ? .on : .off
            return !busy && renameTarget == nil
        case #selector(chooseLayoutFromMenu(_:)):
            menuItem.state = menuItem.representedObject as? String == displayMode.rawValue ? .on : .off
            return available && didLoadDirectory
        case #selector(mergeFolderWindows(_:)): return manager?.canMerge == true
        case #selector(goUp): return !showingDesk && !fileOperationInProgress
        case #selector(closeFolderTab(_:)), #selector(chooseFolder), #selector(focusAddress): return !fileOperationInProgress
        case #selector(newWindow), #selector(newFolderTab(_:)): return manager != nil
        case #selector(openSelectedInNewWindow), #selector(openSelectedInNewTab): return manager != nil && selectedFolder != nil
        case #selector(openTerminal(_:)): return canOpenTerminal
        case #selector(openSelected), #selector(trashSelected), #selector(showProperties): return available && !selected.isEmpty
        case #selector(quickLookSelected): return !previewSelection.isEmpty
        case #selector(renameSelected): return available && selected.count == 1
        case #selector(newFolder): return available && didLoadDirectory
        case #selector(compressSelected): return available && !selected.isEmpty
        case #selector(extractSelected), #selector(extractToFolder): return extractableSelection != nil
        default: return !busy
        }
    }
    func canTerminate() -> Bool {
        if fileOperationInProgress { closingDuringOperation = true; updateActivity(pending: nil); return false }
        return true
    }
}

// Quick Access is the only sidebar drop destination. Its rows are insertion points, even when a folder is expanded.
private extension ExplorerWindowController {
    func updateQuickAccess(_ change: QuickAccessStore.Change) {
        let expanded = outline.isItemExpanded(quickRoot)
        switch change {
        case .inserted(let range):
            let nodes = quickAccess.paths[range].map(quickAccess.node)
            quickRoot.children?.insert(contentsOf: nodes, at: range.lowerBound)
            if expanded {
                let animate = range.count <= 20 && ExplorerMotion.duration() > 0 && !outline.inLiveResize
                outline.insertItems(at: IndexSet(integersIn: range), inParent: quickRoot, withAnimation: animate ? .slideDown : [])
            }
        case .removed(let index):
            quickRoot.children?.remove(at: index)
            if expanded {
                let animate = ExplorerMotion.duration() > 0 && !outline.inLiveResize
                outline.removeItems(at: IndexSet(integer: index), inParent: quickRoot, withAnimation: animate ? .slideUp : [])
            }
        case .moved(let from, let to):
            guard let node = quickRoot.children?.remove(at: from) else { return }
            quickRoot.children?.insert(node, at: to)
            if expanded { outline.moveItem(at: from, inParent: quickRoot, to: to, inParent: quickRoot) }
        case .reloaded:
            let previous = Dictionary(uniqueKeysWithValues: (quickRoot.children ?? []).compactMap { node in
                node.url.map { ($0.path, node) }
            })
            quickRoot.children = quickAccess.paths.map { path in
                let new = quickAccess.node(for: path)
                if let old = previous[path], old.fileShortcut == new.fileShortcut { return old }
                return new
            }
            if expanded { outline.reloadItem(quickRoot, reloadChildren: true) }
        }
        synchronizeSidebarSelection()
    }

    func insertionGap(at windowPoint: NSPoint) -> Int? {
        let point = outline.convert(windowPoint, from: nil)
        let row = outline.row(at: point)
        guard row >= 0, let hit = outline.item(atRow: row) as? SidebarNode else { return nil }
        if hit === quickRoot { return quickAccess.paths.count }
        var child = hit
        while let parent = outline.parent(forItem: child) as? SidebarNode {
            if parent === quickRoot, let index = quickRoot.children?.firstIndex(where: { $0 === child }) {
                return child === hit && point.y < outline.rect(ofRow: row).midY ? index : index + 1
            }
            child = parent
        }
        return nil
    }

    @discardableResult func pinItems(_ urls: [URL], at gap: Int, reposition: Bool) -> Bool {
        do {
            let count = try quickAccess.pin(urls, at: gap, reposition: reposition)
            outline.expandItem(quickRoot)
            if let path = urls.last?.path, let node = quickRoot.children?.first(where: { $0.url?.path == path }) {
                let row = outline.row(forItem: node)
                if row >= 0 { outline.scrollRowToVisible(row); outline.emphasize(row: row) }
            }
            showNotice(count == 0 ? "所选项目已在快速访问中" : "已在快速访问中固定 \(count) 项", kind: count == 0 ? .info : .success)
            return true
        } catch { showError("无法保存快速访问", error.localizedDescription); return false }
    }

    func pinFromMenu(_ urls: [URL]) {
        guard !busy, renameTarget == nil else { return }
        guard let targets = QuickAccessStore.targets(for: urls) else {
            showError("无法固定项目", "请选择可用的普通文件或文件夹。"); return
        }
        pinItems(targets, at: quickAccess.paths.count, reposition: false)
    }

    @objc func pinSelectedItems() { if loadingURL == nil { pinFromMenu(selected.map(\.url)) } }
    @objc func pinSidebarItem(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { pinFromMenu([url]) }
    }
    @objc func unpinSidebarItem(_ sender: NSMenuItem) {
        guard !busy, renameTarget == nil, let url = sender.representedObject as? URL else { return }
        do {
            try quickAccess.remove(url.standardizedFileURL.path)
            showNotice("已从快速访问取消固定", kind: .success)
        } catch { showError("无法保存快速访问", error.localizedDescription) }
    }
}

extension ExplorerWindowController {
    func canDragFiles(at rows: IndexSet) -> Bool {
        didLoadDirectory && !busy && loadingURL == nil && renameTarget == nil && !rows.isEmpty && rows.allSatisfy(entries.indices.contains)
    }

    private func dragWriter(at row: Int) -> NSPasteboardWriting? {
        guard canDragFiles(at: IndexSet(integer: row)) else { return nil }
        return FilePaneDrag.writer(for: entries[row].url)
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        dragWriter(at: row)
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        cancelClickRename()
    }

    // Both AppKit views may propose an insertion near an item's edge. Resolve the
    // actual folder under the pointer instead of treating a sorted list as reorderable.
    private func fileDropTarget(_ info: NSDraggingInfo, in pane: NSView) -> (row: Int?, directory: URL)? {
        guard pane === fileView, didLoadDirectory, !busy, !clipboard.isTransferring,
              renameTarget == nil, loadingURL == nil, window?.attachedSheet == nil,
              info.draggingSource != nil, info.draggingSourceOperationMask.contains(.move) else { return nil }
        if fileDrag?.matches(info) != true {
            stopDropFeedback()
            fileDrag = FilePaneDrag(info)
            highlightedFileDestination = nil
        }
        guard let fileDrag else { return nil }
        let point = pane.convert(info.draggingLocation, from: nil)
        guard pane.visibleRect.contains(point) else { return nil }
        let index = pane === table ? table.row(at: point) : (grid.indexPathForItem(at: point)?.item ?? -1)
        if index < 0 { return fileDrag.canMove(into: current) ? (nil, current) : nil }
        guard entries.indices.contains(index), entries[index].isBrowsableDirectory else { return nil }
        let directory = entries[index].url
        return fileDrag.canMove(into: directory) ? (index, directory) : nil
    }

    private func validateFileDrop(_ info: NSDraggingInfo, in pane: NSView) -> (row: Int?, directory: URL)? {
        let target = fileDropTarget(info, in: pane)
        if highlightedFileDestination != target?.directory {
            stopDropFeedback()
            highlightedFileDestination = target?.directory; updateActivity()
            if let row = target?.row, let icon = visibleFileIcon(at: row) {
                dropIcon = icon
                ExplorerMotion.respond(icon, .drop)
                dropPulse = pane === table ? table.rowView(atRow: row, makeIfNecessary: false) : icon.superview
                if let dropPulse {
                    ExplorerMotion.accentDrop(dropPulse)
                    ExplorerMotion.light(dropPulse, strength: 0.29)
                }
            }
        }
        return target
    }

    private func stopDropFeedback() {
        dropPulse?.layer?.removeAnimation(forKey: ExplorerMotion.dropKey)
        if let dropPulse { ExplorerMotion.clearLight(dropPulse) }
        dropIcon?.layer?.removeAnimation(forKey: ExplorerMotion.feedbackKey)
        dropPulse = nil; dropIcon = nil
    }

    func clearFileDrop() {
        stopDropFeedback()
        fileDrag = nil
        guard highlightedFileDestination != nil else { return }
        highlightedFileDestination = nil
        updateActivity()
    }

    private func acceptFileDrop(_ info: NSDraggingInfo, in pane: NSView) -> Bool {
        defer { clearFileDrop() }
        guard fileDrag?.matches(info) == true, let target = fileDropTarget(info, in: pane),
              target.directory == highlightedFileDestination, let urls = fileDrag?.urls,
              let transfer = clipboard.beginDragMove(urls) else { return false }
        performTransfer(transfer, into: target.directory)
        return true
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard let target = validateFileDrop(info, in: tableView) else { return [] }
        tableView.setDropRow(target.row ?? -1, dropOperation: .on)
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        acceptFileDrop(info, in: tableView)
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard !busy, renameTarget == nil, let node = item as? SidebarNode, let url = node.url else { return nil }
        if outlineView.parent(forItem: node) as? SidebarNode === quickRoot {
            let writer = NSPasteboardItem()
            writer.setString(url.standardizedFileURL.path, forType: QuickAccessDrag.pinType)
            return writer
        }
        return url as NSURL
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard !busy, renameTarget == nil, let gap = insertionGap(at: info.draggingLocation) else { return [] }
        // AppKit validates repeatedly as the pointer moves. Read metadata only once per drag and again on release.
        if dragCache?.sequence != info.draggingSequenceNumber || dragCache?.changeCount != info.draggingPasteboard.changeCount {
            dragCache = (info.draggingSequenceNumber, info.draggingPasteboard.changeCount,
                         QuickAccessDrag.read(info.draggingPasteboard, source: info.draggingSource))
        }
        guard let op = dragCache?.payload?.operation(allowed: info.draggingSourceOperationMask, pins: quickAccess.paths), !op.isEmpty else { return [] }
        outlineView.setDropItem(quickRoot, dropChildIndex: outlineView.isItemExpanded(quickRoot) ? gap : NSOutlineViewDropOnItemIndex)
        return op
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        dragCache = nil
        guard !busy, renameTarget == nil, let gap = insertionGap(at: info.draggingLocation),
              let payload = QuickAccessDrag.read(info.draggingPasteboard, source: info.draggingSource),
              !payload.operation(allowed: info.draggingSourceOperationMask, pins: quickAccess.paths).isEmpty else { return false }
        switch payload {
        case .items(let targets): return pinItems(targets, at: gap, reposition: true)
        case .pin(let path):
            do { try quickAccess.move(path, toGap: gap); outlineView.expandItem(quickRoot); return true }
            catch { showError("无法保存快速访问", error.localizedDescription); return false }
        }
    }
}

// Grid, compact list and detail rows use the same sorted entries and file commands.
extension ExplorerWindowController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { displayMode == .details ? 0 : entries.count }
    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: FileGridItem.reuseID, for: path) as! FileGridItem
        let entry = entries[path.item]
        item.representedURL = entry.url
        item.tile.configure(entry: entry, mode: displayMode, showExtensions: showExtensions)
        configureIcon(item.tile.icon, for: entry, preview: displayMode.showsPreviews)
        item.showCut(clipboard.isCut(entry.url))
        return item
    }
    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) {
        gridSelectionChanged()
    }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) { gridSelectionChanged() }
    func gridSelectionChanged() { if displayMode != .details { updateState() } }
    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt paths: Set<IndexPath>, with event: NSEvent) -> Bool {
        canDragFiles(at: IndexSet(paths.map(\.item)))
    }
    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt path: IndexPath) -> NSPasteboardWriting? {
        dragWriter(at: path.item)
    }
    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        cancelClickRename()
    }
    func collectionView(_ collectionView: NSCollectionView, validateDrop info: NSDraggingInfo,
                        proposedIndexPath path: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        guard let target = validateFileDrop(info, in: collectionView) else { return [] }
        path.pointee = IndexPath(item: target.row ?? entries.count, section: 0) as NSIndexPath
        dropOperation.pointee = target.row == nil ? .before : .on
        return .move
    }
    func collectionView(_ collectionView: NSCollectionView, acceptDrop info: NSDraggingInfo,
                        indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        acceptFileDrop(info, in: collectionView)
    }
}
