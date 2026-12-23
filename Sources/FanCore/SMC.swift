import CSMC
import Foundation
import IOKit

public struct FanError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

struct SMCFailure: Error, LocalizedError {
    let key: String
    let transport: Int32
    let firmware: UInt8
    var isWrite = false
    var rejectedWrite: Bool { isWrite && transport == 0 && firmware == 0x82 }
    var missing: Bool { (transport == 0 && firmware == 0x84) || transport == kIOReturnNotFound }
    var errorDescription: String? {
        "\(key) 操作失败（IOKit 0x\(String(UInt32(bitPattern: transport), radix: 16))，SMC 0x\(String(firmware, radix: 16))）"
    }
}

struct SMCValue {
    var raw: FanSMCValue

    var type: String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: raw.type >> $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    var bytes: [UInt8] { withUnsafeBytes(of: raw.bytes) { Array($0.prefix(Int(raw.size))) } }
    var writable: Bool { raw.attributes & 0x40 != 0 }

    func number() throws -> Double {
        let bytes = bytes
        switch (type, bytes.count) {
        case ("ui8 ", 1): return Double(bytes[0])
        case ("ui16", 2): return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        case ("flt ", 4):
            let bits = bytes.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << ($1.offset * 8) }
            return Double(Float(bitPattern: bits))
        case ("fpe2", 2): return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        case ("sp78", 2): return Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256
        default: throw FanError("无法识别 SMC 数据格式（\(type)，\(bytes.count) 字节）")
        }
    }
}

struct SMC {
    private let connection: io_connect_t

    init() throws {
        connection = fan_smc_open()
        guard connection != 0 else { throw FanError("无法连接 AppleSMC") }
    }

    func close() { IOServiceClose(connection) }

    func read(_ key: String) throws -> SMCValue {
        var value = FanSMCValue()
        var result: UInt8 = 0
        let status = fan_smc_read(connection, Self.code(key), &value, &result)
        guard status == 0, result == 0 else { throw SMCFailure(key: key, transport: status, firmware: result) }
        return SMCValue(raw: value)
    }

    func optional(_ key: String) throws -> SMCValue? {
        do { return try read(key) }
        catch let error as SMCFailure where error.missing { return nil }
    }

    func write(_ key: String, bytes: [UInt8], matching format: SMCValue) throws {
        guard format.writable, bytes.count == format.raw.size else { throw FanError("\(key) 不支持写入此数据格式") }
        var value = format.raw
        withUnsafeMutableBytes(of: &value.bytes) { buffer in
            for (index, byte) in bytes.enumerated() { buffer[index] = byte }
        }
        var result: UInt8 = 0
        let status = fan_smc_write(connection, Self.code(key), value, &result)
        guard status == 0, result == 0 else {
            throw SMCFailure(key: key, transport: status, firmware: result, isWrite: true)
        }
    }

    private static func code(_ key: String) -> UInt32 {
        precondition(key.utf8.count == 4)
        return key.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }
}
