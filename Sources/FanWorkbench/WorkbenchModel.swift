import FanCore
import Foundation
import Combine

@MainActor
protocol CoolingSession: AnyObject {
    func start(ready: @escaping @MainActor () -> Void,
               stateChanged: @escaping @MainActor (ManualControlState) -> Void,
               finished: @escaping @MainActor (Result<String, FanError>) -> Void,
               completed: @escaping @MainActor (Result<String, FanError>) -> Void) throws
    func send(_ message: String) -> Bool
    func stop()
}

extension PrivilegedSession: CoolingSession {}

@MainActor
final class WorkbenchModel: ObservableObject {
    enum Phase: Equatable {
        case idle, authorizing, applying, manual, switching, returning
    }

    struct Sample: Identifiable {
        let time: Date
        let rpms: [Double]
        var id: Date { time }
    }

    struct Notice: Equatable {
        let text: String
        let isError: Bool
    }

    @Published var reading: HardwareReading?
    @Published var lastRead: Date?
    @Published var readError: String?
    @Published var notice: Notice?
    @Published private(set) var targetInputs: [Int: String] = [:]
    private var editedFans: Set<Int> = []
    @Published var customExpanded = false {
        didSet { if customExpanded { populateInputs() } }
    }
    @Published var duration = 5
    @Published var history: [Sample] = []
    @Published var phase = Phase.idle
    @Published private(set) var confirming = false
    @Published private(set) var deadline: ContinuousClock.Instant?
    @Published private(set) var activePreset: CoolingPreset?
    @Published private(set) var authorizationActive = false
    @Published private(set) var manualState: ManualControlState?

    var thermalBoost: Bool { manualState?.thermalBoost == true }
    private let makeSession: () -> any CoolingSession
    private var session: (any CoolingSession)?
    private var readGeneration = 0
    private var requestedTargets: [Int]?
    private(set) var requestedPreset: CoolingPreset?
    private var takeoverFloors: [Int: Int] = [:]
    private var commandSendFailed = false

    init(makeSession: @escaping () -> any CoolingSession = { PrivilegedSession() }) {
        self.makeSession = makeSession
    }

    var fresh: Bool {
        !confirming && readError == nil && lastRead.map { (0..<5).contains(Date().timeIntervalSince($0)) } == true
    }

    var canEdit: Bool {
        guard phase == .idle, fresh, let reading else { return false }
        return reading.canControl && reading.isAutomatic && reading.safeForManual
    }

    var canApply: Bool {
        customExpanded && canEdit && reading?.fans.allSatisfy { inputProblem($0) == nil } == true
    }

    func editTarget(_ text: String, for id: Int) {
        editedFans.insert(id)
        targetInputs[id] = text
    }

    func inputProblem(_ fan: FanReading) -> String? {
        guard let lower = lowerLimit(fan), let maximum = fan.maximum else { return "当前没有可设转速" }
        guard let target = targetRPM(fan.id) else { return "请输入整数转速" }
        if target < lower { return "当前至少需要 \(lower.formatted()) RPM" }
        if target > maximum { return "不能超过 \(maximum.formatted()) RPM" }
        return nil
    }

    var canRestore: Bool {
        switch phase {
        case .manual, .switching, .applying, .authorizing: true
        case .returning: false
        case .idle: reading?.canControl == true && reading?.isAutomatic == false && fresh
        }
    }

