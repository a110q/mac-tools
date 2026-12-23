import Foundation

struct AppError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}
struct Profile: Codable, Equatable {
    var destination = ""
    var gateway = ""
    var domain = "apple.com"
    func validated() throws -> Profile {
        let target = try IPv4Target(destination)
        guard validIPv4(gateway) else { throw AppError("请输入完整的网关 IPv4 地址，例如 192.168.64.254。每段应为 0–255，不能带空格或前导零。") }
        guard target.isNetwork || target.address != gateway else { throw AppError("目标 IP 和网关不能相同。") }
        guard validDomain(domain) else { throw AppError("DNS 查询域名格式不正确，例如 apple.com。请输入域名，不要输入网址或路径。") }
        return self
    }
    var target: IPv4Target { try! IPv4Target(destination) } // Call validated() before using user input.
}
func ipv4Number(_ text: String) -> UInt32 {
    text.split(separator: ".").reduce(UInt32(0)) { ($0 << 8) | UInt32($1)! }
}
func ipv4Text(_ number: UInt32) -> String {
    [24, 16, 8, 0].map { String((number >> $0) & 255) }.joined(separator: ".")
}
struct IPv4Target: Equatable {
    let address: String
    let prefix: Int
    var isNetwork: Bool { prefix < 32 }
    var canonical: String { isNetwork ? "\(address)/\(prefix)" : address }
    var count: UInt64 { UInt64(1) << (32 - prefix) }
    var netmask: String { ipv4Text(UInt32.max << (32 - prefix)) }
    var lastAddress: String { ipv4Text(ipv4Number(address) | UInt32(count - 1)) }
    var probeAddress: String { prefix < 31 ? ipv4Text(ipv4Number(address) + 1) : address }
    var explanation: String { isNetwork ? "包含 \(address) 至 \(lastAddress)，共 \(count) 个地址。" : "只影响这一个 IP 地址。" }
    static func wildcardNetwork(_ text: String) -> String? {
        let octets = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard octets.count == 4, let first = octets.firstIndex(of: "*"), first > 0,
              octets[first...].allSatisfy({ $0 == "*" }) else { return nil }
        let base = (Array(octets[..<first]) + Array(repeating: "0", count: 4 - first)).joined(separator: ".")
        guard validIPv4(base) else { return nil }
        return base + "/" + String(first * 8)
    }
    init(_ text: String) throws {
        if let example = Self.wildcardNetwork(text) {
            throw AppError("不支持直接填写星号。请选“整个网段”，改填 \(example)，范围与 \(text) 相同。")
        }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard (1...2).contains(parts.count), validIPv4(parts[0]) else { throw AppError("请输入完整的 IPv4 地址；整个网段请写成 192.168.10.0/24。不要带空格、命令或前导零。") }
        let bits: Int
        if parts.count == 2 {
            guard let n = Int(parts[1]), String(n) == parts[1], (1...32).contains(n) else { throw AppError("斜杠后请输入 1–32，例如 /24。/0 会改变默认路线，本软件不支持。") }
            bits = n
        } else { bits = 32 }
        let mask = UInt32.max << (32 - bits)
        let base = ipv4Number(parts[0]) & mask
        guard base == ipv4Number(parts[0]) else { throw AppError("这个网段的起点应为 \(ipv4Text(base))/\(bits)。请核对后填写，软件不会自动扩大范围。") }
        address = parts[0]; prefix = bits
    }
    func contains(_ ip: String) -> Bool {
        guard validIPv4(ip) else { return false }
        return ipv4Number(ip) & (UInt32.max << (32 - prefix)) == ipv4Number(address)
    }
    func validatedProbe(_ text: String) throws -> String {
        guard contains(text) else { throw AppError("请输入这个网段里的一个完整 IP：\(canonical)。") }
        guard !isNetwork || prefix >= 31 || (text != address && text != lastAddress) else { throw AppError("请填写网段内一台设备的 IP，不要填写网段起点或广播地址。") }
        return text
    }
    func matchesTableDestination(_ text: String, flags: String) -> Bool {
        if flags.contains("H") { return !isNetwork && (text == address || text == address + "/32") }
        guard isNetwork else { return false }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count) else { return false }
        let octets = parts[0].split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard (1...4).contains(octets.count), octets.allSatisfy({ Int($0).map { (0...255).contains($0) } ?? false }) else { return false }
        let bits = parts.count == 2 ? Int(parts[1]) : octets.count * 8
        let padded = (octets + Array(repeating: "0", count: 4 - octets.count)).joined(separator: ".")
        return bits == prefix && padded == address
    }
}
func validIPv4(_ value: String) -> Bool {
    let parts = value.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return false }
    let nums = parts.compactMap { part -> Int? in
        guard !part.isEmpty, part.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let n = Int(part), n <= 255, String(n) == part else { return nil }
        return n
    }
    return nums.count == 4 && nums[0] > 0 && nums[0] < 224 && nums[0] != 127
}
func validDomain(_ value: String) -> Bool {
    guard !value.isEmpty, value.utf8.count <= 253 else { return false }
    return value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
        !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" && label.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }
    }
}
struct CommandResult { let status: Int32; let output: String }
protocol CommandRunning: Sendable { func run(_ path: String, _ args: [String], timeout: TimeInterval) throws -> CommandResult }
final class SystemRunner: CommandRunning {
    func run(_ path: String, _ args: [String], timeout: TimeInterval = 15) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"; env["LANG"] = "C"
        process.environment = env
        let pipe = Pipe(); process.standardOutput = pipe; process.standardError = pipe
        try process.run()
        let timeoutWork = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timeoutWork)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit(); timeoutWork.cancel()
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return CommandResult(status: process.terminationStatus, output: output)
    }
}
struct RouteEntry: Equatable {
    let destination: String; let gateway: String; let flags: String; let interface: String
    var isStaticHost: Bool { flags.contains("H") && flags.contains("S") && !flags.contains("W") && !flags.contains("L") }
    var isStaticRoute: Bool { flags.contains("S") && !flags.contains("W") && !flags.contains("L") }
    var isScoped: Bool { flags.contains("I") }
    static func parse(_ text: String, destination: String) -> [RouteEntry] {
        guard let target = try? IPv4Target(destination) else { return [] }
        return text.components(separatedBy: .newlines).compactMap { line in
            let fields = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard fields.count >= 4, target.matchesTableDestination(fields[0], flags: fields[2]) else { return nil }
            return RouteEntry(destination: destination, gateway: fields[1], flags: fields[2], interface: fields[3])
        }
    }
}
struct Snapshot {
    let entries: [RouteEntry]; let selectedGateway: String?; let selectedInterface: String?; let routeOutput: String
    var staticEntries: [RouteEntry] { entries.filter { $0.isStaticRoute } }
    var blockingEntries: [RouteEntry] { entries.filter { $0.isStaticRoute || !$0.flags.contains("H") } }
    func isConfigured(_ profile: Profile) -> Bool {
        blockingEntries.count == 1 && staticEntries.count == 1 && staticEntries[0].gateway == profile.gateway && staticEntries[0].flags.contains("G") && staticEntries[0].flags.contains("U") && !staticEntries[0].isScoped && !staticEntries[0].flags.contains("R") && !staticEntries[0].flags.contains("B")
    }
    static func value(_ key: String, in text: String) -> String? {
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(key + ":") { return String(trimmed.dropFirst(key.count + 1)).trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }
}

enum CommandPlatform: Int, CaseIterable {
    case macOS, linux, windows
    var name: String { switch self { case .macOS: return "macOS"; case .linux: return "Linux"; case .windows: return "Windows" } }
    var instruction: String {
        switch self {
        case .macOS: return "在 Mac 终端执行，需要管理员授权。"
        case .linux: return "在 Linux 终端执行，需要 sudo 和 ip 命令。"
        case .windows: return "在 Windows 以管理员身份打开命令提示符（CMD）后执行。"
        }
    }
}
enum RouteLifetime: Int { case temporary, persistent }
func shellQuoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }
struct MacRouteTuple: Equatable {
    let destination: String
    let mask: String
    let gateway: String
    var arguments: [String] { [destination, mask, gateway] }
}
struct MacRouteSnapshot: Equatable {
    let service: String
    let raw: String
    let routes: [MacRouteTuple]
    init(service: String, output: String) throws {
        guard !service.isEmpty, service.utf8.count <= 200, !service.contains(where: { $0.isNewline || $0 == "\0" }) else { throw AppError("请填写准确的 Mac 网络服务名，例如 Wi-Fi。") }
        self.service = service; raw = output.trimmingCharacters(in: .newlines)
        if raw == "There are no additional IPv4 routes on " + service + "." { routes = []; return }
        func numericIP(_ text: String) -> Bool {
            let fields = text.split(separator: ".", omittingEmptySubsequences: false)
            return fields.count == 4 && fields.allSatisfy { f in Int(f).map { (0...255).contains($0) && String($0) == f } ?? false }
        }
        var entries: [MacRouteTuple] = []
        for line in raw.components(separatedBy: .newlines) where !line.isEmpty {
            let fields = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard fields.count == 3, fields.allSatisfy(numericIP) else { throw AppError("无法识别这项服务的附加路线格式，未生成修改命令，避免丢失已有路线。") }
            entries.append(MacRouteTuple(destination: fields[0], mask: fields[1], gateway: fields[2]))
        }
        guard !entries.isEmpty else { throw AppError("附加路线读取为空，无法确认配置。请重新读取。") }
        routes = entries
    }
    func guardedSet(_ entries: [MacRouteTuple]) -> String {
        let command = (["sudo /usr/sbin/networksetup -setadditionalroutes", shellQuoted(service)] + entries.flatMap { $0.arguments.map(shellQuoted) }).joined(separator: " ")
        return "if [ \"$(/usr/sbin/networksetup -getadditionalroutes \(shellQuoted(service)))\" = \(shellQuoted(raw)) ]; then\n  \(command)\nelse\n  printf '%s\\n' '网络配置已变化，请回软件重新读取配置后再复制。'\nfi"
    }
}
struct RouteCommands: Equatable {
    let add: String
    let remove: String
    let addComment: String
    let removeComment: String
    var addAvailable = true
    var removeAvailable = true
    let platform: CommandPlatform
    func annotated(addition: Bool) -> String {
        let comment = addition ? addComment : removeComment
        let note = platform == .windows ? "REM " + comment : ": " + shellQuoted(comment)
        return note + "\n" + (addition ? add : remove)
    }
    init(profile: Profile, platform: CommandPlatform, lifetime: RouteLifetime = .temporary, connection: String = "", macSnapshot: MacRouteSnapshot? = nil) throws {
        _ = try profile.validated()
        self.platform = platform
        let target = profile.target
        let description = "访问 \(target.canonical)，经过网关 \(profile.gateway)"
        if lifetime == .persistent {
            switch platform {
            case .windows:
                let parameters = "\(target.address) MASK \(target.netmask) \(profile.gateway)"
                add = "route /p ADD " + parameters
                remove = "route DELETE " + parameters
                addComment = "永久添加：" + description + "；重启后仍保留。"
                removeComment = "永久删除：取消这条路线及其重启保留记录；不需要 /p。"
            case .linux:
                guard !connection.isEmpty, connection.utf8.count <= 200, !connection.contains(where: { $0.isNewline || $0 == "\0" }) else { throw AppError("请填写 Linux 上 NetworkManager 的连接名称，可用 nmcli connection show 查看。") }
                let destination = target.isNetwork ? target.canonical : target.address + "/32"
                let route = shellQuoted(destination + " " + profile.gateway)
                add = "sudo nmcli connection modify id " + shellQuoted(connection) + " +ipv4.routes " + route
                remove = "sudo nmcli connection modify id " + shellQuoted(connection) + " -ipv4.routes " + route
                addComment = "永久保存到连接“\(connection)”：" + description + "；下次连接时生效。"
                removeComment = "删除连接“\(connection)”中这条已保存路线；下次连接生效，当前路线需另用临时删除。"
            case .macOS:
                guard let snapshot = macSnapshot, snapshot.service == connection else { throw AppError("请填写 Mac 网络服务名并点“读取配置”，确认已有路线后生成命令。") }
                let entry = MacRouteTuple(destination: target.address, mask: target.netmask, gateway: profile.gateway)
                let sameTarget = snapshot.routes.filter { $0.destination == entry.destination && $0.mask == entry.mask }
                guard sameTarget.allSatisfy({ $0 == entry }) else { throw AppError("这项服务已经为同一目标保存了其他网关，未生成修改命令。") }
                if snapshot.routes.contains(entry) {
                    add = "# 这条路线已保存在该服务，无需重复添加。"; addAvailable = false
                } else { add = snapshot.guardedSet(snapshot.routes + [entry]) }
                let remaining = snapshot.routes.filter { $0 != entry }
                if remaining.count == snapshot.routes.count {
                    remove = "# 当前配置没有这条已保存路线。添加后请重新读取配置，再生成永久删除命令。"; removeAvailable = false
                } else { remove = snapshot.guardedSet(remaining) }
                addComment = "永久保存到网络服务“\(connection)”：" + description + "；重启后保留，其他附加路线不变。"
                removeComment = "永久删除：只移除“\(connection)”里这条路线，保留其他附加路线；当前仍存在时再用临时删除。"
            }
        } else {
            addComment = "临时添加：" + description + "；重启后不保留。"
            removeComment = "临时删除：立即取消这条系统路线；不删除软件列表记录。" + (platform == .windows ? "若有永久记录，也会一并删除。" : "不取消已保存的永久配置。")
            switch platform {
            case .macOS:
                add = "sudo " + (try RouteService.command(.add, profile))
                remove = "sudo " + (try RouteService.command(.delete, profile))
            case .linux:
                let destination = target.isNetwork ? target.canonical : target.address + "/32"
                add = "sudo ip -4 route add \(destination) via \(profile.gateway)"
                remove = "sudo ip -4 route del \(destination) via \(profile.gateway)"
            case .windows:
                let parameters = "\(target.address) MASK \(target.netmask) \(profile.gateway)"
                add = "route ADD " + parameters
                remove = "route DELETE " + parameters
            }
        }
    }
}

