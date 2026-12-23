import Foundation
import Darwin

public enum ArchiveFormat: String, CaseIterable {
    case zip, sevenZip, tarGzip
    public var fileExtension: String {
        switch self { case .zip: return "zip"; case .sevenZip: return "7z"; case .tarGzip: return "tar.gz" }
    }
    public var title: String {
        switch self { case .zip: return "ZIP"; case .sevenZip: return "7z"; case .tarGzip: return "tar.gz" }
    }
}

public struct ArchiveProgress {
    public let stage: String
    public let percent: Int?
}
public struct ArchiveLimits {
    public var entries: Int
    public var bytes: Int64
    public init(entries: Int = 200_000, bytes: Int64 = 100 * 1024 * 1024 * 1024) {
        self.entries = entries; self.bytes = bytes
    }
}
public enum ArchiveServiceError: LocalizedError {
    case message(String), cancelled, password, missingVolume(String), unsafePath(String), limit
    public var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .cancelled: return "已取消，原文件保留。"
        case .password: return "密码不正确或尚未填写。请重新输入压缩包密码。"
        case .missingVolume(let name): return "缺少分卷“\(name)”。请把同一组的所有分卷放在同一个文件夹里，再打开第一卷。"
        case .unsafePath(let name): return "压缩包包含不能安全还原的路径或链接：\(name)。已停止操作，原文件保留。"
        case .limit: return "解压内容超过单次处理上限，已停止。请拆分压缩包后再试。"
        }
    }
}

/// A cancellation handle owns only the child process started for this operation.
public final class ArchiveCancellation {
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?
    public init() {}
    public func cancel() {
        lock.lock(); cancelled = true
        if let process, process.isRunning { process.terminate() }
        lock.unlock()
    }
    public func check() throws {
        lock.lock(); let value = cancelled; lock.unlock()
        if value { throw ArchiveServiceError.cancelled }
    }
    fileprivate func started(_ child: Process) {
        lock.lock(); process = child
        if cancelled && child.isRunning { child.terminate() }
        lock.unlock()
    }
    fileprivate func finished(_ child: Process) {
        lock.lock(); if process === child { process = nil }; lock.unlock()
    }
}

