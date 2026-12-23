import AppKit
import ExplorerCore

/// The primary group borrows a content area, never the toolbox's window controller or delegate.
final class ExplorerTabGroup: NSWindowController, NSWindowDelegate {
    weak var manager: ExplorerWindowManager?
    private(set) var pages: [ExplorerWindowController] = []
    private(set) var selected: ExplorerWindowController?
    let strip = FolderTabStrip()
    let embedded: Bool
    private(set) weak var host: NSView?
    var onEmpty: (() -> Void)?
    var onReveal: (() -> Void)?
    var hostWindow: NSWindow? { embedded ? host?.window : window }

    init(embeddedIn manager: ExplorerWindowManager) {
        embedded = true
        self.manager = manager
        super.init(window: nil)
        strip.group = self
    }

    func attach(to view: NSView) {
        if let host, host !== view { detachHost(host) }
        host = view
        if let selected {
            mount(selected, in: view)
            selected.view.layoutSubtreeIfNeeded()
            selected.didSelectTab(movingLeft: nil)
        }
    }

    func detachHost(_ view: NSView) {
        guard view === host else { return }
        if let selected {
            manager?.quickLook.dismiss(from: selected)
            selected.cancelClickRename()
            selected.view.removeFromSuperview()
        }
        host = nil
    }

    private func mount(_ page: ExplorerWindowController, in host: NSView) {
        page.view.autoresizingMask = [.width, .height]
        page.view.frame = host.bounds
        host.addSubview(page.view)
    }

