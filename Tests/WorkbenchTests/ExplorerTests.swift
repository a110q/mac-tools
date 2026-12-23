import AppKit
import ExplorerCore
@testable import FangxiaExplorer
import SwiftUI
import Testing
@testable import FanWorkbench

@MainActor struct ExplorerTests {
    @Test func fileExtensionCaptionsKeepOriginalNames() throws {
        let folder = URL(fileURLWithPath: ".build/names-\(UUID().uuidString)", isDirectory: true).standardizedFileURL
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let service = FileService()
        for (full, short) in [("报告.v2.txt", "报告.v2"), (".gitignore", ".gitignore"), ("LICENSE", "LICENSE"), ("图.HEIC", "图")] {
            let url = folder.appending(path: full)
            try Data(full.utf8).write(to: url, options: .withoutOverwriting)
            let item = try service.entry(at: url)
            #expect(item.displayName(showExtensions: false) == short)
            #expect(item.displayName(showExtensions: true) == full && item.name == full && item.url == url)
        }
        let directory = try service.createFolder(in: folder, name: "项目.2026")
        #expect(try service.entry(at: directory).displayName(showExtensions: false) == "项目.2026")
        #expect(try service.entries(at: folder, filter: ".txt").map(\.name) == ["报告.v2.txt"])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHUANGGE_UI_TEST_OFFSCREEN"] == "1"))
    func toggleExtensionsAcrossViews() async throws {
        _ = NSApplication.shared
        let build = URL(fileURLWithPath: ".build", isDirectory: true).standardizedFileURL
        try #require(FileManager.default.homeDirectoryForCurrentUser.path.hasPrefix(build.path + "/"))
        let id = UUID().uuidString
        let home = build.appending(path: "extensions-\(id)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        let folder = try FileService().createFolder(in: home, name: "文件管理")
        let file = folder.appending(path: "报告.v2.txt")
        let data = Data("标题".utf8)
        try data.write(to: file, options: .withoutOverwriting)
        let preferences = try #require(UserDefaults(suiteName: "local.fangxia.test." + id))
        let board = NSPasteboard(name: .init("local.fangxia.test." + id))
        let manager = ExplorerWindowManager(clipboard: ExplorerClipboard(pasteboard: board), defaults: preferences)
        let group = manager.embeddedGroup
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 590),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let host = try #require(window.contentView)
        group.attach(to: host)
        defer { group.detachHost(host) }
        let page = manager.open(folder, as: .embedded)
        func find<T: NSView>(_ type: T.Type, in view: NSView, where match: (T) -> Bool = { _ in true }) -> T? {
            if let target = view as? T, match(target) { return target }
            for child in view.subviews {
                if let result = find(type, in: child, where: match) { return result }
            }
            return nil
        }
        for _ in 0..<100 where page.loadedFolder == nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(page.loadedFolder == folder)
        let tab = try #require(find(RibbonTabButton.self, in: host) { $0.title == "查看" })
        tab.performClick(nil)
        host.layoutSubtreeIfNeeded()
        let label = "显示所有文件扩展名"
        let button = try #require(find(NSButton.self, in: host) { $0.title == label })
        let table = try #require(find(ExplorerTable.self, in: host))
        let grid = try #require(find(ExplorerFileGrid.self, in: host))
        func field() throws -> NSTextField {
            host.layoutSubtreeIfNeeded()
            return try #require((table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTableCellView)?.textField)
        }
        #expect(!button.isHiddenOrHasHiddenAncestor && button.state == .on)
        #expect(host.bounds.contains(host.convert(button.bounds, from: button)))
        #expect(button.frame.width >= button.intrinsicContentSize.width - 1)
        #expect(try field().stringValue == file.lastPathComponent)
        if ProcessInfo.processInfo.environment["WORKBENCH_FILE_IMAGES"] == "1" {
            for style in [NSAppearance.Name.aqua, .darkAqua] {
                window.appearance = NSAppearance(named: style)
                try await Task.sleep(for: .milliseconds(120))
                host.layoutSubtreeIfNeeded()
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let image = try #require(rep.representation(using: .png, properties: [:]))
                try image.write(to: home.appending(path: style.rawValue + ".png"))
            }
        }
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        button.performClick(nil)
        #expect(button.state == .off && !manager.showExtensions && table.selectedRow == 0)
        #expect(try field().stringValue == "报告.v2")
        #expect(try field().toolTip == file.lastPathComponent)
        let inspector = try #require(find(FileInspector.self, in: host))
        #expect(find(NSTextField.self, in: inspector) { $0.stringValue == "报告.v2" } != nil)
        page.copyPath()
        #expect(board.string(forType: .string) == file.path)
        page.renameSelected()
        let input = try field()
        let editor = try #require(input.currentEditor() as? NSTextView)
        #expect(editor.string == file.lastPathComponent)
        #expect(page.control(input, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        #expect(try field().stringValue == "报告.v2")
        let menu = try #require(page.fileCommands.item(withTitle: "查看")?.submenu)
        let item = try #require(menu.item(withTitle: label))
        for mode in [FileDisplayMode.list, .mediumIcons, .largeIcons] {
            let layout = try #require(find(LayoutChoiceButton.self, in: host) { $0.mode == mode })
            layout.performClick(nil)
            func tileName() -> String? {
                host.layoutSubtreeIfNeeded()
                return (grid.item(at: IndexPath(item: 0, section: 0)) as? FileGridItem)?.tile.name.stringValue
            }
            #expect(tileName() == "报告.v2")
            menu.update()
            #expect(item.state == .off && item.isEnabled)
            menu.performActionForItem(at: menu.index(of: item))
            #expect(button.state == .on && tileName() == file.lastPathComponent)
            button.performClick(nil)
            #expect(tileName() == "报告.v2" && grid.selectionIndexPaths.count == 1)
        }
        let other = manager.open(folder, relativeTo: page, as: .tab)
        for _ in 0..<100 where other.loadedFolder == nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(other.loadedFolder == folder)
        let second = try #require(find(NSButton.self, in: host) { $0.title == label })
        #expect(second.state == .off && second !== button)
        second.performClick(nil)
        #expect(button.state == .on && second.state == .on)
        group.select(page)
        button.performClick(nil)
        #expect(second.state == .off && !manager.showExtensions)
        #expect(try Data(contentsOf: file) == data)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [file.lastPathComponent])
        print("Extensions reload ID:", id)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_EXTENSIONS_RELOAD"] != nil))
    func extensionsPersistAcrossLaunches() throws {
        _ = NSApplication.shared
        let id = try #require(UUID(uuidString: ProcessInfo.processInfo.environment["WORKBENCH_EXTENSIONS_RELOAD"] ?? ""))
        let defaults = try #require(UserDefaults(suiteName: "local.fangxia.test." + id.uuidString))
        #expect(!ExplorerWindowManager(defaults: defaults).showExtensions)
    }

    @Test func fileButtonIsAPage() throws {
        _ = NSApplication.shared
        let navigation = ToolboxNavigation(launcher: LauncherModel(load: { LauncherCatalog() }))
        navigation.page = .launcher
        navigation.launcher.query = "日历"
        try pressFileButton(navigation)
        #expect(navigation.page == .files && navigation.launcher.query == "日历")
        #expect(navigation.explorer.manager == nil) // The sidebar alone cannot open a window or load files.
    }

    private func pressFileButton(_ navigation: ToolboxNavigation) throws {
        let host = NSHostingView(rootView: ToolboxSidebar(navigation: navigation, mode: .expanded)
            .environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 185, height: 590),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func find(_ node: AnyObject) -> AnyObject? {
            if node.accessibilityIdentifier?() == "sidebar-9" { return node }
            for child in node.accessibilityChildren?() ?? [] {
                if let match = find(child as AnyObject) { return match }
            }
            return nil
        }
        let button = try #require(find(host))
        try #require(button.accessibilityPerformPress?() == true)
    }

    @Test func fileTabsShareMainWindow() async throws {
        _ = NSApplication.shared
        let home = URL(fileURLWithPath: ".build/window-\(UUID().uuidString)", isDirectory: true).standardizedFileURL
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        let folder = try FileService().createFolder(in: home, name: "文件管理")
        try Data("方匣".utf8).write(to: folder.appending(path: "测试文件.txt"), options: .withoutOverwriting)
        let sub = try FileService().createFolder(in: folder, name: "测试子目录")
        let savedLayout = BrowserLayout.file
        BrowserLayout.file = home.appending(path: "BrowserLayout.json")
        defer { BrowserLayout.file = savedLayout }
        let workspace = ExplorerWorkspace(initial: folder)
        let navigation = ToolboxNavigation(launcher: LauncherModel(load: { LauncherCatalog() }), explorer: workspace)
        let model = WorkbenchModel { TestSession() }
        let root = ToolboxView(model: model, navigation: navigation, appearance: AppearancePreference())
            .environment(\.accessibilityEnabled, true).transaction { $0.disablesAnimations = true }
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 720),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.contentView = host
        window.title = "方匣"
        window.isReleasedWhenClosed = false
        func command(_ key: String, code: UInt16) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil,
                                                     characters: key, charactersIgnoringModifiers: key,
                                                     isARepeat: false, keyCode: code))
            try #require(event.window === window)
            NSApp.sendEvent(event)
            host.layoutSubtreeIfNeeded()
        }
        host.layoutSubtreeIfNeeded()
        #expect(workspace.manager == nil)
        func child<T: NSView>(_ type: T.Type, in parent: NSView) -> T? {
            if let target = parent as? T { return target }
            return parent.subviews.lazy.compactMap { child(type, in: $0) }.first
        }
        try pressFileButton(navigation)
        host.layoutSubtreeIfNeeded()
        let manager = try #require(workspace.manager)
        let group = manager.embeddedGroup
        let first = try #require(group.selected)
        func waitForFolder(_ page: ExplorerWindowController, _ url: URL) async throws {
            for _ in 0..<100 where page.loadedFolder != url {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(page.loadedFolder == url)
            host.layoutSubtreeIfNeeded()
            #expect(page.view.isDescendant(of: host) && page.view.window === window)
            #expect(window.contentView === host && window.title == "方匣" && window.representedURL == nil)
            #expect(manager.groups.count == 1 && group.embedded)
        }
        try await waitForFolder(first, folder)
        let table = try #require(child(ExplorerTable.self, in: host))
        #expect(table.numberOfRows == 2)
        for width in [640, 701, 825, 1080, 1440] {
            window.setContentSize(NSSize(width: width, height: 620))
            window.appearance = NSAppearance(named: width > 900 ? .darkAqua : .aqua)
            host.layoutSubtreeIfNeeded()
            let expected = CGFloat(width) - (navigation.sidebar == .hidden ? 0 : navigation.sidebar.width + 1)
            #expect(first.view.bounds.width == expected)
            #expect(first.view.bounds.height == 620)
            let search = try #require(child(NSSearchField.self, in: first.view))
            let frame = host.convert(search.bounds, from: search)
            #expect(host.bounds.contains(frame) && frame.width >= 112)
            #expect(group.strip.items.first?.frame.minX == 10)
            if width == 640 {
                let canvas = try #require(first.view as? ExplorerGlassCanvas)
                let finish = canvas.finish
                canvas.applyFinish(.solid)
                host.layoutSubtreeIfNeeded()
                let solid = try #require(child(ExplorerGlassCanvas.SolidPlate.self, in: canvas))
                #expect(!solid.isHiddenOrHasHiddenAncestor && !solid.bounds.isEmpty)
                #expect(search.window === window && host.convert(search.bounds, from: search) == frame)
                if ProcessInfo.processInfo.environment["WORKBENCH_FILE_IMAGES"] == "1" {
                    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try savePreview(try #require(rep.representation(using: .png, properties: [:])), named: "files-solid-640.png")
                }
                canvas.applyFinish(finish)
                host.layoutSubtreeIfNeeded()
                #expect(search.window === window && host.convert(search.bounds, from: search) == frame)
                let homeTab = try #require(child(RibbonTabButton.self, in: first.view))
                let wasExpanded = BrowserLayout.current.expandedCommands
                homeTab.performClick(nil)
                host.layoutSubtreeIfNeeded()
                #expect(first.view.bounds.width == expected)
                let recorded = try JSONDecoder().decode(BrowserLayout.self, from: Data(contentsOf: BrowserLayout.file))
                #expect(recorded.expandedCommands != wasExpanded)
                homeTab.performClick(nil)
                host.layoutSubtreeIfNeeded()
                #expect(BrowserLayout.current.expandedCommands == wasExpanded)
            }
            if ProcessInfo.processInfo.environment["WORKBENCH_FILE_IMAGES"] == "1" {
                try await Task.sleep(for: .milliseconds(100))
                host.layoutSubtreeIfNeeded()
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let data = try #require(rep.representation(using: .png, properties: [:]))
                try data.write(to: home.appending(path: "files-\(width).png"))
            }
        }
        print("Embedded files check:", home.lastPathComponent)
        group.strip.addButton.performClick(nil)
        let second = try #require(group.selected)
        try #require(first !== second && group.pages.count == 2)
        try await waitForFolder(second, folder)
        let secondTable = try #require(child(ExplorerTable.self, in: host))
        second.openFileItem(at: 0, in: secondTable)
        try await waitForFolder(second, sub)
        navigation.page = .tool(.calendar)
        host.layoutSubtreeIfNeeded()
        #expect(second.window == nil && group.host == nil)
        try command("t", code: 17)
        #expect(group.pages.count == 2 && navigation.page == .tool(.calendar))
        try pressFileButton(navigation)
        host.layoutSubtreeIfNeeded()
        try await waitForFolder(second, sub)
        navigation.choose(.hidden)
        host.layoutSubtreeIfNeeded()
        #expect(second.view.bounds.width == 1440 && group.selected === second && group.pages.count == 2)
        group.strip.items[1].closeButton.performClick(nil)
        try await waitForFolder(first, folder)
        #expect(group.pages.count == 1 && group.selected === first)
        group.strip.items[0].closeButton.performClick(nil)
        host.layoutSubtreeIfNeeded()
        #expect(navigation.page == .monitor && window.contentView === host && manager.controllers.isEmpty)
        try pressFileButton(navigation)
        host.layoutSubtreeIfNeeded()
        try await waitForFolder(try #require(group.selected), folder)
        #expect(group.pages.count == 1 && group.selected !== first)
        try command("t", code: 17)
        try #require(group.pages.count == 2)
        try await waitForFolder(try #require(group.selected), folder)
        try command("w", code: 13)
        #expect(group.pages.count == 1 && navigation.page == .files)
        try command("w", code: 13)
        #expect(group.pages.isEmpty && navigation.page == .monitor && window.contentView === host)
        window.contentView = nil
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_LOCAL_BUNDLE"] == "1"))
    func fileAndArchiveRoundTrip() throws {
        let files = FileService()
        let home = URL(fileURLWithPath: ".build/explorer-\(UUID().uuidString)", isDirectory: true).standardizedFileURL
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        let destination = try files.createFolder(in: home, name: "目标目录")
        let url = home.appending(path: "归档 测试.txt")
        let payload = Data("方匣与窗格\n".utf8)
        try payload.write(to: url, options: .withoutOverwriting)
        let result = files.transfer([url], to: destination, move: false)
        #expect(result.failures.isEmpty)
        let copy = try #require(result.completed.first)
        #expect(try Data(contentsOf: copy) == payload)
        try Data("不同的内容".utf8).write(to: url)
        let conflict = files.transfer([url], to: destination, move: false)
        #expect(conflict.completed.isEmpty && conflict.failures.count == 1)
        #expect(try Data(contentsOf: copy) == payload)
        #expect(try files.entries(at: destination, filter: "测试").map(\.name) == [url.lastPathComponent])
        let app = URL(fileURLWithPath: "dist/0.13.1/方匣.app", isDirectory: true).standardizedFileURL
        let application = try files.entry(at: app)
        let tile = FileTileView(frame: NSRect(x: 0, y: 0, width: 130, height: 120))
        for mode in [FileDisplayMode.mediumIcons, .largeIcons] {
            for show in [false, true] {
                tile.configure(entry: application, mode: mode, showExtensions: show)
                tile.layoutSubtreeIfNeeded()
                #expect(tile.name.stringValue == (show ? "方匣.app" : "方匣"))
                #expect(tile.name.toolTip == "方匣.app")
            }
        }
        #expect(!FileManager.default.fileExists(atPath: app.appending(path: "Contents/Helpers/窗格.app").path))
        let archive = ArchiveService(engineURL: app.appending(path: "Contents/Resources/7zip/7zz"))
        let zip = try archive.compress([copy], in: home, name: "验证压缩包")
        let output = try archive.extract(zip, in: home)
        #expect(try Data(contentsOf: output.appending(path: copy.lastPathComponent)) == payload)
        print("File round trip:", home.lastPathComponent)
    }
}
