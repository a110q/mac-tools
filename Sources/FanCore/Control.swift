import Foundation

public enum FanControl {
    public static let durations = [5, 15, 30]
    public static let boostTemperature = 85.0
    public static let boostReleaseTemperature = 80.0
    public static let handoverTimeoutSeconds = 30

    public static func run(targets: [Int], minutes: Int, nextPreset: () throws -> CoolingPreset?,
                           stateChanged: (ManualControlState) throws -> Void, shouldStop: () -> Bool) throws -> String {
        let hardware = try FanHardware()
        return try ControlSession(hardware: hardware).run(targets: targets, minutes: minutes,
                                                          nextPreset: nextPreset, stateChanged: stateChanged, shouldStop: shouldStop)
    }

    public static func restoreAutomatic() throws {
        let hardware = try FanHardware()
        let reading = try hardware.reading()
        guard reading.canControl else { throw FanError("此机型或风扇数据格式不支持手动控制") }
        try ControlSession(hardware: hardware).restore(indices: reading.fans.map(\.id))
    }
}

protocol ControlHardware {
    func reading() throws -> HardwareReading
    func mode(_ index: Int) throws -> Int
    func setMode(_ index: Int, _ value: UInt8) throws
    func setTarget(_ index: Int, _ rpm: Int) throws
    func testMode() throws -> UInt8?
    func setTestMode(_ value: UInt8) throws
}

extension FanHardware: ControlHardware {}

private struct HandoverTimeout: LocalizedError {
    let fan: Int
    let allFansStopped: Bool
    let diagnostics: String

    var errorDescription: String? {
        let condition = allFansStopped ? "两只风扇仍是 0 RPM。" : ""
        return "Mac 未交出风扇 \(fan) 的控制权。\(condition)\(diagnostics)"
    }
}

struct ControlSession {
    let hardware: any ControlHardware
    var now: () -> ContinuousClock.Instant = { .now }
    var pause: (TimeInterval) -> Void = Thread.sleep(forTimeInterval:)

