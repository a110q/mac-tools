import AppKit

extension ExplorerWindowController {
    @objc func showFileCommands(_ sender: NSButton) {
        fileCommands.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
    }

    func makeFileCommands() -> NSMenu {
        let file = NSMenu(title: "文件管理")
        add(file, "新建标签页", #selector(ExplorerWindowController.newFolderTab(_:)), "t")
        add(file, "新建窗口", #selector(ExplorerWindowController.newWindow), "n")
        add(file, "打开文件夹…", #selector(ExplorerWindowController.chooseFolder), "o")
        add(file, "在新标签页中打开文件夹", #selector(ExplorerWindowController.openSelectedInNewTab), "")
        add(file, "在新窗口中打开文件夹", #selector(ExplorerWindowController.openSelectedInNewWindow), "o", [.command, .shift])
        add(file, "在当前目录打开终端", #selector(ExplorerWindowController.openTerminal(_:)), "t", [.command, .option])
        file.addItem(.separator())
        add(file, "新建文件夹", #selector(ExplorerWindowController.newFolder), "n", [.command, .shift])
        add(file, "打开", #selector(ExplorerWindowController.openSelected), "")
        add(file, "快速查看", #selector(ExplorerWindowController.quickLookSelected), "")
        add(file, "重命名", #selector(ExplorerWindowController.renameSelected), "")
        add(file, "移到废纸篓…", #selector(ExplorerWindowController.trashSelected), "\u{8}")
        add(file, "属性", #selector(ExplorerWindowController.showProperties), "i")
        file.addItem(.separator())
        add(file, "压缩…", #selector(ExplorerWindowController.compressSelected), "")
        add(file, "解压到新文件夹…", #selector(ExplorerWindowController.extractSelected), "")
        add(file, "解压到…", #selector(ExplorerWindowController.extractToFolder), "")
        file.addItem(.separator())
        add(file, "关闭当前标签页", #selector(ExplorerWindowController.closeFolderTab(_:)), "w")
        add(file, "合并文件窗口到方匣", #selector(ExplorerWindowController.mergeFolderWindows(_:)), "")
        add(file, "复制路径", #selector(ExplorerWindowController.copyPath), "c", [.command, .option])
        let view = NSMenu(title: "查看")
        add(view, "应用工作台", #selector(ExplorerWindowController.showApplicationDesk), "a", [.command, .shift])
        add(view, "搜索", #selector(ExplorerWindowController.focusSearch), "f")
        add(view, "分栏浏览", #selector(ExplorerWindowController.toggleColumns), "3", [.command, .option])
        add(view, "预览窗格", #selector(ExplorerWindowController.toggleInspector), "p", [.command, .shift])
        view.addItem(.separator())
        for mode in FileDisplayMode.allCases {
            let item = view.addItem(withTitle: mode.title, action: #selector(ExplorerWindowController.chooseLayoutFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
        }
        view.addItem(.separator())
        add(view, "刷新", #selector(ExplorerWindowController.refresh), "r")
        add(view, "显示所有文件扩展名", #selector(ExplorerWindowController.toggleFileExtensions), "")
        add(view, "显示／隐藏隐藏文件", #selector(ExplorerWindowController.toggleHidden), ".", [.command, .shift])
        add(view, "定位地址栏", #selector(ExplorerWindowController.focusAddress), "l")
        add(view, "返回上一级", #selector(ExplorerWindowController.goUp), "\u{F700}", [.command])
        file.addItem(withTitle: "查看", action: nil, keyEquivalent: "").submenu = view
        return file
    }

    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self; item.keyEquivalentModifierMask = modifiers; menu.addItem(item)
    }
}
