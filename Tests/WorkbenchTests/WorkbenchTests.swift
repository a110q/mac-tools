import Foundation
import Testing
@testable import FanCore
@testable import FanWorkbench

@MainActor
final class TestSession: CoolingSession {
    var ready: (@MainActor () -> Void)?
    var state: (@MainActor (ManualControlState) -> Void)?
    var finished: (@MainActor (Result<String, FanError>) -> Void)?
    var completed: (@MainActor (Result<String, FanError>) -> Void)?
    var messages: [String] = []
    var stopped = false
    var connected = true

    func start(ready: @escaping @MainActor () -> Void,
               stateChanged: @escaping @MainActor (ManualControlState) -> Void,
               finished: @escaping @MainActor (Result<String, FanError>) -> Void,
               completed: @escaping @MainActor (Result<String, FanError>) -> Void) throws {
        self.ready = ready
        self.state = stateChanged
        self.finished = finished
        self.completed = completed
    }

    func send(_ message: String) -> Bool {
        messages.append(message)
        return connected
    }

    func stop() { stopped = true }

    func confirm(_ requested: [Int], applied: [Int]? = nil, hot: Bool = false, floor: Int = 1350) {
        state?(ManualControlState(requestedTargets: requested, appliedTargets: applied ?? requested,
                                  minimumTargets: [floor, floor], thermalBoost: hot))
    }
}

func sample(_ rpm: [Double] = [1400, 1500], temperature: Double? = 65, pressure: Int = 0,
            mode: Int? = 0, writable: Bool = true) -> HardwareReading {
    let fans = rpm.enumerated().map { index, speed in
        FanReading(id: index, rpm: speed, minimum: 1350, maximum: 5777, target: mode == 1 ? speed : nil, rawMode: mode)
    }
    return HardwareReading(model: "Mac16,7", fans: fans, cpuTemperature: temperature,
                           thermalPressure: pressure, testMode: 0, canControl: writable && !rpm.isEmpty)
}

@MainActor
struct WorkbenchTests {
    @Test func chartDoesNotExaggerateNoise() {
        #expect(SpeedChart.bounds([1350, 1460]) == 1000...2000)
        #expect(SpeedChart.bounds([0, 0]) == 0...1000)
        #expect(SpeedChart.bounds([0, 5777]).contains(5777))
    }

    @Test func waitsForBothFansAndRejectsOldSwitchReply() throws {
        let session = TestSession()
        let model = WorkbenchModel { session }
        model.receive(sample())
        #expect(model.selectedMode == 0)
        model.duration = 15
        model.select(.light)
        #expect(model.phase == .authorizing && model.selectedMode == -1)
        #expect(session.messages.isEmpty)
        session.ready?()
        #expect(session.messages == ["manual 15 2900 2900"])
        session.confirm([2900, 2900], applied: [2900])
        #expect(model.phase == .applying && model.deadline == nil)
        session.confirm([2900, 2900])
        #expect(model.selectedMode == 1)
        let end = try #require(model.deadline)
        #expect(model.remaining(at: end.advanced(by: .seconds(-65))) == "01:05")
        #expect(model.remaining(at: end.advanced(by: .milliseconds(-1))) == "00:01")
        #expect(model.remaining(at: end.advanced(by: .seconds(1))) == "00:00")
        model.select(.enhanced)
        #expect(session.messages.last == "preset 2")
        session.confirm([2900, 2900])
        #expect(model.phase == .switching && model.selectedMode == -1)
        #expect(model.targetLabel(for: sample().fans[0]) == "待确认")
        session.confirm([4000, 4000])
        #expect(model.selectedMode == 2 && model.deadline == end)
    }

