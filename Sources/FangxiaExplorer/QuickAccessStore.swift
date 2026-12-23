import Foundation

/// The ordered list contains paths only. Editing it never writes to the items it points to.
final class QuickAccessStore: NSObject {
    enum Change {
        case inserted(Range<Int>)
        case removed(Int)
        case moved(from: Int, to: Int)
        case reloaded
    }

    static let shared = QuickAccessStore()
    static let didChange = Notification.Name("ExplorerQuickAccessDidChange")
    private let file: URL
    private let titles: [String: (String, String)]
    private var files = Set<String>()
    private(set) var paths: [String]
    private(set) var readError: Error?

    init(file: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("local.fanworkbench.mac/Explorer/QuickAccess.json"), home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.file = file
        let presets = [("", "个人文件夹", "house"), ("Desktop", "桌面", "desktopcomputer"),
                       ("Downloads", "下载", "arrow.down.circle"), ("Documents", "文稿", "doc.text"),
                       ("Pictures", "图片", "photo"), ("Music", "音乐", "music.note"), ("Movies", "影片", "film")]
        let initial = presets.map { (home.appendingPathComponent($0.0).standardizedFileURL.path, ($0.1, $0.2)) }
        titles = Dictionary(uniqueKeysWithValues: initial)
        paths = initial.map(\.0)
        do {
            let stored = try JSONDecoder().decode([String].self, from: Data(contentsOf: file))
            guard stored.allSatisfy({ $0.hasPrefix("/") }), Set(stored).count == stored.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            paths = stored
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // First launch uses the familiar folders without creating a settings file.
        } catch { readError = error }
        super.init()
        // Keep the path-only format. Resolve custom pins once, off the UI thread, not on each tab open.
        let custom = paths.filter { titles[$0] == nil }
        guard !custom.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let documents = custom.filter { path in
                let url = URL(fileURLWithPath: path, isDirectory: false)
                return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }
            DispatchQueue.main.async {
                guard let self else { return }
                let resolved = Set(documents).intersection(self.paths).subtracting(self.files)
                guard !resolved.isEmpty else { return }
                self.files.formUnion(resolved)
                self.notify(.reloaded)
            }
        }
    }

    func presetTitle(for url: URL) -> String? {
        guard url.hasDirectoryPath else { return nil }
        return titles[url.path]?.0
    }

    func node(for path: String) -> SidebarNode {
        let url = URL(fileURLWithPath: path, isDirectory: !files.contains(path))
        if files.contains(path) { return SidebarNode(url.lastPathComponent, url: url, symbol: "doc", fileShortcut: true) }
        let (title, symbol) = titles[path] ?? (url.lastPathComponent, "folder")
        return SidebarNode(title, url: url, symbol: symbol)
    }

    static func targets(for urls: [URL]) -> [URL]? {
        guard !urls.isEmpty else { return nil }
        var targets: [URL] = []
        var seen = Set<String>()
        for url in urls {
            guard url.isFileURL, let item = (url as NSURL).filePathURL?.standardizedFileURL,
                  let flags = try? item.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isRegularFileKey]),
                  flags.isPackage == false, flags.isDirectory == true || flags.isRegularFile == true else { return nil }
            if seen.insert(item.path).inserted {
                targets.append(URL(fileURLWithPath: item.path, isDirectory: flags.isDirectory == true))
            }
        }
        return targets
    }

    /// A drop places the whole selection at the gap. The context menu only appends new items.
    func pin(_ targets: [URL], at index: Int, reposition: Bool) throws -> Int {
        let prior = Set(paths)
        let batch = targets.map(\.path).filter { reposition || !prior.contains($0) }
        guard !batch.isEmpty else { return 0 }
        let moving = Set(batch).intersection(prior)
        let gap = min(max(0, index), paths.count)
        let start = gap - paths.prefix(gap).filter(moving.contains).count
        var next = paths.filter { !moving.contains($0) }
        next.insert(contentsOf: batch, at: start)
        guard next != paths else { return 0 }
        let change: Change
        if moving.isEmpty { change = .inserted(start..<(start + batch.count)) }
        else if batch.count == 1, let from = paths.firstIndex(of: batch[0]) { change = .moved(from: from, to: start) }
        else { change = .reloaded }
        try save(next, change: change, newFiles: targets.filter { !$0.hasDirectoryPath }.map(\.path))
        return batch.count
    }

    func move(_ path: String, toGap index: Int) throws {
        guard let from = paths.firstIndex(of: path) else { return }
        let gap = min(max(0, index), paths.count)
        let to = gap > from ? gap - 1 : gap
        guard from != to else { return }
        var next = paths
        next.insert(next.remove(at: from), at: to)
        try save(next, change: .moved(from: from, to: to))
    }

    func remove(_ path: String) throws {
        guard let index = paths.firstIndex(of: path) else { return }
        var next = paths
        next.remove(at: index)
        try save(next, change: .removed(index))
    }

    private func save(_ next: [String], change: Change, newFiles: [String] = []) throws {
        if let readError { throw readError } // Preserve an unreadable settings file for recovery.
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        paths = next
        files.formIntersection(next)
        files.formUnion(newFiles)
        notify(change)
    }

    private func notify(_ change: Change) {
        NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: ["change": change])
    }
}
