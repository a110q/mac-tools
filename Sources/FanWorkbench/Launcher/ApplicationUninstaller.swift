import AppKit
import Darwin

struct ApplicationUninstaller: Sendable {
    let applications: [URL]
    let library: URL
    let running: @MainActor @Sendable (LauncherItem) -> Bool
    let copies: @MainActor @Sendable (String) -> [URL]
    let recycle: @Sendable (URL) async throws -> URL?
    var finderTrash: FinderTrash?
    var reveal: @MainActor @Sendable (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    var inTrash: @Sendable (URL) throws -> Bool = { url in
        var relationship = FileManager.URLRelationship.other
        try FileManager.default.getRelationship(&relationship, of: .trashDirectory, in: .userDomainMask, toItemAt: url)
        return relationship == .contains
    }

    static let live = Self(
        applications: LauncherCatalog.locations.filter { !$0.system }.map(\.url),
        library: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true),
        running: { item in
            NSWorkspace.shared.runningApplications.contains { app in
                guard !app.isTerminated else { return false }
                return app.bundleIdentifier?.lowercased() == item.identifier.lowercased() ||
                    app.bundleURL?.path == item.id.path ||
                    app.executableURL?.path.hasPrefix(item.id.path + "/") == true
            }
        },
        copies: { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0) },
        recycle: { try await systemRecycle($0) },
        finderTrash: .live
    )

    @MainActor static func systemRecycle(_ url: URL) async throws -> URL? {
        try Task.checkCancellation()
        let moved = try await NSWorkspace.shared.recycle([url])
        return moved.first { $0.key.path == url.path }?.value
    }

    struct Entry: Identifiable, Sendable {
        let id: URL
        let title: String
        let optionalData: Bool
        fileprivate let snapshot: Snapshot
        var bytes: Int64 { snapshot.bytes }
    }

    struct Plan: Sendable {
        let item: LauncherItem
        let application: Entry
        let related: [Entry]
        let notes: [String]
        var useFinder = false
        var entries: [Entry] { [application] + related }
        var defaults: Set<URL> { Set(entries.filter { !$0.optionalData }.map(\.id)) }
    }

    struct Outcome: Identifiable, Sendable {
        let entry: Entry
        let problem: Problem?
        let diagnostic: String?
        var id: URL { entry.id }

        init(entry: Entry, error: (any Error)? = nil) {
            self.entry = entry
            guard let error else { problem = nil; diagnostic = nil; return }
            if let issue = error as? Problem { problem = issue; diagnostic = nil; return }
            if error is CancellationError { problem = .cancelled; diagnostic = nil; return }

            // DesktopServices may name an unrelated file type in localizedDescription.
            var cause: NSError? = error as NSError
            var codes: [String] = []
            var issue = Problem.failed
            while let current = cause, codes.count < 5 {
                let code = current.code
                switch current.domain {
                case NSCocoaErrorDomain:
                    codes.append("Cocoa \(code)")
                    if code == NSUserCancelledError { issue = .cancelled }
                    if [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(code) { issue = .permission }
                case NSPOSIXErrorDomain:
                    codes.append("POSIX \(code)")
                    if code == ECANCELED { issue = .cancelled }
                    if code == EACCES || code == EPERM { issue = .permission }
                case NSOSStatusErrorDomain:
                    codes.append("OSStatus \(code)")
                    if code == userCanceledErr || code == errAuthorizationCanceled { issue = .cancelled }
                    if code == errAEEventNotPermitted || code == errAEEventWouldRequireUserConsent { issue = .automationDenied }
                    if code == afpAccessDenied || code == permErr || code == errAuthorizationDenied { issue = .permission }
                default: codes.append("错误 \(code)")
                }
                if issue == .cancelled { break }
                cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
            }
            problem = issue
            diagnostic = issue == .cancelled ? nil : codes.joined(separator: " · ")
        }
    }

    enum Problem: String, LocalizedError {
        case protected = "无法确认应用或文件归属，已保留原件。"
        case active = "应用或其后台组件正在运行，请退出后重新检查。"
        case changed = "文件已变更或不存在，请重新检查。"
        case unreadable = "无法完整读取文件，请检查访问权限。"
        case unverified = "无法核实移动结果，请检查原位置和废纸篓。"
        case permission = "macOS 未允许方匣将此项目移到废纸篓。"
        case automationDenied = "macOS 未允许方匣控制访达。"
        case finderFailed = "访达未能移走应用，原件已保留。"
        case cancelled = "已取消移动。"
        case stillInstalled = "应用仍在原位置，关联文件未处理。"
        case failed = "未能完成移动，请检查原位置和废纸篓。"
        var errorDescription: String? { rawValue }
    }

    func allows(_ item: LauncherItem) -> Bool {
        let id = item.identifier.lowercased()
        guard !item.system, item.id.isFileURL, item.id.pathExtension.lowercased() == "app",
              applications.contains(where: { $0.path == item.id.deletingLastPathComponent().path }),
              !id.hasPrefix("com.apple."), id != "com.apple", !id.hasPrefix("group."),
              !id.hasPrefix("local.fanworkbench.mac"), id != Bundle.main.bundleIdentifier?.lowercased(),
              item.identifier.utf8.count < 240 else { return false }
        return item.identifier.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9-]*)+/) != nil
    }

    private func validate(_ item: LauncherItem) throws {
        guard allows(item) else { throw Problem.protected }
        let info = item.id.appendingPathComponent("Contents/Info.plist", isDirectory: false)
        // Bundle caches metadata. Read the current file even when the path hasn't changed.
        guard let file = try checked(info), file.st_mode & S_IFMT == S_IFREG, file.st_size < 4_194_304,
              let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: info), format: nil) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == item.identifier,
              plist["CFBundlePackageType"] as? String == "APPL",
              let binary = plist["CFBundleExecutable"] as? String, !binary.isEmpty,
              !binary.contains("/"), binary != ".", binary != ".." else { throw Problem.changed }
        let executable = item.id.appendingPathComponent("Contents/MacOS/" + binary, isDirectory: false)
        guard let code = try checked(executable), code.st_mode & S_IFMT == S_IFREG,
              FileManager.default.isExecutableFile(atPath: executable.path) else { throw Problem.changed }
    }

    private func hasOtherCopy(_ item: LauncherItem, movedTo: URL? = nil) async -> Bool {
        if await copies(item.identifier).contains(where: { $0.path != item.id.path && $0.path != movedTo?.path }) {
            return true
        }
        // The launcher deduplicates identifiers, and a newly copied app might not be registered yet.
        for folder in applications {
            do {
                guard try checked(folder) != nil else { continue }
                let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [])
                for url in urls where url.pathExtension.lowercased() == "app" && url.path != item.id.path {
                    guard let node = try status(url), node.st_mode & S_IFMT == S_IFDIR else { continue }
                    if Bundle(url: url)?.bundleIdentifier?.caseInsensitiveCompare(item.identifier) == .orderedSame {
                        return true
                    }
                }
            } catch { return true }
        }
        return false
    }

    private struct Location {
        let title: String
        let folder: String
        var suffix = ""
        var optionalData = false
    }

    // Exact identifiers only. A name, vendor prefix or group entitlement does not establish ownership.
    private static let locations = [
        Location(title: "缓存", folder: "Caches"),
        Location(title: "日志", folder: "Logs"),
        Location(title: "窗口状态", folder: "Saved Application State", suffix: ".savedState"),
        Location(title: "偏好设置", folder: "Preferences", suffix: ".plist", optionalData: true),
        Location(title: "应用支持文件", folder: "Application Support", optionalData: true),
        Location(title: "网页数据", folder: "WebKit", optionalData: true),
        Location(title: "网络存储", folder: "HTTPStorages", optionalData: true),
        Location(title: "网络登录信息", folder: "HTTPStorages", suffix: ".binarycookies", optionalData: true),
        Location(title: "登录信息", folder: "Cookies", suffix: ".binarycookies", optionalData: true)
    ]

    func inspect(_ item: LauncherItem, preferFinder: Bool = false) async throws -> Plan {
        try validate(item)
        guard !(await running(item)) else { throw Problem.active }
        guard let app = try snapshot(item.id, directory: true, application: true) else { throw Problem.changed }
        let application = Entry(id: item.id, title: "应用本体", optionalData: false, snapshot: app)
        let useFinder = finderTrash != nil && (preferFinder || access(item.id.path, W_OK) != 0)
        if await hasOtherCopy(item) {
            return Plan(item: item, application: application, related: [], notes: ["存在其他副本或无法排除共用数据，保留全部关联文件。"], useFinder: useFinder)
        }
        let container = library.appendingPathComponent("Containers/\(item.identifier)/Data/Library", isDirectory: true)
        var entries: [Entry] = []
        var notes: [String] = []
        for base in [library, container] {
            for location in Self.locations {
                try Task.checkCancellation()
                let directory = ![".plist", ".binarycookies"].contains(location.suffix)
                let path = location.folder + "/" + item.identifier + location.suffix
                let url = base.appendingPathComponent(path, isDirectory: directory)
                do {
                    guard let stamp = try snapshot(url, directory: directory, application: false) else { continue }
                    let title = (base == library ? "" : "沙盒内的") + location.title
                    entries.append(Entry(id: url, title: title, optionalData: location.optionalData, snapshot: stamp))
                } catch is CancellationError { throw CancellationError() }
                catch { notes.append("无法确认或读取，保留：\(url.path)") }
            }
        }
        return Plan(item: item, application: application, related: entries, notes: notes, useFinder: useFinder)
    }

    // Track the actual directory during a manual Finder move, even if Trash renames it.
    // Never search Trash by display name or infer success from a missing source alone.
    struct FinderMove: Sendable {
        fileprivate let handle: FileHandle

        fileprivate func destination() throws -> URL {
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(handle.fileDescriptor, F_GETPATH, &path) == 0 else { throw Problem.unverified }
            return path.withUnsafeBufferPointer {
                URL(fileURLWithFileSystemRepresentation: $0.baseAddress!, isDirectory: true, relativeTo: nil)
            }
        }
    }

    func prepareFinder(_ plan: Plan) async throws -> FinderMove {
        let move = try await trackOriginal(plan)
        await reveal(plan.item.id)
        return move
    }

    private func trackOriginal(_ plan: Plan) async throws -> FinderMove {
        let item = plan.item
        try validate(item)
        guard try snapshot(item.id, directory: true, application: true) == plan.application.snapshot else {
            throw Problem.changed
        }
        guard !(await running(item)) else { throw Problem.active }
        try Task.checkCancellation()
        let fd = open(item.id.path, O_EVTONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw Problem.unreadable }
        let move = FinderMove(handle: FileHandle(fileDescriptor: fd, closeOnDealloc: true))
        var node = stat()
        guard fstat(fd, &node) == 0, stamp(node) == plan.application.snapshot.root,
              let current = try checked(item.id), stamp(current) == stamp(node) else { throw Problem.changed }
        return move
    }

    private func requestFinderMove(_ plan: Plan) async throws -> FinderMove {
        guard let finderTrash else { throw Problem.protected }
        try Task.checkCancellation()
        try await finderTrash.authorize()
        let move = try await trackOriginal(plan)
        do {
            try await finderTrash.move(plan.item.id)
        } catch {
            guard let node = try? checked(plan.item.id), stamp(node) == plan.application.snapshot.root else {
                throw Problem.unverified
            }
            throw error
        }
        return move
    }

    func perform(_ plan: Plan, selected: Set<URL>, finderMove: FinderMove? = nil) async -> [Outcome] {
        let item = plan.item
        var outcomes: [Outcome] = []
        var destination: URL?
        // Never take paths from the selection. A failed or uncertain app move stops all data moves.
        for entry in plan.entries where selected.contains(entry.id) {
            let app = entry.id == item.id
            guard app || destination != nil else { break }
            do {
                let moved: URL
                if app, finderMove != nil || plan.useFinder {
                    let move: FinderMove
                    if let finderMove { move = finderMove }
                    else { move = try await requestFinderMove(plan) }
                    if let original = try checked(item.id) {
                        guard stamp(original) == entry.snapshot.root else { throw Problem.changed }
                        throw finderMove == nil ? Problem.finderFailed : Problem.stillInstalled
                    }
                    moved = try move.destination()
                    guard (try? inTrash(moved)) == true else { throw Problem.unverified }
                } else {
                    if app { try validate(item) }
                    guard try snapshot(entry.id, directory: entry.snapshot.directory, application: app) == entry.snapshot else {
                        throw Problem.changed
                    }
                    if !app {
                        guard !(await hasOtherCopy(item, movedTo: destination)), try status(item.id) == nil,
                              let destination, let target = try status(destination), plan.application.snapshot.matches(target) else {
                            throw Problem.protected
                        }
                    }
                    guard !(await running(item)) else { throw Problem.active }
                    try Task.checkCancellation()
                    guard let current = try checked(entry.id), entry.snapshot.root == stamp(current) else { throw Problem.changed }
                    do {
                        guard let result = try await recycle(entry.id) else { throw Problem.unverified }
                        moved = result
                    } catch {
                        guard let source = try? checked(entry.id), stamp(source) == entry.snapshot.root else {
                            throw Problem.unverified
                        }
                        throw error
                    }
                }
                guard (try? status(entry.id) == nil) == true,
                      let target = try? status(moved), entry.snapshot.matches(target) else {
                    throw Problem.unverified
                }
                if app {
                    if plan.related.contains(where: { selected.contains($0.id) }) {
                        guard let after = try? snapshot(moved, directory: true, application: true),
                              after.matches(target), after.contents == entry.snapshot.contents else { throw Problem.unverified }
                    }
                    destination = moved
                }
                outcomes.append(Outcome(entry: entry))
            } catch {
                let failure = Outcome(entry: entry, error: error)
                outcomes.append(failure)
                if app || failure.problem == .cancelled { break }
            }
        }
        return outcomes
    }
}

