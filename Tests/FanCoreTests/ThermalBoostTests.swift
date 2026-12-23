import Darwin
import Foundation
import Testing
@testable import FanCore

struct ThermalBoostTests {
    @Test func disconnectDuringRestorationCannotHideFailure() throws {
        var sockets: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
        defer { close(sockets[0]); close(sockets[1]) }
        var noSigpipe: Int32 = 1
        try #require(setsockopt(sockets[1], SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe,
                               socklen_t(MemoryLayout<Int32>.size)) == 0)
        let app = SessionChannel(socket: sockets[0])
        let helper = SessionChannel(socket: sockets[1])
        do {
            try FanControl.serve(channel: helper, run: { _, _, _, _, _ in
                throw FanError("Unexpected manual operation")
            }, restore: {
                #expect(shutdown(sockets[0], SHUT_RDWR) == 0)
                throw FanError("恢复失败测试")
            }, interrupted: { false }, wait: {
                if case .message("ready") = app.read() { #expect(app.send("auto")) }
            })
            Issue.record("Late disconnection must not erase the restoration failure")
        } catch {
            #expect(error.localizedDescription == "恢复失败测试")
        }
    }

    @Test func confirmationReportsActualHandoverMinimums() throws {
        let hardware = TestHardware()
        hardware.speeds = [2000, 2100]
        var session = hardware.session
        session.pause = { _ in
            if hardware.targets == [0, 0] { hardware.speeds = [3200, 3400] }
        }
        var confirmed = false
        _ = try session.run(targets: [5100, 5100], minutes: 30, stateChanged: { state in
            #expect(state.minimumTargets == [3200, 3400])
            confirmed = true
        }) { confirmed }
        #expect(confirmed)
        #expect(try hardware.reading().isAutomatic)
    }

    @Test(arguments: [true, false])
    func disconnectOrSignalCannotHideFailedRestoration(disconnect: Bool) throws {
        let hardware = TestHardware()
        var sockets: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
        defer { close(sockets[0]); close(sockets[1]) }
        let app = SessionChannel(socket: sockets[0])
        let helper = SessionChannel(socket: sockets[1])
        var interrupted = false
        do {
            try FanControl.serve(channel: helper, run: { targets, minutes, next, report, stop in
                try hardware.session.run(targets: targets, minutes: minutes, nextPreset: next, stateChanged: { state in
                    try report(state)
                    hardware.failRestore = true
                    if disconnect { #expect(shutdown(sockets[0], SHUT_RDWR) == 0) }
                    else { interrupted = true }
                }, shouldStop: stop)
            }, restore: { Issue.record("Unexpected standalone restore") }, interrupted: { interrupted }, wait: {
                if case .message("ready") = app.read() { #expect(app.send("manual 30 2900 2900")) }
            })
            Issue.record("Restoration failure must reach the helper's caller")
        } catch {
            #expect(error.localizedDescription.contains("恢复系统自动未通过回读"))
        }
        #expect(try !hardware.reading().isAutomatic)
    }

    @Test(arguments: [85.0, 91.5])
    func hotStartUsesMaximumBeforePublishingSuccess(temperature: Double) throws {
        let hardware = TestHardware()
        hardware.temperature = temperature
        hardware.thermalPressure = 1
        var confirmed = false
        _ = try hardware.session.run(targets: [2900, 2900], minutes: 30, stateChanged: { state in
            #expect(state.thermalBoost)
            #expect(state.requestedTargets == [2900, 2900])
            #expect(state.appliedTargets == [5777, 5777])
            let reading = try hardware.reading()
            #expect(reading.matchesManual(state.appliedTargets))
            confirmed = true
        }) { confirmed }
        #expect(confirmed)
        #expect(hardware.writes.filter { $0.hasPrefix("target") } == ["target0=5777", "target1=5777"])
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func temperatureRiseDuringHandoverUsesMaximum() throws {
        let hardware = TestHardware()
        var session = hardware.session
        session.pause = { _ in hardware.temperature = 90 }
        var confirmed = false
        _ = try session.run(targets: [2900, 2900], minutes: 30, stateChanged: { state in
            #expect(state.thermalBoost)
            #expect(state.appliedTargets == [5777, 5777])
            confirmed = true
        }) { confirmed }
        #expect(confirmed)
        #expect(!hardware.writes.contains("target0=2900"))
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func switchWhileHotKeepsMaximumUntilCooledAndRemembersPreset() throws {
        let hardware = TestHardware()
        hardware.temperature = 84
        var states: [ManualControlState] = []
        var switched = false
        var warmSamples = 0
        var ended = false
        _ = try hardware.session.run(targets: [2900, 2900], minutes: 30, nextPreset: {
            if states.count == 2 && !switched {
                switched = true
                hardware.temperature = 83
                return .strong
            }
            if states.count == 3 {
                warmSamples += 1
                #expect(hardware.targets == [5777, 5777])
                hardware.temperature = warmSamples < 3 ? 81 : 80
            }
            return nil
        }, stateChanged: { state in
            let reading = try hardware.reading()
            #expect(reading.matchesManual(state.appliedTargets))
            states.append(state)
            if states.count == 1 { hardware.temperature = 85 }
            if states.count == 4 { ended = true }
            #expect(states.count <= 4)
        }) { ended || states.count > 4 }
        #expect(states.map(\.thermalBoost) == [false, true, true, false])
        #expect(states.map(\.requestedTargets) == [[2900, 2900], [2900, 2900], [5100, 5100], [5100, 5100]])
        #expect(states.map(\.appliedTargets) == [[2900, 2900], [5777, 5777], [5777, 5777], [5100, 5100]])
        #expect(warmSamples == 4) // Three warm cycles, then the first sample at 80°C.
        #expect(hardware.writes.filter { $0.hasPrefix("target") } == ["target0=2900", "target1=2900", "target0=5777", "target1=5777", "target0=5100", "target1=5100"])
        #expect(try hardware.reading().isAutomatic)
    }

    @Test(arguments: [2, 3, 99])
    func unsafeSystemThermalStateStopsBoostAndConfirmsAutomatic(pressure: Int) throws {
        let hardware = TestHardware()
        hardware.temperature = 91.5
        var confirmed = false
        do {
            _ = try hardware.session.run(targets: [2900, 2900], minutes: 30, stateChanged: { state in
                #expect(state.thermalBoost)
                confirmed = true
                hardware.thermalPressure = pressure
            }) { false }
            Issue.record("Expected thermal safety stop")
        } catch {
            #expect(error.localizedDescription.hasPrefix("已确认系统恢复自动。"))
            #expect(error.localizedDescription.contains("系统"))
        }
        #expect(confirmed)
        #expect(try hardware.reading().isAutomatic)
    }

    @Test(arguments: [nil, Double.nan, Double.infinity, 0.0, 121.0] as [Double?])
    func invalidTemperatureStopsBoost(temperature: Double?) throws {
        let hardware = TestHardware()
        hardware.temperature = 91.5
        do {
            _ = try hardware.session.run(targets: [2900, 2900], minutes: 30, stateChanged: { _ in
                hardware.temperature = temperature
            }) { false }
            Issue.record("Expected invalid temperature to stop control")
        } catch {
            #expect(error.localizedDescription.contains("温度读数不可用或无效"))
        }
        #expect(hardware.targets == [5777, 5777])
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func failedMaximumWriteRestoresBothFansWithoutPublishingBoost() throws {
        let hardware = TestHardware()
        var states: [ManualControlState] = []
        #expect(throws: (any Error).self) {
            _ = try hardware.session.run(targets: [2900, 2900], minutes: 30, stateChanged: { state in
                states.append(state)
                hardware.temperature = 90
                hardware.targetFailure = 1
            }) { false }
        }
        #expect(states.count == 1)
        #expect(states.first?.thermalBoost == false)
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func boostDoesNotResetExpiry() throws {
        let hardware = TestHardware()
        var session = hardware.session
        var time = ContinuousClock.now
        var firstConfirmation: ContinuousClock.Instant?
        var expiry: ContinuousClock.Instant?
        var states = 0
        session.now = { time }
        session.pause = { seconds in
            time = time.advanced(by: .seconds(seconds))
            if hardware.modes == [1, 1], states >= 2 {
                time = time.advanced(by: .seconds(1))
            }
            if states >= 2 && hardware.modes == [0, 0] && expiry == nil { expiry = time }
        }
        let result = try session.run(targets: [2900, 2900], minutes: 5, stateChanged: { _ in
            states += 1
            if states == 1 {
                firstConfirmation = time
                time = time.advanced(by: .seconds(298))
                hardware.temperature = 90
            }
        }) { false }
        #expect(states == 2)
        #expect(result.contains("调速到时"))
        let start = try #require(firstConfirmation)
        let end = try #require(expiry)
        #expect(start.duration(to: end) >= .seconds(300))
        #expect(start.duration(to: end) < .seconds(310))
        #expect(try hardware.reading().isAutomatic)
    }

    @Test func liveSocketConfirmsHotSwitchAndCoolingOnSameSession() throws {
        let hardware = TestHardware()
        hardware.temperature = 91.5
        var sockets: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
        defer { close(sockets[0]); close(sockets[1]) }
        let app = SessionChannel(socket: sockets[0])
        let helper = SessionChannel(socket: sockets[1])
        var states: [ManualControlState] = []
        var runs = 0
        var done = false
        func receiveState(_ message: String) throws {
            let state = try JSONDecoder().decode(ManualControlState.self, from: Data(message.dropFirst(6).utf8))
            states.append(state)
            let reading = try hardware.reading()
            #expect(reading.matchesManual(state.appliedTargets))
            switch states.count {
            case 1: #expect(app.send("preset 3"))
            case 2: hardware.temperature = 80
            case 3: #expect(app.send("stop"))
            default: Issue.record("Unexpected state")
            }
        }
        var control = hardware.session
        control.pause = { _ in
            if case .message(let message) = app.read() {
                #expect(message.hasPrefix("state "))
                do { try receiveState(message) }
                catch { Issue.record(error); _ = shutdown(sockets[0], SHUT_RDWR) }
            }
        }
        try FanControl.serve(channel: helper, run: { targets, minutes, next, report, stop in
            runs += 1
            return try control.run(targets: targets, minutes: minutes, nextPreset: next, stateChanged: report, shouldStop: stop)
        }, restore: { Issue.record("Unexpected standalone restore") }, interrupted: { done }, wait: {
            switch app.read() {
            case .message("ready"): #expect(app.send("manual 30 2900 2900"))
            case .message("done 已恢复系统自动"): done = true
            default:
                Issue.record("Unexpected message")
                done = true
            }
        })
        #expect(runs == 1)
        #expect(states.map(\.thermalBoost) == [true, true, false])
        #expect(states.map(\.requestedTargets) == [[2900, 2900], [5100, 5100], [5100, 5100]])
        #expect(states.map(\.appliedTargets) == [[5777, 5777], [5777, 5777], [5100, 5100]])
        #expect(try hardware.reading().isAutomatic)
    }
}
