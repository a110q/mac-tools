import AppKit

/// The file URL also lets Quick Access pin an item. Only a drag from a file pane
/// in this process carries the private type used to move items on disk.
struct FilePaneDrag {
    static let type = NSPasteboard.PasteboardType("local.chuangge.explorer.file-pane-item")
    let sequence: Int
    let changeCount: Int
    let urls: [URL]
    private let sourcePaths: Set<String>
    private let parent: String

    static func writer(for url: URL) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setString("1", forType: type)
        return item
    }

    init?(_ info: NSDraggingInfo) {
        guard info.draggingSource != nil, let items = info.draggingPasteboard.pasteboardItems, !items.isEmpty else { return nil }
        var urls: [URL] = []
        for item in items {
            guard item.types.contains(Self.type), let value = item.string(forType: .fileURL),
                  let url = URL(string: value), url.isFileURL else { return nil }
            urls.append(url.standardizedFileURL)
        }
        let parent = urls[0].deletingLastPathComponent().path
        guard urls.allSatisfy({ $0.deletingLastPathComponent().path == parent }) else { return nil }
        self.urls = urls
        self.parent = parent
        self.sourcePaths = Set(urls.map(\.path))
        sequence = info.draggingSequenceNumber
        changeCount = info.draggingPasteboard.changeCount
    }

    func matches(_ info: NSDraggingInfo) -> Bool {
        sequence == info.draggingSequenceNumber && changeCount == info.draggingPasteboard.changeCount
    }

    func canMove(into directory: URL) -> Bool {
        var path = directory.standardizedFileURL.path
        guard path != parent else { return false }
        // A mixed selection must never move its other files into one of its own folders.
        while !sourcePaths.contains(path) {
            if path == "/" { return true }
            path = (path as NSString).deletingLastPathComponent
        }
        return false
    }
}