private extension ApplicationUninstaller {
    func status(_ url: URL) throws -> stat? {
        var value = stat()
        if lstat(url.path, &value) == 0 { return value }
        if errno == ENOENT { return nil }
        throw Problem.unreadable
    }

    // lstat on the leaf alone would still follow a redirected Library or Caches directory.
    func checked(_ url: URL) throws -> stat? {
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        var result: stat?
        for component in url.pathComponents.dropFirst() {
            guard component != ".", component != ".." else { throw Problem.protected }
            current.appendPathComponent(component, isDirectory: false)
            guard let node = try status(current) else { return nil }
            guard node.st_mode & S_IFMT != S_IFLNK else { throw Problem.protected }
            result = node
        }
        return result
    }

    func stamp(_ node: stat) -> Int {
        var hash = Hasher()
        hash.combine(node.st_dev)
        hash.combine(node.st_ino)
        hash.combine(node.st_size)
        hash.combine(node.st_ctimespec.tv_sec)
        hash.combine(node.st_ctimespec.tv_nsec)
        hash.combine(node.st_mtimespec.tv_sec)
        hash.combine(node.st_mtimespec.tv_nsec)
        return hash.finalize()
    }

    func snapshot(_ url: URL, directory: Bool, application: Bool) throws -> Snapshot? {
        guard let root = try checked(url) else { return nil }
        guard root.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
              root.st_uid == geteuid() || (application && root.st_uid == 0),
              directory || root.st_nlink == 1 else { throw Problem.protected }
        var bytes = root.st_blocks * 512
        var digest = 0
        if directory {
            var failed = false
            guard let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [], errorHandler: { _, _ in
                failed = true
                return false
            }) else { throw Problem.unreadable }
            for case let child as URL in walk {
                try Task.checkCancellation()
                guard let node = try status(child), node.st_dev == root.st_dev,
                      application || node.st_uid == geteuid() else { throw Problem.protected }
                // Frameworks contain symlinks. Count links themselves, never traverse their targets.
                if node.st_mode & S_IFMT == S_IFLNK { walk.skipDescendants() }
                bytes += node.st_blocks * 512
                digest &+= stamp(node)
            }
            guard !failed else { throw Problem.unreadable }
            guard let last = try checked(url), stamp(last) == stamp(root) else { throw Problem.changed }
        }
        return Snapshot(device: root.st_dev, inode: root.st_ino, root: stamp(root), contents: digest,
                        directory: directory, bytes: bytes)
    }
}

fileprivate struct Snapshot: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let root: Int
    let contents: Int
    let directory: Bool
    let bytes: Int64

    func matches(_ node: stat) -> Bool { node.st_dev == device && node.st_ino == inode }
}
