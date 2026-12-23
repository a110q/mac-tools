import Foundation

public struct FileEntry: Equatable {
    public let url: URL
    public let isDirectory: Bool
    public let isPackage: Bool
    public let isSymbolicLink: Bool
    public let size: Int64
    public let modified: Date
    public let added: Date?
    public var name: String { url.lastPathComponent }
    public var isBrowsableDirectory: Bool { isDirectory && !isPackage }
    public var kind: String {
        if isSymbolicLink { return "符号链接" }
        if isPackage { return url.pathExtension.lowercased() == "app" ? "应用程序" : "文件包" }
        if isDirectory { return "文件夹" }
        return url.pathExtension.isEmpty ? "文件" : "\(url.pathExtension.uppercased()) 文件"
    }
}

public enum FileServiceError: LocalizedError {
    case invalidName, collision(String), recursiveDestination, missingSource(String), sameLocation, invalidDirectory
    public var errorDescription: String? {
        switch self {
        case .invalidName: return "名称不能为空，不能包含 /、: 或换行，也不能是 . 或 ..。"
        case .collision(let name): return "目标位置已有“\(name)”。请先重命名，原文件没有被替换。"
        case .recursiveDestination: return "不能把文件夹放进它自己或它的子文件夹。"
        case .missingSource(let name): return "找不到“\(name)”，它可能已被移动或删除。"
        case .sameLocation: return "源位置和目标位置相同，请选择另一个文件夹。"
        case .invalidDirectory: return "该路径不是可用的文件夹。"
        }
    }
}

public enum FileSort: String { case name, modified, added, kind, size }

public struct TransferResult {
    public var completed: [URL] = []
    public var failures: [String] = []
    public var remainingSources: [URL] = []
}

public struct FileService {
    private let fm = FileManager.default
    private static let metadata: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
    public init() {}

    public func entry(at url: URL) throws -> FileEntry {
        let v = try url.resourceValues(forKeys: Self.metadata)
        // Some file systems do not record when an item joined its parent directory.
        let added = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate
        return FileEntry(url: url, isDirectory: v.isDirectory ?? false, isPackage: v.isPackage ?? false, isSymbolicLink: v.isSymbolicLink ?? false, size: Int64(v.fileSize ?? 0), modified: v.contentModificationDate ?? .distantPast, added: added)
    }