    init(manager: ExplorerWindowManager, relativeTo parent: NSWindow?) {
        embedded = false
        self.manager = manager
        let compact = CommandLine.arguments.contains("--compact")
        let size = NSSize(width: compact ? 820 : 1180, height: compact ? 540 : 760)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init(window: window)
        strip.group = self
        window.delegate = self; window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 820, height: 540); window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.center()
        if let parent {
            let screen = parent.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? parent.frame
            var frame = parent.frame.offsetBy(dx: 28, dy: -28)
            frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - frame.width))
            frame.origin.y = max(screen.minY, min(frame.minY, screen.maxY - frame.height))
            window.setFrame(frame, display: false)
        }
        if NSApp.activationPolicy() == .prohibited {
            window.alphaValue = 0; window.ignoresMouseEvents = true; window.animationBehavior = .none
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func present() {
        if embedded { onReveal?(); hostWindow?.makeKeyAndOrderFront(nil); return }
        if NSApp.activationPolicy() == .prohibited { window?.orderBack(nil) }
        else { window?.makeKeyAndOrderFront(nil) }
    }

    func append(_ page: ExplorerWindowController, after parent: ExplorerWindowController? = nil) {
        let index = parent.flatMap { pages.firstIndex(of: $0) }.map { $0 + 1 } ?? pages.count
        pages.insert(page, at: index); page.group = self
    }

    func select(_ page: ExplorerWindowController) {
        guard page.group === self, selected !== page, hostWindow?.attachedSheet == nil else { return }
        // Commit the old field editor while it still belongs to the old page.
        if let hostWindow, selected != nil {
            guard hostWindow.makeFirstResponder(nil), hostWindow.attachedSheet == nil else { return }
        }
        let movingLeft = selected.flatMap { previous in
            pages.firstIndex(of: previous).flatMap { old in pages.firstIndex(of: page).map { $0 < old } }
        }
        if let selected { manager?.quickLook.dismiss(from: selected) }
        let oldTab = strip.selectedFrame
        strip.removeFromSuperview()
        if embedded { selected?.view.removeFromSuperview() }
        selected = page
        strip.frame = page.tabSlot.bounds
        strip.autoresizingMask = [.width, .height]; page.tabSlot.addSubview(strip)
        if embedded {
            if let host { mount(page, in: host) }
        } else if let window {
            let frame = window.frame
            page.view.frame.size = window.contentView?.bounds.size ?? window.frame.size
            window.contentViewController = page
            if window.frame != frame { window.setFrame(frame, display: false) }
        }
        syncTitle()
        strip.refresh()
        guard page.window != nil else { return }
        page.view.layoutSubtreeIfNeeded()
        page.didSelectTab(movingLeft: movingLeft)
        // Move the new page's glass only after the strip has been reparented and laid out.
        if let oldTab, let newTab = strip.selectedFrame, let canvas = page.view as? ExplorerGlassCanvas {
            canvas.syncSurfaces()
            canvas.moveTabPlate(from: oldTab, to: newTab)
        }
        NSAccessibility.post(element: strip, notification: .selectedChildrenChanged)
    }

    func syncTitle() {
        guard !embedded, let selected, let window else { return }
        let title = "\(selected.folderName) · 方匣"
        if window.title != title { window.title = title }
        let folder = selected.showingDesk ? nil : selected.loadedFolder
        if window.representedURL != folder { window.representedURL = folder }
    }

    func cycle(by step: Int) {
        guard let selected, let index = pages.firstIndex(of: selected), pages.count > 1 else { return }
        select(pages[(index + step + pages.count) % pages.count])
    }

    /// Remove only the page. Closing, detaching and merging share this ownership change.
    @discardableResult func remove(_ page: ExplorerWindowController) -> Bool {
        guard let index = pages.firstIndex(of: page) else { return false }
        if selected === page, pages.count > 1 {
            select(pages[index + 1 < pages.count ? index + 1 : index - 1])
            guard selected !== page else { return false }
        }
        manager?.quickLook.dismiss(from: page)
        pages.remove(at: index); page.group = nil
        if pages.isEmpty {
            selected = nil
            strip.removeFromSuperview()
            if embedded { page.view.removeFromSuperview(); onEmpty?() }
            else { window?.contentViewController = nil }
        }
        strip.refresh()
        return true
    }

    func place(_ page: ExplorerWindowController, at gap: Int) {
        guard let source = page.group, let index = source.pages.firstIndex(of: page),
              source.hostWindow?.attachedSheet == nil, hostWindow?.attachedSheet == nil,
              (0...pages.count).contains(gap) else { return }
        if source === self {
            pages.remove(at: index)
            pages.insert(page, at: index < gap ? gap - 1 : gap)
        } else {
            guard source.remove(page) else { return }
            pages.insert(page, at: gap)
            page.group = self
            if source.pages.isEmpty, !source.embedded { source.window?.close() }
        }
        if selected === page { strip.refresh() } else { select(page) }
        if source !== self { present() }
    }

    func closeTab(_ page: ExplorerWindowController) {
        guard hostWindow?.attachedSheet == nil, page.group === self, page.canTerminate() else { return }
        if pages.count == 1 && !embedded { window?.performClose(nil) }
        else if remove(page) { manager?.didClose([page]) }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        for page in pages where !page.canTerminate() { select(page); return false }
        return sender.attachedSheet == nil
    }
    func windowWillClose(_ notification: Notification) {
        if let selected { manager?.quickLook.dismiss(from: selected) }
        manager?.didCloseGroup(self)
    }
    func windowDidBecomeMain(_ notification: Notification) {
        if let preview = manager?.quickLook, let source = preview.source, source.group !== self { preview.dismiss(from: source) }
    }
    func windowDidBecomeKey(_ notification: Notification) { selected?.windowDidBecomeKey(notification) }
    func windowDidResignKey(_ notification: Notification) { selected?.windowDidResignKey(notification) }
    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if let selected, selected.responds(to: action) { return selected }
        return super.supplementalTarget(forAction: action, sender: sender)
    }
}

@MainActor final class ExplorerWindowManager {
    let quickLook = ExplorerQuickLook()
    private(set) var controllers: [ExplorerWindowController] = []
    private(set) var groups: [ExplorerTabGroup] = []
    private let clipboard: ExplorerClipboard
    private let quickAccess: QuickAccessStore
    private let archiveService: ArchiveService
    private let catalog: ApplicationCatalog
    private let defaults: UserDefaults
    private static let extensionsKey = "showAllFileExtensions"
    private(set) var showExtensions: Bool

    init(clipboard: ExplorerClipboard = .shared, quickAccess: QuickAccessStore = .shared, archiveService: ArchiveService = ArchiveService(),
         catalog: ApplicationCatalog = .live, defaults: UserDefaults = explorerDefaults) {
        self.clipboard = clipboard; self.quickAccess = quickAccess; self.archiveService = archiveService
        self.catalog = catalog
        self.defaults = defaults
        showExtensions = defaults.object(forKey: Self.extensionsKey) as? Bool ?? true
    }