    @Test func boostAndCoolingKeepTheOriginalEndTime() {
        let session = TestSession()
        let model = WorkbenchModel { session }
        let reading = sample(temperature: 85)
        model.receive(reading)
        model.select(.light)
        session.ready?()
        session.confirm([2900, 2900], applied: [5777, 5777], hot: true)
        let end = model.deadline
        #expect(model.status.title == "高温全速" && model.selectedMode == -1)
        #expect(model.targetLabel(for: reading.fans[1]) == 5777.formatted() + " RPM")
        model.select(.strong)
        session.confirm([5100, 5100], applied: [5777, 5777], hot: true)
        #expect(model.status.detail?.contains("强力散热") == true)
        #expect(model.selectedMode == -1)
        session.confirm([5100, 5100])
        #expect(model.selectedMode == 3 && model.deadline == end)
    }

    @Test func restorationWaitsForANewReadingAndReusesAuthorization() {
        let session = TestSession()
        let model = WorkbenchModel { session }
        model.receive(sample())
        model.select(.enhanced)
        session.ready?()
        session.confirm([4000, 4000])
        model.restore()
        #expect(session.messages.last == "stop")
        #expect(model.phase == .returning && model.selectedMode == -1)
        session.confirm([4000, 4000])
        #expect(model.phase == .returning)
        session.finished?(.success("已恢复系统自动"))
        #expect(model.confirming && !model.canEdit && model.selectedMode == -1)
        model.receive(sample(mode: 1))
        #expect(model.notice == nil && model.selectedMode == -1 && model.canRestore)
        model.receive(sample(mode: 3))
        #expect(model.selectedMode == 0 && model.authorizationActive)
        model.select(.strong)
        #expect(model.phase == .applying && session.messages.last == "manual 5 5100 5100")
    }

    @Test func authorizationCancelledBeforeReadyDoesNotSend() {
        let session = TestSession()
        let model = WorkbenchModel { session }
        model.receive(sample())
        model.select(.light)
        model.restore()
        session.ready?()
        #expect(session.messages.isEmpty && session.stopped)
        session.completed?(.failure(FanError("已取消管理员授权")))
        model.receive(sample())
        #expect(model.notice?.summary == "已取消授权" && !model.authorizationActive)
    }

    @Test func failedSendDoesNotClaimSuccess() {
        let session = TestSession()
        session.connected = false
        let model = WorkbenchModel { session }
        model.receive(sample())
        model.select(.enhanced)
        session.ready?()
        #expect(session.stopped && !model.authorizationActive)
        session.completed?(.success(""))
        #expect(model.notice?.isError == true && model.notice?.summary.contains("连接已中断") == true)
    }

    @Test func takeoverMinimumDoesNotFollowHigherManualSpeed() {
        let session = TestSession()
        let model = WorkbenchModel { session }
        model.receive(sample([3100, 3050]))
        #expect(!model.canSelect(.light) && model.canSelect(.enhanced))
        model.select(.strong)
        session.ready?()
        session.confirm([5100, 5100], floor: 3200)
        model.receive(sample([5100, 5100], mode: 1))
        #expect(!model.canSelect(.light) && model.canSelect(.enhanced))
        model.stopForSleep()
        #expect(session.messages.last == "stop" && model.phase == .returning)
    }

    @Test func unavailablePresetsIdentifyTheLimitingFan() {
        let model = WorkbenchModel { TestSession() }
        model.receive(sample([4710.2, 5101.2]))
        for preset in CoolingPreset.allCases {
            #expect(!model.canSelect(preset))
            #expect(model.restriction(for: preset) == "风扇 2 至少需要 \(5102.formatted()) RPM")
        }
    }