    private func targetRPM(_ id: Int) -> Int? {
        targetInputs[id].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    func lowerLimit(_ fan: FanReading) -> Int? {
        guard let minimum = fan.minimum, let maximum = fan.maximum,
              let actual = Int(exactly: fan.rpm.rounded(.up)) else { return nil }
        let lower = max(minimum, actual)
        return lower <= maximum ? lower : nil
    }

    // Never suspend a control session or the confirmation following a command.
    var needsBackgroundReadings: Bool {
        if phase != .idle || authorizationActive || confirming { return true }
        guard let reading else { return false }
        return !reading.fans.isEmpty && !reading.isAutomatic
    }

    func readingInterval(visible: Bool, active: Bool) -> Duration? {
        if needsBackgroundReadings { return .seconds(1) }
        guard visible else { return nil }
        return active ? .seconds(1) : .seconds(2)
    }

    func monitor(every interval: Duration) async {
        // A blocked hardware read must not leave the last live values on screen indefinitely.
        let watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if let self, self.lastRead != nil, !self.fresh, !self.confirming, self.readError == nil {
                    objectWillChange.send()
                }
            }
        }
        defer { watchdog.cancel() }
        // Losing focus should not itself cause another hardware query.
        if interval > .seconds(1), fresh, let lastRead {
            let delay = interval - .seconds(Date().timeIntervalSince(lastRead))
            if delay > .zero {
                do { try await Task.sleep(for: delay) } catch { return }
            }
        }
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(for: interval) } catch { return }
        }
    }

    func apply() {
        guard canApply, let reading else { return }
        let speeds = reading.fans.compactMap { targetRPM($0.id) }
        startManual(targets: speeds, preset: nil, reading: reading)
    }

    var isAutomaticSelected: Bool {
        phase == .idle && fresh && reading?.isAutomatic == true
    }

    func canSelect(_ preset: CoolingPreset) -> Bool {
        preset != activePreset && restriction(for: preset) == nil
    }

    func restriction(for preset: CoolingPreset) -> String? {
        guard fresh, let reading else { return "等待最新读数" }
        guard reading.canControl else { return "此设备仅支持监测" }
        if let reason = reading.manualStopReason { return blockedReason ?? reason }
        guard phase == .manual || phase == .idle else { return "正在处理上一次操作" }
        if phase == .idle && !reading.isAutomatic { return "请先恢复系统自动" }
        guard let targets = preset.targets(for: reading.fans) else { return "无法确定目标转速" }
        var limitingFan: (id: Int, floor: Int)?
        for (fan, target) in zip(reading.fans, targets) {
            let floor = phase == .manual ? takeoverFloors[fan.id] : lowerLimit(fan)
            guard let floor else { return "风扇 \(fan.id + 1) 当前没有可设转速" }
            if target < floor && floor > (limitingFan?.floor ?? 0) { limitingFan = (fan.id, floor) }
        }
        if let limitingFan {
            return "风扇 \(limitingFan.id + 1) 至少需要 \(limitingFan.floor.formatted()) RPM"
        }
        return nil
    }

    func select(_ preset: CoolingPreset) {
        guard canSelect(preset), let reading, let targets = preset.targets(for: reading.fans) else { return }
        if phase == .idle {
            startManual(targets: targets, preset: preset, reading: reading)
        } else if let session {
            if session.send("preset \(preset.rawValue)") {
                readGeneration += 1
                requestedTargets = targets
                requestedPreset = preset
                phase = .switching
            } else {
                communicationFailed()
            }
        }
    }

    private func startManual(targets: [Int], preset: CoolingPreset?, reading: HardwareReading) {
        customExpanded = false
        takeoverFloors = Dictionary(uniqueKeysWithValues: reading.fans.compactMap { fan in
            lowerLimit(fan).map { (fan.id, $0) }
        })
        requestedTargets = targets
        requestedPreset = preset
        start(command: (["manual", String(duration)] + targets.map(String.init)).joined(separator: " "))
    }

    func restore() {
        guard canRestore else { return }
        switch phase {
        case .idle: start(command: "auto")
        case .authorizing: endAuthorization()
        case .applying, .manual, .switching: stopManual()
        case .returning: break
        }
    }

    func stopForSleep() {
        switch phase {
        case .authorizing: endAuthorization()
        case .applying, .manual, .switching: stopManual()
        case .idle, .returning: break
        }
    }

    private func stopManual() {
        phase = .returning
        if session?.send("stop") != true { communicationFailed() }
    }

    private func endAuthorization() {
        phase = .returning
        authorizationActive = false
        session?.stop()
    }

    private func communicationFailed() {
        commandSendFailed = true
        endAuthorization()
    }

    private func refresh() async {
        let generation = readGeneration
        let result = await Task.detached(priority: .utility) { Result { try HardwareReading.read() } }.value
        guard generation == readGeneration, !Task.isCancelled else { return }
        switch result {
        case .success(let sample):
            receive(sample)
        case .failure(let error):
            readError = error.localizedDescription
        }
    }

    func receive(_ sample: HardwareReading, at now: Date = Date()) {
        confirming = false
        if !sample.isAutomatic, let notice, !notice.isError, notice.text.contains("已恢复系统自动") {
            self.notice = nil
        }
        if sample.fans.map(\.id) != reading?.fans.map(\.id) {
            history.removeAll()
            targetInputs.removeAll()
            editedFans.removeAll()
        }
        if readError != nil || lastRead.map({ !(0..<5).contains(now.timeIntervalSince($0)) }) == true {
            // Do not draw a line across an interval in which we received no measurements.
            history.removeAll()
        }
        reading = sample
        lastRead = now
        readError = nil
        history.append(Sample(time: now, rpms: sample.fans.map(\.rpm)))
        history.removeAll { now.timeIntervalSince($0.time) > 60 }
        if customExpanded { populateInputs() }
    }

    private func populateInputs() {
        guard let reading else { return }
        for fan in reading.fans where !editedFans.contains(fan.id) {
            if let lower = lowerLimit(fan), let maximum = fan.maximum {
                let current = targetRPM(fan.id)
                let suggested = min(maximum, max(lower, current ?? 2500))
                if current != suggested { targetInputs[fan.id] = String(suggested) }
            }
        }
    }

    private func start(command: String) {
        notice = nil
        if authorizationActive {
            sendInitialCommand(command)
            return
        }
        let connection = makeSession()
        phase = .authorizing
        session = connection
        do {
            try connection.start(ready: { [weak self] in
                guard let self, phase == .authorizing else { return }
                authorizationActive = true
                sendInitialCommand(command)
            }, stateChanged: { [weak self] state in
                self?.acceptManualState(state)
            }, finished: { [weak self] result in
                switch result {
                case .success(let message): self?.finishOperation(Notice(text: message, isError: false))
                case .failure(let error): self?.finishOperation(Notice(text: error.localizedDescription, isError: true))
                }
            }, completed: { [weak self] result in
                guard let self else { return }
                session = nil
                authorizationActive = false
                switch result {
                case .success(let message):
                    let detail = commandSendFailed ? "调速连接已中断，请确认风扇状态。"
                        : message.isEmpty ? "调速会话已结束。" : message
                    finishOperation(Notice(text: detail, isError: commandSendFailed))
                case .failure(let error):
                    finishOperation(Notice(text: error.localizedDescription, isError: true))
                }
            })
        } catch {
            session = nil
            finishOperation(Notice(text: error.localizedDescription, isError: true))
        }
    }

    private func acceptManualState(_ state: ManualControlState) {
        guard phase == .applying || phase == .switching || phase == .manual else { return }
        // Ignore delayed confirmations from the preceding preset, including its boost state.
        guard let reading, state.requestedTargets == requestedTargets,
              reading.fans.count == state.requestedTargets.count,
              state.minimumTargets.count == reading.fans.count,
              state.appliedTargets.count == reading.fans.count else { return }
        let expected = state.thermalBoost ? reading.fans.compactMap(\.maximum) : state.requestedTargets
        guard state.appliedTargets == expected else { return }
        manualState = state
        takeoverFloors = Dictionary(uniqueKeysWithValues: zip(reading.fans.map(\.id), state.minimumTargets))
        if deadline == nil { deadline = .now.advanced(by: .seconds(duration * 60)) }
        activePreset = requestedPreset
        phase = .manual
    }

    private func sendInitialCommand(_ command: String) {
        phase = requestedTargets == nil ? .returning : .applying
        readGeneration += 1
        if session?.send(command) != true { communicationFailed() }
    }

    private func finishOperation(_ result: Notice) {
        notice = result
        resetManual()
        // Wait for a fresh hardware sample before enabling the next operation.
        readGeneration += 1
        confirming = true
        phase = .idle
    }

    private func resetManual() {
        requestedTargets = nil
        requestedPreset = nil
        activePreset = nil
        manualState = nil
        takeoverFloors = [:]
        commandSendFailed = false
        deadline = nil
    }
}
