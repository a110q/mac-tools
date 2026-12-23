import AppKit
import Quartz

private final class NamedFolderPreview: NSObject, QLPreviewItem {
    let previewItemURL: URL?
    let previewItemTitle: String?

    init(url: URL, title: String) {
        previewItemURL = url
        previewItemTitle = title
    }
}

/// Quick Look has one panel per application. Its source is the tab that opened it.
final class ExplorerQuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private(set) weak var source: ExplorerWindowController?
    private weak var panel: QLPreviewPanel?
    private var items: [URL] = []
    private var updateQueued = false
    private var keyMonitor: Any?

    func toggle(from page: ExplorerWindowController) {
        if source === page, panel?.isVisible == true {
            dismiss(from: page)
            return
        }
        let selection = page.previewSelection
        guard !selection.isEmpty, let sharedPanel = QLPreviewPanel.shared() else { return }
        source = page
        items = selection
        sharedPanel.updateController()
        if NSApp.activationPolicy() == .prohibited {
            // The project's background UI tests display only their own windows below the desktop.
            sharedPanel.animationBehavior = .none
            sharedPanel.ignoresMouseEvents = true
            sharedPanel.alphaValue = 0
        }
        sharedPanel.makeKeyAndOrderFront(nil)
        if NSApp.activationPolicy() == .prohibited {
            sharedPanel.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        }
        panel?.reloadData()
        panel?.currentPreviewItemIndex = 0
    }

    func beginControl(_ panel: QLPreviewPanel) {
        self.panel = panel
        panel.dataSource = self
        panel.delegate = self
        // Hosted previews can consume Escape before Quick Look calls its delegate.
        // Limit interception to this panel while the app controls it.
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let panel = self.panel, panel.isVisible, event.window === panel,
                      self.previewPanel(panel, handle: event) else { return event }
                return nil
            }
        }
    }

    func endControl(_ panel: QLPreviewPanel) {
        if panel.dataSource === self { panel.dataSource = nil }
        if panel.delegate === self { panel.delegate = nil }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        self.panel = nil
    }

    func dismiss(from page: ExplorerWindowController) {
        guard source === page else { return }
        panel?.orderOut(nil)
        source = nil
        items = []
    }

    func selectionChanged(in page: ExplorerWindowController) {
        guard source === page, panel?.isVisible == true, !updateQueued else { return }
        // Sorting and changing layout briefly clear selection before restoring it.
        updateQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.updateQueued = false
            guard let source = self.source, let panel = self.panel, panel.isVisible else { return }
            let selection = source.previewSelection
            guard !selection.isEmpty else { self.dismiss(from: source); return }
            guard selection != self.items else { return }
            let current = panel.currentPreviewItem?.previewItemURL
            self.items = selection
            panel.reloadData()
            panel.currentPreviewItemIndex = current.flatMap { selection.firstIndex(of: $0) } ?? 0
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { items.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        guard items.indices.contains(index) else { return nil }
        let url = items[index]
        // A custom title hides Quick Look's kind line. Prefer its native localized name.
        if let title = QuickAccessStore.shared.presetTitle(for: url),
           FileManager.default.displayName(atPath: url.path) == url.lastPathComponent {
            return NamedFolderPreview(url: url, title: title)
        }
        return url as NSURL
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown, event.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty,
              !(panel.firstResponder is NSTextView), let source else { return false }
        switch event.keyCode {
        case 49, 53:
            if !event.isARepeat { dismiss(from: source) }
            return true
        case 123...126 where items.count == 1:
            source.moveQuickLookSelection(with: event)
            return true
        default:
            return false
        }
    }
}