enum RouteAction: String { case add, delete }
final class RouteService: Sendable {
    let runner: CommandRunning
    let authorize: @Sendable (String) throws -> CommandResult
    init(runner: CommandRunning, authorize: @escaping @Sendable (String) throws -> CommandResult) { self.runner = runner; self.authorize = authorize }
    func requireInactive(_ route: SavedRoute) async throws {
        let current = try await Task.detached(priority: .userInitiated) { [self] in
            try inspect(route.profile)
        }.value
        guard current.blockingEntries.isEmpty else {
            throw AppError("这条路线仍有网络规则。请先关闭并刷新状态，再修改或移除。")
        }
    }
    func inspect(_ p: Profile) throws -> Snapshot {
        _ = try p.validated()
        let table = try runner.run("/usr/sbin/netstat", ["-rn", "-f", "inet"], timeout: 10)
        guard table.status == 0, table.output.contains("Destination") else { throw AppError("无法读取路由表：\n" + table.output) }
        let result = try runner.run("/sbin/route", ["-n", "get", p.target.probeAddress], timeout: 10)
        return Snapshot(entries: RouteEntry.parse(table.output, destination: p.destination), selectedGateway: result.status == 0 ? Snapshot.value("gateway", in: result.output) : nil, selectedInterface: result.status == 0 ? Snapshot.value("interface", in: result.output) : nil, routeOutput: result.output)
    }
    static func command(_ action: RouteAction, _ p: Profile) throws -> String {
        _ = try p.validated()
        return "/sbin/route -n \(action.rawValue) \(p.target.isNetwork ? "-net" : "-host") \(p.target.canonical) \(p.gateway)"
    }
    func perform(_ action: RouteAction, _ p: Profile) throws -> (String, Snapshot) {
        let command = try Self.command(action, p)
        let before = try inspect(p)
        guard !before.blockingEntries.contains(where: { $0.isScoped }) else { throw AppError("这个目标存在绑定网卡的路由。请先在终端核对；软件不会修改它。") }
        if action == .add && before.isConfigured(p) { return ("已存在相同专用路线，无需重复添加。", before) }
        if action == .add && !before.blockingEntries.isEmpty { throw AppError("这个目标已经存在其他路线（可能是网卡直连或静态配置）。请先核对，软件不会覆盖它。") }
        if action == .delete && before.blockingEntries.isEmpty { return ("没有可取消的静态专用路线，未执行删除。", before) }
        if action == .delete && !before.isConfigured(p) { throw AppError("现有静态路由与填写的网关不一致，未执行删除。") }
        let result = try authorize(command)
        guard result.status == 0 else { throw AppError(result.output.isEmpty ? "命令没有成功执行。" : result.output) }
        let after = try inspect(p)
        guard action == .add ? after.isConfigured(p) : after.blockingEntries.isEmpty else {
            throw AppError("命令已返回，但重新读取路由表未确认预期结果。请点“刷新状态”核对。\n" + result.output)
        }
        return ((action == .add ? "已添加专用路线，并重新读取路由表确认。" : "已取消专用路线，并重新读取路由表确认。") + "\n" + result.output, after)
    }
}
struct HistoryItem: Codable, Equatable { let date: Date; let title: String; let success: Bool; let output: String }
struct StoredState: Codable { var profile = Profile(); var history: [HistoryItem] = [] }
final class Store {
    let url: URL
    init(directory: URL) { url = directory.appendingPathComponent("state.json") }
    func load() throws -> StoredState {
        guard FileManager.default.fileExists(atPath: url.path) else { return StoredState() }
        return try JSONDecoder().decode(StoredState.self, from: Data(contentsOf: url))
    }
    func save(_ state: StoredState) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(state)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let reread = try load()
        guard reread.profile == state.profile, reread.history.count == state.history.count else { throw AppError("保存后重新读取验证失败。") }
    }
}