    func run(targets: [Int], minutes: Int, nextPreset: () throws -> CoolingPreset? = { nil },
             stateChanged: (ManualControlState) throws -> Void = { _ in }, shouldStop: () -> Bool) throws -> String {
        let reading = try hardware.reading()
        let fans = reading.fans
        guard reading.canControl, targets.count == fans.count, FanControl.durations.contains(minutes) else {
            throw FanError("此机型、风扇数量或时长不支持手动控制")
        }
        guard reading.isAutomatic else { throw FanError("风扇已有其他控制状态，请先恢复系统自动") }
        try validate(targets: targets, fans: fans)
        var policy = ManualCoolingPolicy()
        try policy.update(reading)
        if shouldStop() { return "已取消调速" }

        let indices = fans.map(\.id)
        var touchedHardware = false
        let outcome = Result { () throws -> String in
            let handoverDeadline = now().advanced(by: .seconds(FanControl.handoverTimeoutSeconds))
            var handoverRequestedAt: ContinuousClock.Instant?
            var lastRejection: SMCFailure?
            func requestHandover() throws {
                touchedHardware = true
                try hardware.setTestMode(1)
                handoverRequestedAt = now()
            }

            // Retain each fan's pre-takeover speed as a floor for later preset switches.
            var takeoverFloors = fans.map { $0.rpm.rounded(.up) }
            for (offset, index) in indices.enumerated() {
                var modeRequested = false
                while true {
                    if shouldStop() { return "已停止调速" }
                    let latest = try hardware.reading()
                    try policy.update(latest)
                    guard latest.fans.map(\.id) == indices, latest.canControl else {
                        throw FanError("风扇配置发生变化")
                    }
                    let state = controlState(latest)
                    guard latest.testMode == reading.testMode || (handoverRequestedAt != nil && latest.testMode == 1) else {
                        throw FanError("等待接管时，系统诊断开关发生变化。\(state)")
                    }
                    guard latest.fans.prefix(offset).allSatisfy({ $0.rawMode == 1 }) else {
                        throw FanError("已接管的风扇退出手动模式。\(state)")
                    }
                    let pendingFans = latest.fans.dropFirst(offset)
                    let currentMode = latest.fans[offset].rawMode
                    guard pendingFans.dropFirst().allSatisfy({ $0.isInAutomaticMode }),
                          latest.fans[offset].isInAutomaticMode || (modeRequested && currentMode == 1) else {
                        throw FanError("待接管风扇的模式发生变化。\(state)")
                    }
                    for i in pendingFans.indices where i != offset || !modeRequested {
                        takeoverFloors[i] = max(takeoverFloors[i], pendingFans[i].rpm.rounded(.up))
                    }
                    try validate(targets: targets, fans: latest.fans, floors: takeoverFloors)
                    if modeRequested && currentMode == 1 { break }
                    guard now() < handoverDeadline else {
                        let detail = lastRejection.map { "。\($0.localizedDescription)" } ?? ""
                        throw HandoverTimeout(fan: index + 1,
                                              allFansStopped: latest.fans.count == 2 && latest.fans.allSatisfy { $0.rpm == 0 },
                                              diagnostics: state + detail)
                    }
                    if modeRequested {
                        pause(0.1)
                        continue
                    }
                    // Try manual mode directly first. Use Ftst only if the controller rejects that write.
                    // Keep sampling temperature and cancellation while waiting for the diagnostic flag to take effect.
                    if currentMode == 3, let handoverRequestedAt,
                       now() < handoverRequestedAt.advanced(by: .milliseconds(500)) {
                        pause(0.1)
                        continue
                    }
                    // Ftst can be enabled while the fan still reports system mode (3).
                    // Let the bounded write/retry path check whether the firmware accepts manual mode.
                    do {
                        touchedHardware = true
                        try hardware.setMode(index, 1)
                        modeRequested = true
                        lastRejection = nil
                    } catch let error as SMCFailure where error.rejectedWrite {
                        lastRejection = error
                        if handoverRequestedAt == nil && latest.testMode == 0 { try requestHandover() }
                        guard handoverRequestedAt != nil else { throw error }
                        pause(0.1)
                    }
                }
            }
            // The hottest reading can change during handover and while targets are being confirmed.
            guard var currentState = try applyAndConfirm(targets, indices: indices, floors: takeoverFloors,
                                                         policy: &policy, shouldStop: shouldStop) else {
                return "已恢复系统自动"
            }
            let deadline = now().advanced(by: .seconds(minutes * 60))
            try stateChanged(currentState)
            while !shouldStop() && now() < deadline {
                let sample = try hardware.reading()
                try policy.update(sample)
                guard sample.canControl, sample.fans.map(\.id) == indices,
                      sample.matchesManual(currentState.appliedTargets) else {
                    throw FanError("风扇没有回报请求的手动模式和目标转速")
                }
                var requestedTargets = currentState.requestedTargets
                let next = try nextPreset()
                if let preset = next {
                    guard let updatedTargets = preset.targets(for: sample.fans) else {
                        throw FanError("无法计算这台 Mac 的预设转速")
                    }
                    try validate(targets: updatedTargets, fans: sample.fans, floors: takeoverFloors)
                    requestedTargets = updatedTargets
                }
                let planned = try policy.state(requestedTargets: requestedTargets, fans: sample.fans, floors: takeoverFloors)
                if planned != currentState || next != nil {
                    guard let confirmed = try applyAndConfirm(requestedTargets, indices: indices, floors: takeoverFloors,
                                                               policy: &policy, previousTargets: currentState.appliedTargets,
                                                               shouldStop: shouldStop) else {
                        return "已恢复系统自动"
                    }
                    currentState = confirmed
                    try stateChanged(confirmed)
                }
                for _ in 0..<5 {
                    if shouldStop() { break }
                    pause(0.1)
                }
            }
            return shouldStop() ? "已恢复系统自动" : "调速到时，已恢复系统自动"
        }
        guard touchedHardware else { return try outcome.get() }
        do {
            try restore(indices: indices)
        } catch {
            let cause: String
            if case let .failure(operationError) = outcome { cause = "\(operationError.localizedDescription)。" }
            else { cause = "" }
            throw FanError("\(cause)恢复系统自动未通过回读。\(error.localizedDescription)")
        }
        if case let .failure(error) = outcome {
            throw FanError("已确认系统恢复自动。\(error.localizedDescription)")
        }
        return try outcome.get()
    }