    @Test func customInputsUseLatestReadingAndPreserveDraft() {
        let session = TestSession()
        let model = WorkbenchModel { session }
        model.receive(sample())
        let reading = sample([3250.2, 1500])
        model.receive(reading)
        model.customExpanded = true
        #expect(model.targetInputs == [0: "3251", 1: "2500"])
        model.editTarget("3250", for: 0)
        model.editTarget("9999", for: 1)
        #expect(model.inputProblem(reading.fans[0])?.contains("至少") == true)
        #expect(model.inputProblem(reading.fans[1])?.contains("不能超过") == true)
        model.editTarget(" 3251 ", for: 0)
        #expect(!model.canApply)
        model.apply()
        #expect(model.phase == .idle)
        model.editTarget("3.2", for: 1)
        #expect(!model.canApply)
        model.editTarget("5777", for: 1)
        model.customExpanded = false
        model.receive(sample())
        model.customExpanded = true
        #expect(model.canApply && model.targetInputs[1] == "5777")
        model.apply()
        session.ready?()
        session.confirm([3251, 5777])
        #expect(session.messages == ["manual 5 3251 5777"])
        #expect(model.status.title == "自定义转速" && model.selectedMode == -1 && !model.customExpanded)
    }

    @Test func risingSpeedOnlyRaisesUntouchedSuggestions() {
        let model = WorkbenchModel { TestSession() }
        model.receive(sample([3368, 3618]))
        model.customExpanded = true
        model.receive(sample([3461.8, 3735]))
        #expect(model.targetInputs == [0: "3462", 1: "3735"] && model.canApply)
        model.editTarget("3500", for: 0)
        model.receive(sample([3700, 3934.2]))
        #expect(model.targetInputs == [0: "3500", 1: "3935"] && !model.canApply)
        model.customExpanded = false
        model.receive(sample())
        #expect(!model.canApply)
    }

    @Test func emptyReadOnlyAndInvalidThermalStates() {
        let model = WorkbenchModel { TestSession() }
        #expect(model.status.tone == .pending && !model.canEdit)
        model.receive(sample([]))
        #expect(model.status.title == "无风扇" && !model.canRestore)
        model.receive(sample(writable: false))
        #expect(!model.canEdit && !model.canSelect(.light))
        model.receive(sample(temperature: nil))
        #expect(!model.canEdit && model.blockedReason?.contains("温度读数") == true)
        model.receive(sample(pressure: 2))
        #expect(!model.canSelect(.strong) && model.blockedReason?.contains("热状态") == true)
        model.receive(sample(mode: nil))
        #expect(model.status.tone == .failure && model.selectedMode == -1)
    }

    @Test func staleOrInterruptedReadingsBreakTrendAndDisableControls() {
        let model = WorkbenchModel { TestSession() }
        let now = Date()
        model.receive(sample(), at: now.addingTimeInterval(-7))
        #expect(!model.canEdit && model.status.title == "读数已过期")
        model.receive(sample(), at: now.addingTimeInterval(-1))
        #expect(model.history.count == 1)
        model.receive(sample(), at: now)
        #expect(model.history.count == 2)
        model.readError = "读取失败"
        #expect(!model.canEdit && model.status.title == "读数中断")
        model.receive(sample())
        #expect(model.history.count == 1 && model.canEdit)
        model.receive(sample([0]))
        #expect(model.history.count == 1 && model.history.first?.rpms == [0])
    }

    @Test func errorSummaryKeepsTheCauseAndConfirmedOutcomeDistinct() {
        let details = ["风扇没有回报请求的手动模式和目标转速", "目标转速回读不符", "Mac 未交出风扇 1 的控制权",
                       "CPU 温度读数不可用或无效，已停止调速", "macOS 报告系统过热，已停止调速"]
        let notices = details.map { WorkbenchModel.Notice(text: "已确认系统恢复自动。" + $0, isError: true) }
        #expect(Set(notices.map(\.summary)).count == details.count)
        #expect(notices.allSatisfy { $0.summary.contains("已恢复系统自动") })
        let failed = WorkbenchModel.Notice(text: details[0] + "。恢复系统自动未通过回读。风扇 2 模式 1", isError: true)
        #expect(failed.summary.contains("未能确认") && failed.text.contains("风扇 2"))
        #expect(!failed.summary.contains("已恢复系统自动"))
    }
}
