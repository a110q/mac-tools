import Darwin
import Foundation
import Testing
@testable import FanCore

struct ControlTests {
    @Test func testRequestBelowCurrentSpeedDoesNotWrite() {
        let hardware = TestHardware()
        hardware.speeds[0] = 3200
        #expect(throws: (any Error).self) { _ = try hardware.session.run(targets: [2500, 2800], minutes: 5) { false } }
        #expect(hardware.writes.isEmpty)
    }

    @Test func testMissingTemperatureDoesNotWrite() {
        let hardware = TestHardware()
        hardware.temperature = nil
        #expect(throws: (any Error).self) { _ = try hardware.session.run(targets: [2500, 2800], minutes: 5) { false } }
        #expect(hardware.writes.isEmpty)
    }

    @Test func testDirectManualModeDoesNotEnableDiagnosticFlag() throws {
        let hardware = TestHardware()
        hardware.allowsDirectFromSystemMode = true
        _ = try hardware.session.run(targets: [2900, 2900], minutes: 30) { hardware.targets == [2900, 2900] }
        #expect(hardware.writes == ["mode0=1", "mode1=1", "target0=2900", "target1=2900", "mode0=0", "mode1=0"])
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func testAutomaticModeZeroCanStillRequireFirmwareHandover() throws {
        let hardware = TestHardware()
        hardware.modes = [0, 0]
        hardware.modeWriteNeedsTestMode = true
        hardware.modeWriteRejectionsAfterTestMode = 2
        let message = try hardware.session.run(targets: [2500, 2800], minutes: 5) { hardware.targets[1] == 2800 }
        #expect(message == "已恢复系统自动")
        #expect(hardware.writes == ["mode0=1", "test=1", "mode0=1", "mode0=1", "mode0=1",
                                    "mode1=1", "target0=2500", "target1=2800", "mode0=0", "mode1=0", "test=0"])
        #expect(try hardware.reading().isAutomatic)
    }

    @Test(arguments: [2, 130]) func testLightPresetTakesOverBothFansWhenDiagnosticLeavesModeThreeUnchanged(
        modeWriteRejections: Int
    ) throws {
        let hardware = TestHardware()
        hardware.diagnosticLeavesFanModesUnchanged = true
        hardware.modeWriteNeedsTestMode = true
        hardware.modeWriteRejectionsAfterTestMode = modeWriteRejections
        let start = ContinuousClock.now
        var time = start
        var session = hardware.session
        session.now = { time }
        session.pause = { _ in
            if time < start.advanced(by: .milliseconds(500)) {
                #expect(hardware.writes == ["mode0=1", "test=1"])
            }
            time = time.advanced(by: .milliseconds(100))
        }
        var observedManual = false
        let result = try session.run(targets: [2900, 2900], minutes: 30, nextPreset: {
            observedManual = try hardware.reading().matchesManual([2900, 2900])
            return nil
        }) { observedManual }
        #expect(result == "已恢复系统自动")
        #expect(observedManual)
        let firstFanWrites = Array(repeating: "mode0=1", count: modeWriteRejections + 1)
        #expect(hardware.writes == ["mode0=1", "test=1"] + firstFanWrites + ["mode1=1", "target0=2900", "target1=2900",
                                                                "mode0=0", "mode1=0", "test=0"])
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func testLightPresetAppliesToBothFansAfterHandoverFlagClears() throws {
        let hardware = TestHardware()
        hardware.clearsTestModeAfterFirstFan = true
        let result = try hardware.session.run(targets: [2900, 2900], minutes: 5) {
            hardware.targets == [2900, 2900]
        }
        #expect(result == "已恢复系统自动")
        #expect(hardware.writes == ["mode0=1", "test=1", "mode0=1", "mode1=1", "target0=2900", "target1=2900",
                                    "mode0=0", "mode1=0"])
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func testSecondFanModeWriteFailureLeavesBothTargetsUntouched() throws {
        let hardware = TestHardware()
        hardware.modeFailure = 1
        #expect(throws: FanError.self) {
            _ = try hardware.session.run(targets: [2900, 2900], minutes: 5) { false }
        }
        #expect(hardware.targets == [0, 0])
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func testRestoreRetriesWhenFanReturnsToManualAfterFirstAutomaticRead() throws {
        let hardware = TestHardware()
        hardware.modes = [1, 0]
        var session = hardware.session
        session.pause = { _ in
            if hardware.writes == ["mode0=0"] { hardware.modes[0] = 1 }
        }
        try session.restore(indices: [0, 1])
        #expect(hardware.writes == ["mode0=0", "mode0=0"])
        #expect(try hardware.reading().isAutomatic)
    }

    @Test(arguments: [0, 3]) func testPersistentModeRejectionRestoresAfterHandoverDeadline(startingMode: Int) throws {
        let hardware = TestHardware()
        hardware.modes = [startingMode, startingMode]
        hardware.diagnosticLeavesFanModesUnchanged = true
        hardware.modeWriteNeedsTestMode = true
        hardware.modeWriteRejectionsAfterTestMode = 100
        var time = ContinuousClock.now
        var session = hardware.session
        session.now = { time }
        session.pause = { _ in time = time.advanced(by: .seconds(15)) }
        do {
            _ = try session.run(targets: [2500, 2800], minutes: 5) { false }
            Issue.record("Expected firmware handover timeout")
        } catch {
            #expect(error.localizedDescription.hasPrefix("已确认系统恢复自动。"))
            #expect(error.localizedDescription.contains("未交出风扇 1 的控制权"))
            #expect(error.localizedDescription.contains("两只风扇仍是 0 RPM"))
            #expect(error.localizedDescription.contains("SMC 0x82"))
        }
        #expect(hardware.writes == ["mode0=1", "test=1", "mode0=1", "test=0"])
        #expect(hardware.targets == [0, 0])
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func testSeriousThermalStateDuringHandoverStopsBeforeWritingTargets() throws {
        let hardware = TestHardware()
        hardware.modes = [0, 0]
        hardware.modeWriteNeedsTestMode = true
        var session = hardware.session
        session.pause = { _ in hardware.thermalPressure = 2 }
        do {
            _ = try session.run(targets: [2500, 2800], minutes: 5) { false }
            Issue.record("Expected system thermal protection")
        } catch {
            #expect(error.localizedDescription.contains("系统热状态偏高"))
            #expect(error.localizedDescription.contains("已确认系统恢复自动"))
        }
        #expect(hardware.writes == ["mode0=1", "test=1", "test=0"])
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func testExistingManualModeIsNotReplaced() {
        let hardware = TestHardware()
        hardware.modes = [1, 1]
        #expect(throws: (any Error).self) { _ = try hardware.session.run(targets: [2500, 2800], minutes: 5) { false } }
        #expect(hardware.writes.isEmpty)
    }

    @Test func testStoppingRestoresBothFansAndClearsDiagnosticState() throws {
        let hardware = TestHardware()
        _ = try hardware.session.run(targets: [2500, 2800], minutes: 5) { hardware.targets[1] == 2800 }
        #expect(hardware.writes == ["mode0=1", "test=1", "mode0=1", "mode1=1", "target0=2500", "target1=2800",
                                         "mode0=0", "mode1=0", "test=0"])
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func testSecondFanWriteFailureRollsBackBothFans() {
        let hardware = TestHardware()
        hardware.targetFailure = 1
        #expect(throws: (any Error).self) { _ = try hardware.session.run(targets: [2500, 2800], minutes: 5) { false } }
        #expect(hardware.targets[0] == 2500)
        #expect((try? hardware.reading().isAutomatic) == true)
        #expect(Array(hardware.writes.suffix(3)) == ["mode0=0", "mode1=0", "test=0"])
    }

    @Test func testAcceptedTargetsMayAppearOnLaterRead() throws {
        let hardware = TestHardware()
        hardware.delaysTargetReadback = true
        var session = hardware.session
        session.pause = { _ in hardware.publishPendingTargets() }
        let result = try session.run(targets: [2900, 2900], minutes: 5, nextPreset: { .enhanced }) {
            hardware.targets == [4000, 4000]
        }
        #expect(result == "已恢复系统自动")
        #expect(hardware.targets == [4000, 4000])
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func testFirmwareTargetMismatchRestoresAutomatic() {
        let hardware = TestHardware()
        hardware.ignoreTarget = 1
        #expect(throws: (any Error).self) { _ = try hardware.session.run(targets: [2500, 2800], minutes: 5) { false } }
        #expect((try? hardware.reading().isAutomatic) == true)
    }

    @Test func testTemperatureRiseDuringConfirmationBoostsWithoutEndingSession() throws {
        let hardware = TestHardware()
        hardware.overheatInManual = true
        var states: [ManualControlState] = []
        let message = try hardware.session.run(targets: [2500, 2800], minutes: 30, stateChanged: { states.append($0) }) {
            !states.isEmpty
        }
        #expect(states.count == 1)
        #expect(states.first?.thermalBoost == true)
        #expect(states.first?.appliedTargets == [5777, 5777])
        #expect(states.first?.requestedTargets == [2500, 2800])
        #expect(message == "已恢复系统自动")
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func testExpiryRestoresAutomatic() throws {
        let hardware = TestHardware()
        var next = ContinuousClock.now
        var session = hardware.session
        session.now = { next }
        session.pause = { interval in
            // Advance past the session expiry only once the requested targets are active.
            next = next.advanced(by: hardware.targets == [2500, 2800] ? .seconds(400) : .seconds(interval))
        }
        let message = try session.run(targets: [2500, 2800], minutes: 5) { false }
        #expect(message.contains("调速到时"))
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func testPresetsUseEachFansFirmwareRange() throws {
        let fans = try TestHardware().reading().fans
        let other = FanReading(id: 1, rpm: 0, minimum: 1000, maximum: 5000, target: 0, rawMode: 3)
        #expect(CoolingPreset.light.targets(for: [fans[0], other]) == [2900, 2400])
        #expect(CoolingPreset.enhanced.targets(for: fans) == [4000, 4000])
        #expect(CoolingPreset.strong.targets(for: fans) == [5100, 5100])
    }

    @Test func testLiveSocketReusesAuthorizationAfterAutomaticAndRejectedRequest() throws {
        let hardware = TestHardware()
        hardware.speeds = [2000, 2200]
        var sockets: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
        let (client, helper) = (sockets[0], sockets[1])
        defer { close(client); close(helper) }
        let app = SessionChannel(socket: client)
        let service = SessionChannel(socket: helper)

        var control = hardware.session
        var time = ContinuousClock.now
        var runNumber = 0
        var gotReady = false
        var confirmedAutomatic = false
        var gotRejection = false
        var switchedDown = false
        var disconnected = false
        control.now = { time }
        control.pause = { interval in
            time = time.advanced(by: .seconds(interval))
            guard hardware.modes == [1, 1] else { return }
            if runNumber == 1, hardware.targets == [5100, 5100], !switchedDown {
                hardware.speeds = [5100, 5100]
                #expect(app.send("preset 1"))
                switchedDown = true
            } else if runNumber == 1, hardware.targets == [2900, 2900] {
                #expect(app.send("stop"))
            } else if runNumber == 3, hardware.targets == [4000, 4000], !disconnected {
                #expect(shutdown(client, SHUT_RDWR) == 0)
                disconnected = true
            }
        }
        try FanControl.serve(channel: service, run: { targets, minutes, nextPreset, stateChanged, shouldStop in
            runNumber += 1
            if runNumber == 1 { #expect(app.send("preset 3")) }
            return try control.run(targets: targets, minutes: minutes, nextPreset: nextPreset, stateChanged: stateChanged, shouldStop: shouldStop)
        }, restore: {
            Issue.record("Stop should restore inside the active run")
        }, interrupted: { false }, wait: {
            switch app.read() {
            case .message("ready") where !gotReady:
                gotReady = true
                #expect(app.send("manual 5 4000 4000"))
            case .message(let message) where message.hasPrefix("state "):
                let state = try? JSONDecoder().decode(ManualControlState.self, from: Data(message.dropFirst(6).utf8))
                #expect(state != nil)
            case .message("done 已恢复系统自动") where !confirmedAutomatic:
                #expect((try? hardware.reading().isAutomatic) == true)
                confirmedAutomatic = true
                // The previous high speed is still being reported, so this request must fail safely.
                #expect(app.send("manual 5 4000 4000"))
            case .message(let message) where message.hasPrefix("error ") && confirmedAutomatic && !gotRejection:
                #expect((try? hardware.reading().isAutomatic) == true)
                gotRejection = true
                hardware.speeds = [2000, 2200]
                #expect(app.send("manual 5 4000 4000"))
            default:
                Issue.record("Unexpected reply from the helper")
                _ = shutdown(client, SHUT_RDWR)
            }
        })
        #expect(gotReady && switchedDown && confirmedAutomatic && gotRejection && disconnected)
        #expect(runNumber == 3)
        #expect(hardware.writes == ["mode0=1", "test=1", "mode0=1", "mode1=1", "target0=4000", "target1=4000",
                                    "target0=5100", "target1=5100", "target0=2900", "target1=2900",
                                    "mode0=0", "mode1=0", "test=0",
                                    "mode0=1", "mode1=1", "target0=4000", "target1=4000",
                                    "mode0=0", "mode1=0"])
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func testSwitchCannotGoBelowTakeoverSpeed() throws {
        let hardware = TestHardware()
        hardware.speeds = [3000, 3200]
        #expect(throws: (any Error).self) {
            _ = try hardware.session.run(targets: [5100, 5100], minutes: 5, nextPreset: { .light }) { false }
        }
        #expect(hardware.targets == [5100, 5100])
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func testPartialSwitchFailureRestoresBothFans() throws {
        let hardware = TestHardware()
        #expect(throws: (any Error).self) {
            _ = try hardware.session.run(targets: [2900, 2900], minutes: 5, nextPreset: {
                hardware.targetFailure = 1
                return .strong
            }) { false }
        }
        #expect(hardware.targets == [5100, 2900])
        #expect(Array(hardware.writes.suffix(3)) == ["mode0=0", "mode1=0", "test=0"])
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func testSwitchDoesNotResetExpiry() throws {
        let hardware = TestHardware()
        var session = hardware.session
        var time = ContinuousClock.now
        session.now = { time }
        session.pause = { _ in time = time.advanced(by: .seconds(2)) }
        var switches = 0
        let result = try session.run(targets: [2900, 2900], minutes: 5, nextPreset: {
            switches += 1
            time = time.advanced(by: .seconds(299))
            return .strong
        }) { false }
        #expect(switches == 1)
        #expect(hardware.targets == [5100, 5100])
        #expect(result.contains("调速到时"))
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func testFailedRestoreIsNotReportedAsSuccess() {
        let hardware = TestHardware()
        hardware.failRestore = true
        do {
            _ = try hardware.session.run(targets: [2500, 2800], minutes: 5) { hardware.targets[1] == 2800 }
            Issue.record("Firmware did not return to automatic mode")
        } catch {
            #expect(error.localizedDescription.contains("恢复系统自动未通过回读"))
        }
    }
}

final class TestHardware: ControlHardware {
    var temperature: Double? = 55
    var thermalPressure = 0
    var speeds: [Double] = [0, 0]
    var modes = [3, 3]
    var targets = [0, 0]
    var diagnostic: UInt8 = 0
    var diagnosticLeavesFanModesUnchanged = false
    var modeWriteNeedsTestMode = false
    var allowsDirectFromSystemMode = false
    var modeWriteRejectionsAfterTestMode = 0
    var clearsTestModeAfterFirstFan = false
    var modeFailure: Int?
    var targetFailure: Int?
    var ignoreTarget: Int?
    var delaysTargetReadback = false
    var pendingTargets: [Int: Int] = [:]
    var overheatInManual = false
    var failRestore = false
    var writes: [String] = []

    var session: ControlSession { ControlSession(hardware: self, pause: { _ in }) }

    func reading() throws -> HardwareReading {
        let fans = modes.indices.map { FanReading(id: $0, rpm: speeds[$0], minimum: 1350, maximum: 5777,
                                                  target: Double(targets[$0]), rawMode: modes[$0]) }
        return HardwareReading(model: "Mac16,7", fans: fans,
                               cpuTemperature: overheatInManual && targets.allSatisfy { $0 > 0 } ? 90 : temperature,
                               thermalPressure: thermalPressure, testMode: Int(diagnostic), canControl: true)
    }

    func mode(_ index: Int) throws -> Int { modes[index] }

    func setMode(_ index: Int, _ value: UInt8) throws {
        writes.append("mode\(index)=\(value)")
        if value == 1 && index == modeFailure { throw FanError("手动模式写入失败") }
        if value == 0 && failRestore { throw FanError("恢复失败") }
        if value == 1 && (modeWriteNeedsTestMode || (modes[index] == 3 && !allowsDirectFromSystemMode)) {
            if diagnostic == 0 {
                throw SMCFailure(key: "F\(index)Md", transport: 0, firmware: 0x82, isWrite: true)
            }
            if modeWriteRejectionsAfterTestMode > 0 {
                modeWriteRejectionsAfterTestMode -= 1
                throw SMCFailure(key: "F\(index)Md", transport: 0, firmware: 0x82, isWrite: true)
            }
        }
        modes[index] = Int(value)
        if value == 1 && index == 0 && clearsTestModeAfterFirstFan { diagnostic = 0 }
    }

    func setTarget(_ index: Int, _ rpm: Int) throws {
        writes.append("target\(index)=\(rpm)")
        if index == targetFailure { throw FanError("SMC 写入失败") }
        if index == ignoreTarget { return }
        if delaysTargetReadback { pendingTargets[index] = rpm }
        else { targets[index] = rpm }
    }

    func publishPendingTargets() {
        for (index, rpm) in pendingTargets { targets[index] = rpm }
        pendingTargets.removeAll()
    }

    func testMode() throws -> UInt8? { diagnostic }

    func setTestMode(_ value: UInt8) throws {
        writes.append("test=\(value)")
        diagnostic = value
        if value == 1 && !diagnosticLeavesFanModesUnchanged { modes = [0, 0] }
    }
}
