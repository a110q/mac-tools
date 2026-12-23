import Darwin
import Foundation

public struct FanReading: Codable, Identifiable, Sendable {
    public let id: Int
    public let rpm: Double
    public let minimum: Int?
    public let maximum: Int?
    public let target: Double?
    public let rawMode: Int?

    public var modeName: String {
        switch rawMode {
        case 0, 3: "系统自动"
        case 1: "手动"
        case let mode?: "模式 \(mode)"
        case nil: "模式未知"
        }
    }
}

public struct HardwareReading: Codable, Sendable {
    public let model: String
    public let fans: [FanReading]
    public let cpuTemperature: Double?
    public let thermalPressure: Int
    public let testMode: Int?
    public let canControl: Bool

    public static func read() throws -> Self {
        let hardware = try FanHardware()
        return try hardware.reading()
    }
}

final class FanHardware {
    let smc: SMC
    let model = FanHardware.machineModel()
    static let supportedModel = "Mac16,7"

    init() throws { smc = try SMC() }
    deinit { smc.close() }

    func reading() throws -> HardwareReading {
        let fans = try (0..<count()).map(fan)
        let diagnostic = try smc.optional("Ftst")
        let diagnosticMode = try testMode().map(Int.init)
        let controlFormats = (try? fans.allSatisfy { try supportsControl($0.id) }) ?? false
        return HardwareReading(model: model, fans: fans, cpuTemperature: cpuTemperature(),
                               thermalPressure: ProcessInfo.processInfo.thermalState.rawValue,
                               testMode: diagnosticMode,
                               canControl: model == Self.supportedModel && !fans.isEmpty && controlFormats
                                   && (diagnostic == nil || (diagnostic?.writable == true && diagnosticMode != nil))
                                   && fans.allSatisfy { $0.minimum != nil && $0.maximum != nil })
    }

    func count() throws -> Int {
        let value = try smc.read("FNum").number()
        guard let count = Int(exactly: value), (0...10).contains(count) else {
            throw FanError("系统返回了无法识别的风扇数量")
        }
        return count
    }

    func fan(_ index: Int) throws -> FanReading {
        guard let rpm = try rpm("F\(index)Ac") else { throw FanError("风扇 \(index + 1) 的转速读数无效") }
        let minimum = (try? self.rpm("F\(index)Mn")).map { Int($0.rounded(.up)) }
        let maximum = (try? self.rpm("F\(index)Mx")).map { Int($0.rounded(.down)) }
        let target = try? self.rpm("F\(index)Tg")
        let mode = try? mode(index)
        return FanReading(id: index, rpm: rpm, minimum: minimum, maximum: maximum, target: target, rawMode: mode)
    }

    func modeKey(_ index: Int) throws -> (String, SMCValue) {
        let uppercase = "F\(index)Md"
        if let value = try smc.optional(uppercase) { return (uppercase, value) }
        let lowercase = "F\(index)md"
        return (lowercase, try smc.read(lowercase))
    }

    func mode(_ index: Int) throws -> Int {
        let (key, value) = try modeKey(index)
        guard let mode = Int(exactly: try value.number()) else { throw FanError("\(key) 的模式无效") }
        return mode
    }

    func setMode(_ index: Int, _ value: UInt8) throws {
        let (key, format) = try modeKey(index)
        try smc.write(key, bytes: [value], matching: format)
    }

    func setTarget(_ index: Int, _ rpm: Int) throws {
        let key = "F\(index)Tg"
        let format = try smc.read(key)
        let bytes: [UInt8]
        switch format.type {
        case "flt ":
            let bits = Float(rpm).bitPattern
            bytes = [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: bits >> $0) }
        case "fpe2":
            let bits = UInt16(rpm * 4)
            bytes = [UInt8(bits >> 8), UInt8(truncatingIfNeeded: bits)]
        default: throw FanError("无法写入 \(key) 的数据格式")
        }
        try smc.write(key, bytes: bytes, matching: format)
    }

    func testMode() throws -> UInt8? {
        guard let value = try smc.optional("Ftst") else { return nil }
        guard value.type == "ui8 ", value.bytes.count == 1 else { throw FanError("无法识别 Ftst 格式") }
        return value.bytes[0]
    }

    func setTestMode(_ value: UInt8) throws {
        let format = try smc.read("Ftst")
        try smc.write("Ftst", bytes: [value], matching: format)
    }

    func cpuTemperature() -> Double? {
        guard model == Self.supportedModel else { return nil }
        let keys = ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0V", "Tp0Y", "Tp0b", "Tp0e",
                    "Te05", "Te09", "Te0H", "Te0S"]
        return keys.compactMap { key in
            guard let value = try? smc.read(key).number(), (10...120).contains(value) else { return nil }
            return value
        }.max()
    }

    private func supportsControl(_ index: Int) throws -> Bool {
        let (_, mode) = try modeKey(index)
        let target = try smc.read("F\(index)Tg")
        return mode.writable && mode.type == "ui8 " && mode.raw.size == 1 && target.writable
            && ((target.type == "flt " && target.raw.size == 4) || (target.type == "fpe2" && target.raw.size == 2))
    }

    private func rpm(_ key: String) throws -> Double? {
        let value = try smc.read(key).number()
        return (0...16_383).contains(value) ? value : nil
    }

    private static func machineModel() -> String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 else { return "未知机型" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "未知机型" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}