public struct ArchiveService {
    private let fm = FileManager.default
    private let engine: URL
    private let limits: ArchiveLimits
    public init(engineURL: URL? = nil, limits: ArchiveLimits = ArchiveLimits()) {
        engine = engineURL ?? (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("7zip/7zz")
        self.limits = limits
    }
    private static let extensions = ["tar.gz", "tar.bz2", "tar.xz", "tgz", "tbz2", "txz", "zip", "7z", "rar", "tar", "gz", "bz2", "xz"]
    public static func canExtract(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        if extensions.contains(where: { name.hasSuffix("." + $0) }) { return true }
        return name.range(of: #"\.(7z|zip|tar|tar\.gz)\.\d{3,}$"#, options: .regularExpression) != nil
            || name.range(of: #"\.[rz]\d{2,}$"#, options: .regularExpression) != nil
    }
    public static func extractionName(_ url: URL) -> String {
        var name = url.lastPathComponent
        name = name.replacingOccurrences(of: #"\.part\d+\.rar$"#, with: ".rar", options: [.regularExpression, .caseInsensitive])
        name = name.replacingOccurrences(of: #"\.\d{3,}$"#, with: "", options: .regularExpression)
        for ext in extensions where name.lowercased().hasSuffix("." + ext) {
            let stem = String(name.dropLast(ext.count + 1))
            return stem.isEmpty ? "解压文件" : stem
        }
        return name + " - 解压"
    }
    public static func defaultName(_ sources: [URL]) -> String {
        guard sources.count == 1, let first = sources.first else { return "压缩文件" }
        let directory = (try? first.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let stem = directory ? first.lastPathComponent : first.deletingPathExtension().lastPathComponent
        return stem.isEmpty ? "压缩文件" : stem
    }

    public func compress(_ sources: [URL], in destination: URL, format: ArchiveFormat = .zip,
                         name: String? = nil, password: String = "", volumeBytes: Int64? = nil,
                         cancellation: ArchiveCancellation = ArchiveCancellation(),
                         progress: ((ArchiveProgress) -> Void)? = nil) throws -> URL {
        guard !sources.isEmpty else { throw ArchiveServiceError.message("请先选择文件或文件夹。") }
        try validatePassword(password)
        if format == .zip && (!password.unicodeScalars.allSatisfy({ (0x20...0x7e).contains($0.value) }) || password.utf8.count > 99) {
            throw ArchiveServiceError.message("ZIP 密码请使用最多 99 个英文字母、数字或英文符号。需要中文密码时，请选择 7z。")
        }
        if format == .tarGzip && (!password.isEmpty || volumeBytes != nil) {
            throw ArchiveServiceError.message("tar.gz 不支持此处的密码与分卷设置，请改选 ZIP 或 7z。")
        }
        if let volumeBytes, volumeBytes < 1024 { throw ArchiveServiceError.message("每卷大小不能小于 1 KB。") }
        let parent = try directory(destination)
        let stem = name ?? Self.defaultName(sources)
        try validateName(stem)
        let commonParent = sources[0].deletingLastPathComponent().standardizedFileURL
        var names = Set<String>()
        for source in sources {
            guard source.deletingLastPathComponent().standardizedFileURL == commonParent else {
                throw ArchiveServiceError.message("请选择同一个文件夹里的项目进行压缩。")
            }
            guard names.insert(key(source.lastPathComponent)).inserted else { throw FileServiceError.collision(source.lastPathComponent) }
            let actual = source.resolvingSymlinksInPath().standardizedFileURL
            if parent == actual || parent.path.hasPrefix(actual.path + "/") { throw FileServiceError.recursiveDestination }
        }
        let work = try staging(in: parent)
        do {
            // Check source names/links without following symbolic links into other folders.
            for source in sources { try validateSource(source, archivePath: source.lastPathComponent, cancellation: cancellation) }
            let resultFolder = work.appendingPathComponent("结果")
            try fm.createDirectory(at: resultFolder, withIntermediateDirectories: false)
            let output = resultFolder.appendingPathComponent(stem + "." + format.fileExtension)
            let inputs = sources.map { "./" + $0.lastPathComponent }
            var args = ["a", "-y", "-snl", "-mmt=2"]
            // ZIP member names have their own encoding flag, independent of 7-Zip's console encoding.
            if format == .zip { args += ["-mcu=on", "-mm=Deflate"] }
            if !password.isEmpty {
                args += ["-p"]
                args += format == .sevenZip ? ["-mhe=on"] : ["-mem=AES256"]
            }
            if let volumeBytes { args += ["-v\(volumeBytes)b"] }
            if format == .tarGzip {
                let tar = work.appendingPathComponent(stem + ".tar")
                _ = try run(["a", "-ttar", "-snl", tar.path, "--"] + inputs, cwd: commonParent, work: work, password: "", stage: "正在打包", cancellation: cancellation, progress: progress)
                _ = try run(["a", "-tgzip", "-mx=5", output.path, "--", tar.path], cwd: work, work: work, password: "", stage: "正在压缩", cancellation: cancellation, progress: progress)
            } else {
                args += ["-t" + (format == .zip ? "zip" : "7z"), "-mx=5", output.path, "--"] + inputs
                _ = try run(args, cwd: commonParent, work: work, password: password, stage: "正在压缩", cancellation: cancellation, progress: progress)
            }
            let firstVolume = volumeBytes == nil ? output : URL(fileURLWithPath: output.path + ".001")
            _ = try run(["t", "--", firstVolume.path], cwd: work, work: work, password: password, stage: "正在校验压缩包", cancellation: cancellation, progress: progress)
            try cancellation.check()
            let published = volumeBytes == nil
                ? try publish(output, in: parent, stem: stem, suffix: "." + format.fileExtension)
                : try publish(resultFolder, in: parent, stem: stem + " - 分卷", suffix: "")
            try fm.removeItem(at: work)
            return published
        } catch { throw cleanup(error, work: work) }
    }

    public func extract(_ requested: URL, in destination: URL, password: String = "",
                        cancellation: ArchiveCancellation = ArchiveCancellation(),
                        progress: ((ArchiveProgress) -> Void)? = nil) throws -> URL {
        guard Self.canExtract(requested) else { throw ArchiveServiceError.message("请选择 ZIP、7z、RAR、tar 系列压缩包或它们的分卷。") }
        try validatePassword(password)
        let source = try firstVolume(requested)
        let parent = try directory(destination)
        let work = try staging(in: parent)
        do {
            let output = work.appendingPathComponent("结果")
            try fm.createDirectory(at: output, withIntermediateDirectories: false)
            var archive = source
            let lower = source.lastPathComponent.lowercased()
            let nestedTar = [".tar.gz", ".tar.bz2", ".tar.xz", ".tgz", ".tbz2", ".txz"].contains { lower.hasSuffix($0) }
            if nestedTar {
                let inner = work.appendingPathComponent("中间文件")
                try fm.createDirectory(at: inner, withIntermediateDirectories: false)
                try preflight(archive, work: work, password: password, cancellation: cancellation, progress: progress)
                _ = try run(["x", "-y", "-aos", "-o" + inner.path, "--", archive.path], cwd: work, work: work, password: password, stage: "正在读取 tar 压缩包", cancellation: cancellation, progress: progress)
                try validateOutput(inner, cancellation: cancellation)
                let contents = try fm.contentsOfDirectory(at: inner, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard contents.count == 1, try contents[0].resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true else {
                    throw ArchiveServiceError.message("tar 压缩包结构不完整，未生成解压结果。")
                }
                archive = contents[0]
            }
            try preflight(archive, work: work, password: password, cancellation: cancellation, progress: progress)
            _ = try run(["x", "-y", "-aos", "-o" + output.path, "--", archive.path], cwd: work, work: work, password: password, stage: "正在解压", cancellation: cancellation, progress: progress)
            try validateOutput(output, cancellation: cancellation)
            try cancellation.check()
            let result = try publish(output, in: parent, stem: Self.extractionName(source), suffix: "")
            try fm.removeItem(at: work)
            return result
        } catch { throw cleanup(error, work: work) }
    }

    private func preflight(_ source: URL, work: URL, password: String, cancellation: ArchiveCancellation,
                           progress: ((ArchiveProgress) -> Void)?) throws {
        // Keep archive headers: -ba hides the missing-last-volume diagnostic in RAR.
        let listing = try run(["l", "-slt", "-bsp0", "--", source.path], cwd: work, work: work, password: password, stage: "正在检查压缩包", cancellation: cancellation, progress: progress)
            .replacingOccurrences(of: "\r\n", with: "\n")
        guard let separator = listing.range(of: "\n----------\n") else {
            throw ArchiveServiceError.message("无法读取压缩包的文件清单，未生成解压结果。")
        }
        var seen = Set<String>(), count = 0, total: Int64 = 0
        let blocks = listing[separator.upperBound...].components(separatedBy: "\n\n")
        for block in blocks {
            let lines = block.components(separatedBy: "\n")
            let paths = lines.filter { $0.hasPrefix("Path = ") }
            guard !paths.isEmpty else { continue }
            guard paths.count == 1 else { throw ArchiveServiceError.message("压缩包的文件名记录无法安全读取。") }
            let raw = String(paths[0].dropFirst(7))
            let path = try normalized(raw)
            if path.isEmpty { continue }
            guard seen.insert(key(path)).inserted else { throw ArchiveServiceError.message("压缩包内有重复或冲突的名称：\(path)。") }
            let sizes = lines.filter { $0.hasPrefix("Size = ") }
            guard sizes.count == 1, let size = Int64(sizes[0].dropFirst(7)), size >= 0 else {
                throw ArchiveServiceError.message("压缩包缺少可靠的文件大小信息：\(path)。")
            }
            count += 1
            guard count <= limits.entries, size <= limits.bytes - total else { throw ArchiveServiceError.limit }
            total += size
            for line in lines where line.hasPrefix("Symbolic Link = ") && line.count > 16 { try validateLink(String(line.dropFirst(16)), at: path) }
            for line in lines where line.hasPrefix("Hard Link = ") && line.count > 12 { _ = try normalized(String(line.dropFirst(12))) }
        }
        // The engine also verifies data checksums while extracting.
        if let free = try? work.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           total > Int64(free) { throw ArchiveServiceError.message("目标磁盘空间不足，请选择空闲空间更多的文件夹。") }
    }

    private func validateOutput(_ root: URL, cancellation: ArchiveCancellation) throws {
        var count = 0, total: Int64 = 0
        var hardLinks: [String: (found: Int, expected: UInt16)] = [:]
        var enumerationError: Error?
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: nil, errorHandler: { _, error in enumerationError = error; return false }) else {
            throw ArchiveServiceError.message("无法检查解压结果。")
        }
        for case let url as URL in enumerator {
            try cancellation.check()
            let path = String(url.path.dropFirst(root.path.count + 1))
            _ = try normalized(path)
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw posix(url.path) }
            count += 1
            guard count <= limits.entries else { throw ArchiveServiceError.limit }
            switch info.st_mode & S_IFMT {
            case S_IFDIR: break
            case S_IFREG:
                guard info.st_size >= 0, info.st_size <= limits.bytes - total else { throw ArchiveServiceError.limit }
                total += info.st_size
                let inode = "\(info.st_dev):\(info.st_ino)"
                let prior = hardLinks[inode]?.found ?? 0
                hardLinks[inode] = (prior + 1, info.st_nlink)
            case S_IFLNK:
                enumerator.skipDescendants()
                try validateLink(fm.destinationOfSymbolicLink(atPath: url.path), at: path)
                let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
                guard resolved == root.path || resolved.hasPrefix(root.path + "/") else { throw ArchiveServiceError.unsafePath(path) }
            default: throw ArchiveServiceError.unsafePath(path)
            }
        }
        if let enumerationError { throw enumerationError }
        guard hardLinks.values.allSatisfy({ $0.found == Int($0.expected) }) else {
            throw ArchiveServiceError.message("压缩包包含指向结果文件夹以外的硬链接，已停止。")
        }
    }
    private func validateSource(_ root: URL, archivePath: String, cancellation: ArchiveCancellation) throws {
        try cancellation.check()
        _ = try normalized(archivePath)
        var info = stat()
        guard lstat(root.path, &info) == 0 else { throw posix(root.path) }
        switch info.st_mode & S_IFMT {
        case S_IFLNK: try validateLink(fm.destinationOfSymbolicLink(atPath: root.path), at: archivePath)
        case S_IFREG: break
        case S_IFDIR:
            for child in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                try validateSource(child, archivePath: archivePath + "/" + child.lastPathComponent, cancellation: cancellation)
            }
        default: throw ArchiveServiceError.unsafePath(archivePath)
        }
    }

    private func firstVolume(_ requested: URL) throws -> URL {
        let parent = requested.deletingLastPathComponent()
        let name = requested.lastPathComponent
        var wanted = name
        var expression: String?
        var firstNumber = 1
        if let range = name.range(of: #"\.\d{3,}$"#, options: .regularExpression) {
            let width = name[range].count - 1
            let base = String(name[..<range.lowerBound])
            wanted = base + "." + String(repeating: "0", count: width - 1) + "1"
            expression = "^" + NSRegularExpression.escapedPattern(for: base) + #"\.(\d{3,})$"#
        } else if let range = name.range(of: #"\.part\d+\.rar$"#, options: [.regularExpression, .caseInsensitive]) {
            let suffix = String(name[range])
            let digits = suffix.filter(\.isNumber)
            let base = String(name[..<range.lowerBound])
            wanted = base + ".part" + String(repeating: "0", count: max(0, digits.count - 1)) + "1.rar"
            expression = "^" + NSRegularExpression.escapedPattern(for: base) + #"\.part(\d+)\.rar$"#
        } else if let range = name.range(of: #"\.[rz]\d{2,}$"#, options: [.regularExpression, .caseInsensitive]) {
            let suffix = String(name[range]).lowercased()
            wanted = String(name[..<range.lowerBound]) + (suffix.hasPrefix(".r") ? ".rar" : ".zip")
        }
        let siblings = try fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
        guard let first = siblings.first(where: { $0.lastPathComponent.caseInsensitiveCompare(wanted) == .orderedSame }) else {
            throw ArchiveServiceError.missingVolume(wanted)
        }
        if let expression {
            let regex = try NSRegularExpression(pattern: expression, options: [.caseInsensitive])
            let numbers = siblings.compactMap { url -> Int? in
                let text = url.lastPathComponent
                guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                      let range = Range(match.range(at: 1), in: text) else { return nil }
                return Int(text[range])
            }.sorted()
            for number in numbers {
                guard number == firstNumber else { throw ArchiveServiceError.message("分卷不完整，缺少第 \(firstNumber) 卷。请把同一组分卷放在一起。") }
                firstNumber += 1
            }
        }
        return first
    }

    private func run(_ arguments: [String], cwd: URL, work: URL, password: String, stage: String,
                     cancellation: ArchiveCancellation, progress: ((ArchiveProgress) -> Void)?) throws -> String {
        try cancellation.check()
        guard fm.isExecutableFile(atPath: engine.path) else { throw ArchiveServiceError.message("内置压缩引擎缺失，请使用完整的窗格应用包。") }
        // Even a hostile archive cannot write outside this operation's private work directory.
        // Passwords go to stdin only, never process arguments, environment, logs or disk.
        let escaped = work.resolvingSymlinksInPath().path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let profile = "(version 1)(allow default)(deny network*)(deny file-write*)(allow file-write* (subpath \"\(escaped)\"))"
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        let progressSwitch = arguments.contains(where: { $0.hasPrefix("-bsp") }) ? [] : ["-bsp1"]
        child.arguments = ["-p", profile, engine.path] + Array(arguments.prefix(1)) + ["-sccUTF-8", "-bso1", "-bse1"] + progressSwitch + Array(arguments.dropFirst())
        child.currentDirectoryURL = cwd
        child.environment = ["LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8", "TMPDIR": work.path, "PATH": "/usr/bin:/bin"]
        let output = Pipe(), input = Pipe()
        child.standardOutput = output; child.standardError = output; child.standardInput = input
        progress?(ArchiveProgress(stage: stage, percent: nil))
        try child.run()
        cancellation.started(child)
        defer {
            if child.isRunning { child.terminate(); child.waitUntilExit() }
            cancellation.finished(child)
        }
        try? output.fileHandleForWriting.close()
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try input.fileHandleForWriting.write(contentsOf: Data(String(repeating: password + "\n", count: 4).utf8))
        } catch { /* Some unencrypted commands finish without reading stdin. Exit status remains authoritative. */ }
        try? input.fileHandleForWriting.close()
        var captured = Data(), tail = ""
        let percentPattern = try! NSRegularExpression(pattern: #"(?:^|[\r\n\x08])\s*(\d{1,3})%(?:\s|$)"#)
        var lastPercent = -1
        while let chunk = try output.fileHandleForReading.read(upToCount: 64 * 1024), !chunk.isEmpty {
            captured.append(chunk)
            if captured.count > 48 * 1024 * 1024 { child.terminate(); break }
            tail = String((tail + String(decoding: chunk, as: UTF8.self)).suffix(512))
            if let match = percentPattern.matches(in: tail, range: NSRange(tail.startIndex..., in: tail)).last,
               let range = Range(match.range(at: 1), in: tail), let value = Int(tail[range]),
               (0...100).contains(value), value != lastPercent {
                lastPercent = value; progress?(ArchiveProgress(stage: stage, percent: value))
            }
        }
        child.waitUntilExit()
        try cancellation.check()
        if captured.count > 48 * 1024 * 1024 { throw ArchiveServiceError.limit }
        let result = String(decoding: captured, as: UTF8.self)
        guard child.terminationReason == .exit, child.terminationStatus == 0 else {
            let lower = result.lowercased()
            if lower.contains("wrong password") || lower.contains("password is incorrect") { throw ArchiveServiceError.password }
            if lower.contains("missing volume") || lower.contains("unexpected end") {
                throw ArchiveServiceError.message("压缩包不完整或分卷缺失。请把全部分卷放在同一文件夹，并确认文件已下载完成。")
            }
            if lower.contains("unsupported method") { throw ArchiveServiceError.message("压缩包使用了当前引擎不支持的方法，请用原压缩软件重新保存为 ZIP 或 7z。") }
            if child.terminationStatus == 255 { throw ArchiveServiceError.cancelled }
            // Do not include tool output: malicious filenames or password prompts can contain sensitive text.
            throw ArchiveServiceError.message("压缩包处理失败，未生成结果。请检查文件是否损坏、磁盘空间和访问权限。")
        }
        return result
    }

    private func validateName(_ name: String) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name != ".", name != "..", !name.contains("/"), !name.contains(":"),
              !name.contains("\0"), !name.contains("\\"), name.rangeOfCharacter(from: .newlines) == nil else {
            throw FileServiceError.invalidName
        }
    }
    private func validatePassword(_ password: String) throws {
        guard password.utf8.count <= 4096, !password.contains("\0"), password.rangeOfCharacter(from: .newlines) == nil else {
            throw ArchiveServiceError.message("密码不能包含换行或空字符，长度不能超过 4096 字节。")
        }
    }
    private func normalized(_ raw: String) throws -> String {
        guard !raw.hasPrefix("/"), !raw.contains("\\"), !raw.contains(":"), !raw.contains("\0"),
              raw.rangeOfCharacter(from: .newlines) == nil else { throw ArchiveServiceError.unsafePath(raw) }
        let parts = raw.split(separator: "/").map(String.init).filter { $0 != "." }
        guard !parts.contains("..") else { throw ArchiveServiceError.unsafePath(raw) }
        return parts.joined(separator: "/")
    }
    private func validateLink(_ target: String, at path: String) throws {
        guard !target.isEmpty, !target.hasPrefix("/"), !target.contains("\\"), !target.contains(":"),
              target.rangeOfCharacter(from: .newlines) == nil else { throw ArchiveServiceError.unsafePath(path) }
        var parts = path.split(separator: "/").dropLast().map(String.init)
        for part in target.split(separator: "/") {
            if part == ".." {
                guard !parts.isEmpty else { throw ArchiveServiceError.unsafePath(path) }
                parts.removeLast()
            } else if part != "." { parts.append(String(part)) }
        }
    }
    private func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }
    private func directory(_ url: URL) throws -> URL {
        let actual = url.resolvingSymlinksInPath().standardizedFileURL
        guard try actual.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw FileServiceError.invalidDirectory }
        return actual
    }
    private func staging(in parent: URL) throws -> URL {
        let url = parent.appendingPathComponent(".窗格-压缩临时-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return url
    }
    private func publish(_ source: URL, in parent: URL, stem: String, suffix: String) throws -> URL {
        try validateName(stem)
        let isDirectory = try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        for index in 1...100_000 {
            let target = parent.appendingPathComponent(stem + (index == 1 ? "" : " (\(index))") + suffix, isDirectory: isDirectory)
            if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            if errno != EEXIST { throw posix(target.path) }
        }
        throw FileServiceError.collision(stem + suffix)
    }
    private func cleanup(_ original: Error, work: URL) -> Error {
        do {
            if fm.fileExists(atPath: work.path) { try fm.removeItem(at: work) }
            return original
        } catch {
            return ArchiveServiceError.message(original.localizedDescription + "\n\n未完成的临时文件保留在：" + work.path)
        }
    }
    private func posix(_ path: String) -> Error { NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: path]) }
}
