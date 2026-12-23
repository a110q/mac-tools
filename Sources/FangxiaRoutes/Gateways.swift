import Foundation

struct GatewayLink: Equatable {
    let interface: String
    let name: String
    let service: String
}
struct GatewayOption: Equatable {
    let address: String
    var links: [GatewayLink]
    var isSystemDefault: Bool
    var title: String {
        let names = links.map { $0.name + "（" + $0.interface + "）" }.joined(separator: " / ")
        return names + " · " + address + (isSystemDefault ? " · 系统默认" : "")
    }
    var detail: String {
        let sources = links.map { $0.service + " / " + $0.interface }.joined(separator: "、")
        return "来自 \(sources)。保存的是网关地址，实际出口由 macOS 路由决定。" + (links.count > 1 ? "多个接口使用同一地址，已合并为一项。" : "")
    }
}
struct GatewayReport {
    let options: [GatewayOption]
    let note: String
}
final class GatewayDiscovery {
    let runner: CommandRunning
    init(runner: CommandRunning) { self.runner = runner }
    func discover() throws -> GatewayReport {
        let table = try runner.run("/usr/sbin/netstat", ["-rn", "-f", "inet"], timeout: 10)
        guard table.status == 0, table.output.contains("Destination") else { throw AppError("网关读取失败，请重新检测，或选择手动填写。") }
        let services = try? runner.run("/usr/sbin/networksetup", ["-listnetworkserviceorder"], timeout: 10)
        let selected = try? runner.run("/sbin/route", ["-n", "get", "default"], timeout: 10)
        let options = Self.parse(table: table.output, services: services?.status == 0 ? services!.output : "", selected: selected?.status == 0 ? selected!.output : "")
        let note = options.isEmpty ? "没有检测到可用的 IPv4 网关。连接网线或 Wi-Fi 后重新检测，也可以手动填写。" : "检测到 \(options.count) 个网关地址。只列出当前系统路由中的 IPv4 网关；连接变化后请重新检测。"
        return GatewayReport(options: options, note: note + (services?.status == 0 ? "" : "接口名称暂时无法读取，已显示接口编号。"))
    }
    static func interfaceLabels(_ text: String) -> [String: GatewayLink] {
        var labels: [String: GatewayLink] = [:]
        var service = ""
        for line in text.components(separatedBy: .newlines) {
            if line.hasPrefix("("), let end = line.firstIndex(of: ")"), Int(line[line.index(after: line.startIndex)..<end]) != nil {
                service = line[line.index(after: end)...].trimmingCharacters(in: .whitespaces)
            } else if let range = line.range(of: "Device: "), let hardwareRange = line.range(of: "Hardware Port: "), let comma = line[hardwareRange.upperBound...].firstIndex(of: ",") {
                let device = line[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: ") \t\r"))
                let hardware = String(line[hardwareRange.upperBound..<comma])
                let lower = hardware.lowercased()
                let name = lower.contains("wi-fi") || lower.contains("airport") ? "Wi-Fi" : (lower.contains("ethernet") || lower.contains("lan") || hardware.contains("以太网") ? "网线" : (service.isEmpty ? hardware : service))
                labels[device] = GatewayLink(interface: device, name: name, service: service.isEmpty ? hardware : service)
            }
        }
        return labels
    }
    static func parse(table: String, services: String, selected: String) -> [GatewayOption] {
        let labels = interfaceLabels(services)
        let defaultIP = Snapshot.value("gateway", in: selected)
        let defaultInterface = Snapshot.value("interface", in: selected)
        var options: [GatewayOption] = []
        for line in table.components(separatedBy: .newlines) {
            let fields = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard fields.count >= 4, fields[0] == "default", validIPv4(fields[1]), fields[2].contains("G"), fields[2].contains("U"), !fields[2].contains("R"), !fields[2].contains("B") else { continue }
            let link = labels[fields[3]] ?? GatewayLink(interface: fields[3], name: "网络接口", service: fields[3])
            let isDefault = defaultIP == fields[1] && defaultInterface == fields[3]
            if let index = options.firstIndex(where: { $0.address == fields[1] }) {
                if !options[index].links.contains(link) { options[index].links.append(link) }
                options[index].isSystemDefault = options[index].isSystemDefault || isDefault
            } else { options.append(GatewayOption(address: fields[1], links: [link], isSystemDefault: isDefault)) }
        }
        return options.sorted { a, b in a.isSystemDefault == b.isSystemDefault ? a.address.localizedStandardCompare(b.address) == .orderedAscending : a.isSystemDefault }
    }
}
