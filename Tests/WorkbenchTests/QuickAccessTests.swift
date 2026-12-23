import AppKit
import ExplorerCore
@testable import FangxiaExplorer
import Testing

// Only the event envelope is synthetic. The source, pasteboard, views and destinations are AppKit's.
private final class SidebarDrop: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingPasteboard: NSPasteboard
    var draggingSource: Any?
    var draggingSequenceNumber = 0
    var draggingSourceOperationMask: NSDragOperation = [.link, .copy, .move]
    var draggingLocation = CGPoint.zero
    @MainActor init(window: NSWindow, board: NSPasteboard) { draggingDestinationWindow = window; draggingPasteboard = board }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

@MainActor struct QuickAccessTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHUANGGE_UI_TEST_OFFSCREEN"] == "1"))
    func dropFromFilePaneAtSidebarGap() async throws {
        _ = NSApplication.shared
        let build = URL(fileURLWithPath: ".build", isDirectory: true).standardizedFileURL
        try #require(FileManager.default.homeDirectoryForCurrentUser.path.hasPrefix(build.path + "/"))
        let id = UUID().uuidString
        let root = build.appending(path: "shortcuts-" + id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let settings = root.appending(path: "QuickAccess.json")
        let home = try FileService().createFolder(in: root, name: "本地目录")
        let desktop = try FileService().createFolder(in: home, name: "Desktop")
        let work = try FileService().createFolder(in: home, name: "工作资料")
        let file = home.appending(path: "报告.v2.txt")
        let contents = Data("原件与位置保持不变".utf8)
        try contents.write(to: file, options: .withoutOverwriting)
        let archive: URL?
        if ProcessInfo.processInfo.environment["WORKBENCH_LOCAL_BUNDLE"] == "1" {
            let engine = URL(fileURLWithPath: "dist/0.13.1/方匣.app/Contents/Resources/7zip/7zz").standardizedFileURL
            archive = try ArchiveService(engineURL: engine).compress([file], in: home, name: "说明")
        } else { archive = nil }
        let store = QuickAccessStore(file: settings, home: home)
        let preferences = try #require(UserDefaults(suiteName: "local.fangxia.test." + id))
        let manager = ExplorerWindowManager(quickAccess: store, defaults: preferences)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 660),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let host = try #require(window.contentView)
        let group = manager.embeddedGroup
        group.attach(to: host)
        defer { group.detachHost(host) }
        let page = manager.open(home, as: .embedded)
        func find<T: NSView>(_ type: T.Type, in parent: NSView) -> T? {
            if let view = parent as? T { return view }
            return parent.subviews.lazy.compactMap { find(type, in: $0) }.first
        }
        func wait(_ check: () -> Bool) async throws {
            for _ in 0..<100 where !check() { try await Task.sleep(for: .milliseconds(20)) }
            try #require(check())
            host.layoutSubtreeIfNeeded()
        }
        try await wait { page.loadedFolder == home }
        let sidebar = try #require(find(ExplorerOutline.self, in: host))
        let table = try #require(find(ExplorerTable.self, in: host))
        let quick = try #require(sidebar.item(atRow: 0) as? SidebarNode)
        let other = manager.open(home, relativeTo: page, as: .tab)
        try await wait { other.loadedFolder == home }
        let otherSide = try #require(find(ExplorerOutline.self, in: host))
        let otherQuick = try #require(otherSide.item(atRow: 0) as? SidebarNode)
        try #require(otherSide !== sidebar)
        group.select(page)
        host.layoutSubtreeIfNeeded()
        let board = NSPasteboard(name: .init("local.fangxia.drop." + id))
        let info = SidebarDrop(window: window, board: board)
        func row(_ url: URL) throws -> Int {
            try #require((0..<table.numberOfRows).first {
                (table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? ExplorerNameCell)?.representedURL == url
            })
        }
        func writer(_ url: URL) throws -> NSPasteboardWriting {
            let index = try row(url)
            return try #require(page.tableView(table, pasteboardWriterForRow: index))
        }
        func node(_ title: String) throws -> SidebarNode {
            try #require(quick.children?.first { $0.title == title })
        }
        func drop(_ writers: [NSPasteboardWriting], before target: SidebarNode, source: NSView?) throws -> NSDragOperation {
            info.draggingSource = source
            info.draggingSequenceNumber += 1
            board.clearContents()
            try #require(board.writeObjects(writers))
            let rect = sidebar.rect(ofRow: sidebar.row(forItem: target))
            info.draggingLocation = sidebar.convert(NSPoint(x: rect.midX, y: rect.minY + 1), to: nil)
            let op = page.outlineView(sidebar, validateDrop: info, proposedItem: target, proposedChildIndex: -1)
            if !op.isEmpty {
                try #require(page.outlineView(sidebar, acceptDrop: info, item: target, childIndex: -1))
            }
            host.layoutSubtreeIfNeeded()
            return op
        }
        let pictures = try node("图片")
        let originalCount = store.paths.count
        let computer = try #require(sidebar.item(atRow: originalCount + 1) as? SidebarNode)
        #expect(computer.title == "这台 Mac")
        #expect(try drop([writer(file)], before: computer, source: table).isEmpty)
        info.draggingSourceOperationMask = .move
        #expect(try drop([file as NSURL], before: pictures, source: nil).isEmpty)
        info.draggingSourceOperationMask = [.link, .copy, .move]
        #expect(!FileManager.default.fileExists(atPath: settings.path))
        #expect(try drop([writer(desktop)], before: pictures, source: table) == .link)
        #expect(store.paths.count == originalCount && store.paths[3] == desktop.path)
        #expect(try drop([writer(file)], before: pictures, source: table) == .link)
        try #require(store.paths.contains(file.path))
        #expect(store.paths[4] == file.path)
        let saved = try node(file.lastPathComponent)
        #expect(!sidebar.isExpandable(saved))
        #expect(try node("桌面").url == desktop)
        if ProcessInfo.processInfo.environment["WORKBENCH_FILE_IMAGES"] == "1" {
            window.appearance = NSAppearance(named: .darkAqua)
            try await Task.sleep(for: .milliseconds(450))
            host.layoutSubtreeIfNeeded()
            let rect = NSRect(x: 0, y: 0, width: sidebar.bounds.width, height: sidebar.rect(ofRow: 8).maxY)
            let rep = try #require(sidebar.bitmapImageRepForCachingDisplay(in: rect))
            sidebar.cacheDisplay(in: rect, to: rep)
            let image = try #require(rep.representation(using: .png, properties: [:]))
            try image.write(to: root.appending(path: "sidebar.png"))
        }
        manager.toggleFileExtensions()
        let savedRow = sidebar.row(forItem: saved)
        let cell = try #require(sidebar.view(atColumn: 0, row: savedRow, makeIfNecessary: true) as? SidebarCell)
        #expect(cell.textField?.stringValue == "报告.v2" && cell.toolTip == file.path)
        manager.toggleFileExtensions()
        #expect(try drop([writer(work), writer(file)], before: node("文稿"), source: table) == .link)
        #expect(Array(store.paths[2...3]) == [work.path, file.path])
        #expect(Set(store.paths).count == originalCount + 2)
        #expect(quick.children?.compactMap { $0.url?.path } == store.paths)
        #expect(otherQuick.children?.compactMap { $0.url?.path } == store.paths)
        let existing = try #require(page.outlineView(sidebar, pasteboardWriterForItem: saved))
        #expect(try drop([existing], before: pictures, source: sidebar) == .move)
        #expect(store.paths[5] == file.path)
        let folderRow = sidebar.row(forItem: try node("工作资料"))
        sidebar.selectRowIndexes(IndexSet(integer: folderRow), byExtendingSelection: false)
        try #require(sidebar.sendAction(sidebar.action, to: sidebar.target))
        try await wait { page.loadedFolder == work }
        let menu = try #require(sidebar.menuForRow?(sidebar.row(forItem: saved)))
        try #require(menu.indexOfItem(withTitle: "在所在文件夹中显示") >= 0)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "在所在文件夹中显示"))
        try await wait { page.loadedFolder == home }
        #expect(try row(file) == table.selectedRow)
        #expect(page.contextMenu().item(withTitle: "已固定到快速访问")?.isEnabled == false)
        try #require(menu.indexOfItem(withTitle: "从快速访问取消固定") >= 0)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "从快速访问取消固定"))
        #expect(!store.paths.contains(file.path))
        #expect(otherQuick.children?.compactMap { $0.url?.path } == store.paths)
        let add = page.contextMenu()
        try #require(add.indexOfItem(withTitle: "固定到快速访问") >= 0)
        add.performActionForItem(at: add.indexOfItem(withTitle: "固定到快速访问"))
        #expect(store.paths.last == file.path)
        if let archive {
            #expect(try drop([writer(archive)], before: pictures, source: table) == .link)
            let archiveRow = sidebar.row(forItem: try node(archive.lastPathComponent))
            sidebar.selectRowIndexes(IndexSet(integer: archiveRow), byExtendingSelection: false)
            try #require(sidebar.sendAction(sidebar.action, to: sidebar.target))
            try await wait { window.attachedSheet != nil }
            let sheet = try #require(window.attachedSheet)
            func button(_ view: NSView, title: String) -> NSButton? {
                if let control = view as? NSButton, control.title == title { return control }
                return view.subviews.lazy.compactMap { button($0, title: title) }.first
            }
            let content = try #require(sheet.contentView)
            #expect(button(content, title: "解压") != nil)
            let cancel = try #require(button(content, title: "取消"))
            cancel.performClick(nil)
            try await wait { window.attachedSheet == nil }
            let archiveMenu = try #require(sidebar.menuForRow?(archiveRow))
            let index = archiveMenu.indexOfItem(withTitle: "从快速访问取消固定")
            try #require(index >= 0)
            archiveMenu.performActionForItem(at: index)
            #expect(FileManager.default.fileExists(atPath: archive.path))
        }
        #expect(try Data(contentsOf: file) == contents)
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: desktop.path).isEmpty)
        #expect(try JSONDecoder().decode([String].self, from: Data(contentsOf: settings)) == store.paths)
        print("Shortcuts reload ID:", id)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_SHORTCUTS_RELOAD"] != nil))
    func shortcutsPersistAcrossLaunches() async throws {
        let id = try #require(UUID(uuidString: ProcessInfo.processInfo.environment["WORKBENCH_SHORTCUTS_RELOAD"] ?? ""))
        let root = URL(fileURLWithPath: ".build/shortcuts-\(id.uuidString)", isDirectory: true).standardizedFileURL
        let home = root.appending(path: "本地目录", directoryHint: .isDirectory)
        let store = QuickAccessStore(file: root.appending(path: "QuickAccess.json"), home: home)
        let path = home.appending(path: "报告.v2.txt").path
        for _ in 0..<100 where !store.node(for: path).fileShortcut { try await Task.sleep(for: .milliseconds(20)) }
        #expect(store.node(for: path).fileShortcut)
        #expect(store.paths.map { store.node(for: $0).title } == ["个人文件夹", "下载", "工作资料", "文稿", "桌面", "图片", "音乐", "影片", "报告.v2.txt"])
    }
}
