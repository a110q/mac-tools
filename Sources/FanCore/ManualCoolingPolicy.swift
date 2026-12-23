import Foundation

/// Sent only after both fans report the applied targets.
public struct ManualControlState: Codable, Equatable, Sendable {
    public let requestedTargets: [Int]
    public let appliedTargets: [Int]
    public let minimumTargets: [Int]
    public let thermalBoost: Bool
}

struct ManualCoolingPolicy {
    private(set) var thermalBoost = false

    mutating func update(_ reading: HardwareReading) throws {
        if let reason = reading.manualStopReason { throw FanError(reason) }
        guard let temperature = reading.cpuTemperature else { throw FanError("CPU 温度读数不可用") }
        if temperature >= FanControl.boostTemperature {
            thermalBoost = true
        } else if temperature <= FanControl.boostReleaseTemperature {
            thermalBoost = false
        }
    }

    func state(requestedTargets: [Int], fans: [FanReading], floors: [Double]) throws -> ManualControlState {
        let targets: [Int]
        if thermalBoost {
            targets = try fans.map { fan in
                guard let minimum = fan.minimum, let maximum = fan.maximum, minimum > 0, maximum >= minimum else {
                    throw FanError("无法读取风扇最高转速，已停止调速")
                }
                return maximum
            }
        } else {
            targets = requestedTargets
        }
        let minimumTargets = zip(fans, floors).map { max($0.minimum ?? 0, Int($1.rounded(.up))) }
        return ManualControlState(requestedTargets: requestedTargets, appliedTargets: targets,
                                  minimumTargets: minimumTargets, thermalBoost: thermalBoost)
    }
}

extension HardwareReading {
    public var manualStopReason: String? {
        guard let cpuTemperature, cpuTemperature.isFinite, (10...120).contains(cpuTemperature) else {
            return "CPU 温度读数不可用或无效，已停止调速"
        }
        switch thermalPressure {
        case ProcessInfo.ThermalState.nominal.rawValue, ProcessInfo.ThermalState.fair.rawValue:
            return nil
        case ProcessInfo.ThermalState.serious.rawValue:
            return "macOS 报告系统热状态偏高，已停止调速"
        case ProcessInfo.ThermalState.critical.rawValue:
            return "macOS 报告系统过热，已停止调速"
        default:
            return "无法识别系统热状态，已停止调速"
        }
    }
}
