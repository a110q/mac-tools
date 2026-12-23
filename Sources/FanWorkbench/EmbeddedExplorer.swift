import FangxiaExplorer
import SwiftUI

struct EmbeddedExplorer: NSViewRepresentable {
    let workspace: ExplorerWorkspace

    func makeNSView(context: Context) -> NSView { workspace.makeHost() }
    func updateNSView(_ view: NSView, context: Context) {}
}
