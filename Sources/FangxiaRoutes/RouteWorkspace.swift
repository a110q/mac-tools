import SwiftUI

/// Keep the route book and pending operations alive across toolbox navigation.
@MainActor public final class RouteWorkspace {
    private let directory: URL
    private(set) var controller: RouteController?

    public init() {
        directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RouteHelper", isDirectory: true)
    }

    init(directory: URL) { self.directory = directory }

    public var canTerminate: Bool {
        guard let controller, controller.busy else { return true }
        controller.notice.stringValue = "路由助手仍在处理，请等操作结束后再退出。"
        return false
    }

    func mount() -> NSView {
        let current = controller ?? RouteController(directory: directory)
        controller = current
        current.reloadBook()
        return current.root
    }
}

public struct EmbeddedRoutes: NSViewRepresentable {
    private let workspace: RouteWorkspace
    public init(workspace: RouteWorkspace) { self.workspace = workspace }
    public func makeNSView(context: Context) -> NSView { workspace.mount() }
    public func updateNSView(_ nsView: NSView, context: Context) {}
    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }
}
