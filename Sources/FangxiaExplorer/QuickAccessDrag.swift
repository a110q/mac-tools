import AppKit

/// A private drag reorders an existing shortcut. File URL drags never request a move on disk.
enum QuickAccessDrag {
    static let pinType = NSPasteboard.PasteboardType("local.chuangge.explorer.quick-access-pin")
    static let filenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    case pin(String)
    case items([URL])

    static func read(_ board: NSPasteboard, source: Any?) -> Self? {
        if source is ExplorerOutline, let path = board.string(forType: pinType) { return .pin(path) }
        var urls: [URL] = []
        if let items = board.pasteboardItems, items.contains(where: { $0.types.contains(.fileURL) }) {
            for item in items {
                guard let value = item.string(forType: .fileURL), let url = URL(string: value), url.isFileURL else { return nil }
                urls.append(url)
            }
        } else if let paths = board.propertyList(forType: filenamesType) as? [String], paths.allSatisfy({ $0.hasPrefix("/") }) {
            urls = paths.map { URL(fileURLWithPath: $0) }
        }
        guard let targets = QuickAccessStore.targets(for: urls) else { return nil }
        return .items(targets)
    }

    func operation(allowed: NSDragOperation, pins: [String]) -> NSDragOperation {
        switch self {
        case .pin(let path): return pins.contains(path) ? allowed.intersection(.move) : []
        case .items:
            if allowed.contains(.link) { return .link }
            if allowed.contains(.copy) { return .copy }
            return allowed.intersection(.generic)
        }
    }
}
