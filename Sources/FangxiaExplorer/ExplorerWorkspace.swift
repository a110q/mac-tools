import AppKit
import Quartz

// Continue to use the file preferences written by the previous, bundled window.
let explorerDefaults = UserDefaults(suiteName: "local.fanworkbench.mac.explorer") ?? .standard

/// The navigation model owns the tabs. Only the visible page belongs to SwiftUI's view tree.
@MainActor public final class ExplorerWorkspace {
    public var onEmpty: (() -> Void)?
    public var onReveal: (() -> Void)?
    private let initial: URL
    private(set) var manager: ExplorerWindowManager?

    public init(initial: URL? = nil) {
        self.initial = initial ?? FileManager.default.homeDirectoryForCurrentUser
    }

    public func makeHost() -> NSView { ExplorerHost(workspace: self) }

    fileprivate func mount(_ host: ExplorerHost) {
        if manager == nil { manager = ExplorerWindowManager() }
        guard let manager else { return }
        let group = manager.embeddedGroup
        group.onEmpty = { [weak self] in self?.onEmpty?() }
        group.onReveal = { [weak self] in self?.onReveal?() }
        group.attach(to: host)
        if group.pages.isEmpty { manager.open(initial, as: .embedded) }
    }

    public func terminationReply(for app: NSApplication) -> NSApplication.TerminateReply {
        guard let manager else { return .terminateNow }
        guard manager.canTerminate() else { return .terminateCancel }
        if ExplorerVolumes.shared.finishBeforeQuitting({ app.reply(toApplicationShouldTerminate: true) }) {
            return .terminateLater
        }
        return .terminateNow
    }

    public var hasPreview: Bool { manager?.quickLook.source != nil }
    public func beginPreview(_ panel: QLPreviewPanel) { manager?.quickLook.beginControl(panel) }
    public func endPreview(_ panel: QLPreviewPanel) { manager?.quickLook.endControl(panel) }
}

private final class ExplorerHost: NSView {
    private let workspace: ExplorerWorkspace
    init(workspace: ExplorerWorkspace) {
        self.workspace = workspace
        super.init(frame: .zero)
        setAccessibilityIdentifier("embedded-explorer")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewWillMove(toWindow next: NSWindow?) {
        if let window, next !== window {
            NotificationCenter.default.removeObserver(self, name: nil, object: window)
            workspace.manager?.embeddedGroup.detachHost(self)
        }
        super.viewWillMove(toWindow: next)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        workspace.mount(self)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didBecomeMainNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowChanged(_:)), name: name, object: window)
        }
    }

    @objc private func windowChanged(_ note: Notification) {
        guard let group = workspace.manager?.embeddedGroup, group.host === self else { return }
        switch note.name {
        case NSWindow.didBecomeKeyNotification: group.windowDidBecomeKey(note)
        case NSWindow.didResignKeyNotification: group.windowDidResignKey(note)
        default: group.windowDidBecomeMain(note)
        }
    }
}