    private func applyAndConfirm(_ requestedTargets: [Int], indices: [Int], floors: [Double],
                                 policy: inout ManualCoolingPolicy, previousTargets: [Int]? = nil,
                                 shouldStop: () -> Bool) throws -> ManualControlState? {
        var writtenTargets = previousTargets
        for attempt in 0...15 {
            if shouldStop() { return nil }
            let sample = try hardware.reading()
            try policy.update(sample)
            guard sample.canControl, sample.fans.map(\.id) == indices,
                  sample.fans.allSatisfy({ $0.rawMode == 1 }) else {
                throw FanError("确认目标转速时风扇退出手动模式。\(controlState(sample))")
            }
            try validate(targets: requestedTargets, fans: sample.fans, floors: floors)
            let planned = try policy.state(requestedTargets: requestedTargets, fans: sample.fans, floors: floors)
            try validate(targets: planned.appliedTargets, fans: sample.fans, floors: floors)
            if writtenTargets == planned.appliedTargets && sample.matchesManual(planned.appliedTargets) {
                return planned
            }
            if attempt == 15 {
                let observed = sample.fans.map { $0.target.map { String($0) } ?? "未知" }.joined(separator: " / ")
                let requested = planned.appliedTargets.map(String.init).joined(separator: " / ")
                throw FanError("目标转速回读不符（请求 \(requested)，回读 \(observed) RPM）。\(controlState(sample))")
            }
            if writtenTargets != planned.appliedTargets {
                for (index, rpm) in zip(indices, planned.appliedTargets) {
                    if shouldStop() { return nil }
                    try hardware.setTarget(index, rpm)
                }
                writtenTargets = planned.appliedTargets
            }
            pause(0.1)
        }
        preconditionFailure("Target confirmation loop exhausted")
    }

    private func validate(targets: [Int], fans: [FanReading], floors: [Double]? = nil) throws {
        let floors = floors ?? fans.map { $0.rpm.rounded(.up) }
        for (offset, fan) in fans.enumerated() {
            let target = targets[offset]
            guard let minimum = fan.minimum, let maximum = fan.maximum,
                  minimum <= target, target <= maximum, Double(target) >= floors[offset] else {
                throw FanError("风扇 \(fan.id + 1) 的目标转速须在允许范围内，且至少等于接管前的转速")
            }
        }
    }

    private func controlState(_ sample: HardwareReading) -> String {
        let modes = sample.fans.map { "风扇 \($0.id + 1) 模式 \($0.rawMode.map(String.init) ?? "未知")" }
        return (modes + ["Ftst \(sample.testMode.map(String.init) ?? "未知")"]).joined(separator: "，")
    }

    func restore(indices: [Int]) throws {
        guard !indices.isEmpty else { throw FanError("没有可恢复的风扇") }
        var stableSamples = 0
        var lastDetail = "风扇仍未回到系统自动状态"
        for _ in 0..<16 {
            var alreadyAutomatic = true
            var writeError: (any Error)?
            for index in indices {
                do {
                    let mode = try hardware.mode(index)
                    if mode != 0 && mode != 3 {
                        alreadyAutomatic = false
                        try hardware.setMode(index, 0)
                    }
                } catch { writeError = error }
            }
            do {
                if let mode = try hardware.testMode(), mode != 0 {
                    alreadyAutomatic = false
                    try hardware.setTestMode(0)
                }
            } catch { writeError = error }
            do {
                let sample = try hardware.reading()
                if sample.fans.map(\.id) == indices && sample.isAutomatic && writeError == nil {
                    stableSamples = alreadyAutomatic ? stableSamples + 1 : 1
                    if stableSamples >= 5 { return }
                    lastDetail = "系统自动状态尚未稳定。\(controlState(sample))"
                } else {
                    stableSamples = 0
                    lastDetail = "\(controlState(sample))。\(writeError?.localizedDescription ?? "风扇未稳定在系统自动状态")"
                }
            } catch {
                stableSamples = 0
                lastDetail = error.localizedDescription
            }
            pause(0.25)
        }
        throw FanError(lastDetail)
    }
}

extension HardwareReading {
    public var isAutomatic: Bool {
        !fans.isEmpty && (testMode == nil || testMode == 0) && fans.allSatisfy(\.isInAutomaticMode)
    }

    public var safeForManual: Bool {
        manualStopReason == nil
    }

    public func matchesManual(_ targets: [Int]) -> Bool {
        !fans.isEmpty && fans.count == targets.count && zip(fans, targets).allSatisfy { fan, target in
            fan.rawMode == 1 && fan.target.map { abs($0 - Double(target)) < 1 } == true
        }
    }
}

private extension FanReading {
    var isInAutomaticMode: Bool { rawMode == 0 || rawMode == 3 }
}
