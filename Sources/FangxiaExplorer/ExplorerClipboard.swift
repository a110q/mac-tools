import AppKit
import ExplorerCore

/// One clipboard session belongs to the app, so a cut remains a move in every window.
final class ExplorerClipboard {
    static let shared: ExplorerClipboard = {
        let env = ProcessInfo.processInfo.environment
        if env["CHUANGGE_UI_TEST_OFFSCREEN"] == "1", let id = env["CHUANGGE_TEST_BOARD"], UUID(uuidString: id) != nil {
            return ExplorerClipboard(pasteboard: NSPasteboard(name: .init("local.chuangge.test." + id)))
        }
        return ExplorerClipboard()
    }()
    static let didChange = Notification.Name("ExplorerClipboardDidChange")

    struct Transfer {
        let id = UUID()
        let urls: [URL]
        let move: Bool
        let changeCount: Int? // Only a paste owns a clipboard generation.
    }

    private let pasteboard: NSPasteboard
    private var cutURLs: Set<URL> = []
    private var fileChangeCount = -1
    private var activeTransfer: Transfer?

    init(pasteboard: NSPasteboard = .general) { self.pasteboard = pasteboard }

    var urls: [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
    var isTransferring: Bool { activeTransfer != nil }
    struct Pending {
        let urls: [URL]
        let generation: Int
        let local: Bool
        let move: Bool
        var label: String {
            if move { return "待移动 \(urls.count) 项" }
            return local ? "已复制到剪贴板 · \(urls.count) 项" : "可粘贴 \(urls.count) 项"
        }
    }
    var pending: Pending? {
        guard !isTransferring else { return nil }
        let generation = pasteboard.changeCount
        let values = urls
        guard !values.isEmpty, generation == pasteboard.changeCount else { return nil }
        let local = generation == fileChangeCount
        return Pending(urls: values, generation: generation, local: local,
                       move: local && !cutURLs.isEmpty && Set(values) == cutURLs)
    }
    var canPaste: Bool { pending != nil }
    func isCut(_ url: URL) -> Bool { fileChangeCount == pasteboard.changeCount && cutURLs.contains(url) }

    @discardableResult func put(_ urls: [URL], cut: Bool) -> Bool {
        pasteboard.clearContents()
        let written = pasteboard.writeObjects(urls as [NSURL])
        cutURLs = written && cut ? Set(urls) : []
        fileChangeCount = written ? pasteboard.changeCount : -1
        notify()
        return written
    }

    @discardableResult func putPaths(_ paths: [String]) -> Bool {
        guard !paths.isEmpty else { return false }
        let text = paths.joined(separator: "\n")
        pasteboard.clearContents()
        let written = pasteboard.setString(text, forType: .string) && pasteboard.string(forType: .string) == text
        cutURLs = []
        fileChangeCount = -1
        notify()
        return written
    }

    func beginTransfer() -> Transfer? {
        guard let pending else { return nil }
        let transfer = Transfer(urls: pending.urls, move: pending.move, changeCount: pending.generation)
        activeTransfer = transfer
        notify()
        return transfer
    }

    /// Reserve the same file operation slot as paste, without reading or changing the clipboard.
    func beginDragMove(_ urls: [URL]) -> Transfer? {
        beginDirectTransfer(urls, move: true)
    }

    func beginDirectTransfer(_ urls: [URL], move: Bool) -> Transfer? {
        guard !isTransferring, !urls.isEmpty else { return nil }
        let transfer = Transfer(urls: urls, move: move, changeCount: nil)
        activeTransfer = transfer
        notify()
        return transfer
    }

    func finish(_ transfer: Transfer, result: TransferResult) {
        guard activeTransfer?.id == transfer.id else { return }
        // Another window or app may have copied something while this transfer was running.
        if transfer.move, let changeCount = transfer.changeCount, changeCount == pasteboard.changeCount {
            pasteboard.clearContents()
            cutURLs = []
            if !result.remainingSources.isEmpty, pasteboard.writeObjects(result.remainingSources as [NSURL]) {
                cutURLs = Set(result.remainingSources)
            }
            fileChangeCount = pasteboard.changeCount
        }
        activeTransfer = nil
        notify()
    }

    private func notify() { NotificationCenter.default.post(name: Self.didChange, object: self) }
}