    func toggleFileExtensions() {
        showExtensions.toggle()
        defaults.set(showExtensions, forKey: Self.extensionsKey)
        for page in controllers { page.applyFileExtensions(showExtensions) }
    }
    lazy var embeddedGroup: ExplorerTabGroup = {
        let group = ExplorerTabGroup(embeddedIn: self)
        groups.append(group)
        return group
    }()
    enum Destination { case embedded, window, tab }

    private func newGroup(relativeTo window: NSWindow?) -> ExplorerTabGroup {
        let group = ExplorerTabGroup(manager: self, relativeTo: window)
        groups.append(group)
        return group
    }
    @discardableResult
    func open(_ url: URL, relativeTo parent: ExplorerWindowController? = nil, as destination: Destination = .window) -> ExplorerWindowController {
        let page = ExplorerWindowController(initial: url, clipboard: clipboard, archiveService: archiveService, quickAccess: quickAccess, catalog: catalog)
        let group: ExplorerTabGroup
        switch destination {
        case .embedded: group = embeddedGroup
        case .tab: group = parent?.group ?? embeddedGroup
        case .window: group = newGroup(relativeTo: parent?.window)
        }
        controllers.append(page); group.append(page, after: parent)
        page.applyFileExtensions(showExtensions)
        updateTabTitles(); group.select(page)
        if destination == .window { group.present() }
        return page
    }

    func detach(_ page: ExplorerWindowController, at point: NSPoint? = nil) {
        guard let source = page.group, source.hostWindow?.attachedSheet == nil, source.pages.count > 1, source.remove(page) else { return }
        let separate = newGroup(relativeTo: source.hostWindow)
        separate.append(page); separate.select(page)
        if let point, let window = separate.window {
            let frame = window.frame
            let dropFrame = NSRect(x: point.x - 80, y: point.y - frame.height + 44, width: frame.width, height: frame.height)
            let screen = NSScreen.screens.first { $0.frame.contains(point) }
            window.setFrame(window.constrainFrameRect(dropFrame, to: screen), display: false)
        }
        separate.present()
    }
    var canMerge: Bool { groups.count > 1 && groups.allSatisfy { $0.hostWindow?.attachedSheet == nil } }
    func mergeIntoToolbox() {
        guard canMerge else { return }
        // Detached windows always merge back into the toolbox. Never close the host window.
        let target = embeddedGroup
        let others = groups.filter { !$0.embedded }
        for other in others {
            guard other.window?.makeFirstResponder(nil) == true, other.window?.attachedSheet == nil else { return }
        }
        for other in others {
            // Transfer hidden pages first so no intermediate page is presented in a closing window.
            let pages = other.pages
            for page in pages where page !== other.selected { _ = other.remove(page) }
            if let selected = other.selected { _ = other.remove(selected) }
            for page in pages { target.append(page) }
            other.window?.close()
        }
        if target.selected == nil, let first = target.pages.first { target.select(first) }
        target.strip.refresh(); target.present()
    }
    func didClose(_ pages: [ExplorerWindowController]) {
        controllers.removeAll { pages.contains($0) }
        updateTabTitles()
    }
    func didCloseGroup(_ group: ExplorerTabGroup) {
        groups.removeAll { $0 === group }
        didClose(group.pages)
    }

    func updateTabTitles() {
        for peers in Dictionary(grouping: controllers, by: \.folderName).values {
            let parents = Set(peers.map { $0.current.deletingLastPathComponent() })
            let sameParentName = Dictionary(grouping: parents, by: \.lastPathComponent)
            var occurrences: [URL: Int] = [:]
            for page in peers {
                var title = page.folderName
                if parents.count > 1 && !page.showingDesk {
                    let parent = page.current.deletingLastPathComponent()
                    let label = sameParentName[parent.lastPathComponent]?.count == 1 ? parent.lastPathComponent : parent.path
                    title += " · " + label
                }
                occurrences[page.current, default: 0] += 1
                if let number = occurrences[page.current], number > 1 { title += " (\(number))" }
                page.tabTitle = title
            }
        }
        groups.forEach { $0.strip.refresh() }
    }

    func canTerminate() -> Bool {
        for page in controllers where !page.canTerminate() {
            page.group?.select(page); page.group?.present(); return false
        }
        return true
    }
}