struct SavedRoute: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var destination: String
    var gateway: String
    var profile: Profile { Profile(destination: destination, gateway: gateway, domain: "apple.com") }
}
struct RouteBook: Codable, Equatable {
    var schema = 2
    var routes: [SavedRoute] = []
    var domain = "apple.com"
    var history: [HistoryItem] = []
    func validating(_ route: SavedRoute) throws {
        guard !route.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, route.name.count <= 50 else { throw AppError("请给路线起一个 1–50 字的名字，方便下次找到它。") }
        _ = try route.profile.validated()
        guard !routes.contains(where: { $0.id != route.id && (try? IPv4Target($0.destination).canonical) == route.profile.target.canonical }) else { throw AppError("列表里已经有这个目标地址或网段。请编辑已有路线，避免两条路线互相冲突。") }
    }
}
final class BookStore {
    let url: URL
    init(directory: URL) { url = directory.appendingPathComponent("routes.json") }
    func load() throws -> RouteBook {
        if FileManager.default.fileExists(atPath: url.path) {
            let book = try JSONDecoder().decode(RouteBook.self, from: Data(contentsOf: url))
            guard book.schema == 2 else { throw AppError("配置版本无法识别，原文件未修改。") }
            guard Set(book.routes.map(\.id)).count == book.routes.count else { throw AppError("存在重复的路线标识，原文件未修改。") }
            for route in book.routes { try book.validating(route) }
            return book
        }
        let legacy = Store(directory: url.deletingLastPathComponent())
        if FileManager.default.fileExists(atPath: legacy.url.path) {
            let old = try legacy.load()
            let migrated = RouteBook(routes: [SavedRoute(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "原有路线", destination: old.profile.destination, gateway: old.profile.gateway)], domain: old.profile.domain, history: old.history)
            for route in migrated.routes { try migrated.validating(route) }
            return migrated
        }
        return RouteBook()
    }
    func save(_ book: RouteBook) throws {
        for route in book.routes { try book.validating(route) }
        guard validDomain(book.domain) else { throw AppError("请输入有效的查询域名，例如 apple.com。") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(book).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        guard try load() == book else { throw AppError("写入后重新读取不一致，请保留窗口并重试。") }
    }
}