    public func entries(at directory: URL, showHidden: Bool = false, filter: String = "", sort: FileSort = .name, ascending: Bool = true) throws -> [FileEntry] {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else { throw FileServiceError.invalidDirectory }
        let urls = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(Self.metadata) + [.addedToDirectoryDateKey], options: showHidden ? [] : [.skipsHiddenFiles])
        let entries = try urls.filter { filter.isEmpty || $0.lastPathComponent.localizedStandardContains(filter) }.map(entry(at:))
        return ordered(entries, sort: sort, ascending: ascending)
    }

    /// Filtering and sorting an already loaded folder never reads the disk again.
    public func ordered(_ entries: [FileEntry], filter: String = "", sort: FileSort = .name, ascending: Bool = true) -> [FileEntry] {
        entries.filter { filter.isEmpty || $0.name.localizedStandardContains(filter) }.sorted { a, b in
            if sort != .added, a.isBrowsableDirectory != b.isBrowsableDirectory { return a.isBrowsableDirectory }
            let order: ComparisonResult
            switch sort {
            case .name: order = a.name.localizedStandardCompare(b.name)
            case .kind: order = a.kind.localizedStandardCompare(b.kind)
            case .size: order = a.size == b.size ? a.name.localizedStandardCompare(b.name) : (a.size < b.size ? .orderedAscending : .orderedDescending)
            case .modified: order = a.modified == b.modified ? a.name.localizedStandardCompare(b.name) : (a.modified < b.modified ? .orderedAscending : .orderedDescending)
            case .added:
                switch (a.added, b.added) {
                case let (left?, right?) where left != right: return ascending ? left < right : left > right
                case (_?, nil): return true
                case (nil, _?): return false
                default: return a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
            }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }

    public func validatedName(_ name: String) throws -> String {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name != ".", name != "..", !name.contains("/"), !name.contains(":"),
              name.rangeOfCharacter(from: .controlCharacters) == nil else { throw FileServiceError.invalidName }
        return name
    }

    @discardableResult
    public func createFolder(in directory: URL, name: String) throws -> URL {
        let target = directory.appendingPathComponent(try validatedName(name), isDirectory: true)
        guard !exists(target) else { throw FileServiceError.collision(name) }
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        return target
    }

    public func availableFolderName(in directory: URL) -> String {
        var index = 1
        var name = "新建文件夹"
        while exists(directory.appendingPathComponent(name)) {
            index += 1
            name = "新建文件夹 (\(index))"
        }
        return name
    }

    @discardableResult
    public func rename(_ source: URL, to name: String) throws -> URL {
        let target = source.deletingLastPathComponent().appendingPathComponent(try validatedName(name))
        if source.lastPathComponent == name { return source }
        // A case-only rename is permitted only when both paths identify the same item.
        if exists(target) {
            let sourceID = try fm.attributesOfItem(atPath: source.path)[.systemFileNumber] as? NSNumber
            let targetID = try fm.attributesOfItem(atPath: target.path)[.systemFileNumber] as? NSNumber
            let volume = try source.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            guard volume.volumeSupportsCaseSensitiveNames == false,
                  source.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame,
                  sourceID != nil, sourceID == targetID else { throw FileServiceError.collision(name) }
        }
        try fm.moveItem(at: source, to: target)
        return target
    }

    public func transfer(_ sources: [URL], to directory: URL, move: Bool) -> TransferResult {
        var result = TransferResult()
        for source in sources {
            do {
                guard exists(source) else { throw FileServiceError.missingSource(source.lastPathComponent) }
                let sameDirectory = source.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL == directory.resolvingSymlinksInPath().standardizedFileURL
                if move && sameDirectory {
                    // Pasting a cut item back into its own folder leaves the original intact.
                    result.completed.append(source)
                    continue
                }
                let target = try destination(for: source, in: directory, duplicateInPlace: !move)
                if move { try fm.moveItem(at: source, to: target) }
                else { try fm.copyItem(at: source, to: target) }
                result.completed.append(target)
            } catch {
                result.remainingSources.append(source)
                result.failures.append("\(source.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        return result
    }

    public func destination(for source: URL, in directory: URL, duplicateInPlace: Bool = false) throws -> URL {
        guard exists(source) else { throw FileServiceError.missingSource(source.lastPathComponent) }
        let realSource = source.resolvingSymlinksInPath().standardizedFileURL
        let realDirectory = directory.resolvingSymlinksInPath().standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else { throw FileServiceError.invalidDirectory }
        let target = directory.appendingPathComponent(source.lastPathComponent)
        if source.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL == realDirectory {
            guard duplicateInPlace else { throw FileServiceError.sameLocation }
            return try availableCopyURL(for: source, in: directory)
        }
        let metadata = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if metadata.isDirectory == true && metadata.isSymbolicLink != true && (realDirectory == realSource || realDirectory.path.hasPrefix(realSource.path + "/")) { throw FileServiceError.recursiveDestination }
        guard !exists(target) else { throw FileServiceError.collision(source.lastPathComponent) }
        return target
    }

    private func availableCopyURL(for source: URL, in directory: URL) throws -> URL {
        let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey])
        let plainFolder = values.isDirectory == true && values.isPackage != true && values.isSymbolicLink != true
        let ext = plainFolder ? "" : source.pathExtension
        let stem = ext.isEmpty ? source.lastPathComponent : source.deletingPathExtension().lastPathComponent
        var index = 1
        while true {
            let number = index == 1 ? "" : " (\(index))"
            let name = stem + " - 副本" + number + (ext.isEmpty ? "" : "." + ext)
            let candidate = directory.appendingPathComponent(name)
            if !exists(candidate) { return candidate }
            index += 1
        }
    }

    public func exists(_ url: URL) -> Bool {
        // attributesOfItem also detects a dangling symlink, avoiding accidental replacement.
        (try? fm.attributesOfItem(atPath: url.path)) != nil
    }
}

public struct NavigationHistory {
    public private(set) var urls: [URL]
    public private(set) var index = 0
    public var current: URL { urls[index] }
    public var canGoBack: Bool { index > 0 }
    public var canGoForward: Bool { index + 1 < urls.count }
    public init(_ initial: URL) { urls = [initial.standardizedFileURL] }
    public mutating func visit(_ url: URL) {
        let url = url.standardizedFileURL
        guard url != current else { return }
        urls = Array(urls.prefix(index + 1)) + [url]
        index += 1
    }
    public mutating func back() { if canGoBack { index -= 1 } }
    public mutating func forward() { if canGoForward { index += 1 } }
}
