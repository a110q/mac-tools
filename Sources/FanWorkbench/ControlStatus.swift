import FanCore
import Foundation

struct ControlStatus: Equatable {
    enum Tone { case normal, active, pending, caution, failure }
    var title: String
    var tone: Tone = .normal
    var detail: String? = nil
}

extension WorkbenchModel {
    var status: ControlStatus {
        if readError != nil { return ControlStatus(title: "读数中断", tone: .failure) }
        guard let reading else { return ControlStatus(title: "正在连接", tone: .pending) }
        guard !reading.fans.isEmpty else { return ControlStatus(title: "无风扇") }
        if confirming { return ControlStatus(title: "正在确认控制状态", tone: .pending) }
        guard fresh else { return ControlStatus(title: "读数已过期", tone: .failure) }
        switch phase {
        case .authorizing:
            return ControlStatus(title: "等待管理员授权", tone: .pending)
        case .applying:
            return ControlStatus(title: "正在调整风扇", tone: .pending,
                                 detail: "正在等待硬件确认，接管最长等待 \(FanControl.handoverTimeoutSeconds) 秒。")
        case .switching:
            let name = requestedPreset?.title ?? "新档位"
            return ControlStatus(title: "正在切换档位", tone: .pending,
                                 detail: "等待确认\(name)，结束时间不变。")
        case .returning:
            return ControlStatus(title: "正在确认控制状态", tone: .pending)
        case .manual:
            guard let state = manualState else { return ControlStatus(title: "等待风扇确认", tone: .pending) }
            let name = activePreset?.title ?? "自定义转速"
            if state.thermalBoost {
                let targets = Self.rpmList(state.appliedTargets)
                return ControlStatus(title: "高温全速", tone: .caution,
                                     detail: "全速目标 \(targets) RPM，降至 \(Int(FanControl.boostReleaseTemperature))°C 后恢复\(name)。换档不延长计时。")
            }
            return ControlStatus(title: name, tone: .active,
                                 detail: "达到 \(Int(FanControl.boostTemperature))°C 自动全速，降至 \(Int(FanControl.boostReleaseTemperature))°C 恢复。换档不延长计时。")
        case .idle:
            if !reading.isAutomatic {
                if reading.fans.contains(where: { $0.rawMode == 1 }) {
                    return ControlStatus(title: "检测到手动模式", tone: .caution,
                                         detail: reading.canControl ? "请先恢复系统自动，再选择散热档位。" : nil)
                }
                return ControlStatus(title: "控制状态未确认", tone: .failure)
            }
            return ControlStatus(title: "系统自动", tone: .active)
        }
    }

    var blockedReason: String? {
        guard fresh, let reading, reading.canControl, phase == .idle, reading.isAutomatic else { return nil }
        guard let temperature = reading.cpuTemperature, (10...120).contains(temperature) else {
            return "CPU 温度读数无效，暂不可调速。"
        }
        if !reading.safeForManual { return "macOS 热状态不符合调速条件。" }
        return nil
    }

    var selectedMode: Int {
        if isAutomaticSelected { return 0 }
        guard fresh, phase == .manual, !thermalBoost, let activePreset else { return -1 }
        return Int(activePreset.rawValue)
    }

    func targetLabel(for fan: FanReading) -> String {
        guard fresh else { return "待确认" }
        if phase == .manual, let index = reading?.fans.firstIndex(where: { $0.id == fan.id }),
           let targets = manualState?.appliedTargets, targets.indices.contains(index) {
            return targets[index].formatted() + " RPM"
        }
        guard phase == .idle else { return "待确认" }
        if fan.rawMode == 1, let target = fan.target { return Int(target.rounded()).formatted() + " RPM" }
        if fan.rawMode == 0 || fan.rawMode == 3 { return "系统管理" }
        return "未知"
    }

    static func rpmList(_ targets: [Int]) -> String {
        guard let first = targets.first else { return "—" }
        return targets.allSatisfy { $0 == first } ? first.formatted() : targets.map { $0.formatted() }.joined(separator: " / ")
    }

    func remaining(at now: ContinuousClock.Instant) -> String? {
        guard let deadline else { return nil }
        let parts = now.duration(to: deadline).components
        let seconds = max(0, Int(parts.seconds) + (parts.attoseconds > 0 ? 1 : 0))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

extension WorkbenchModel.Notice {
    var summary: String {
        if text.contains("已取消管理员授权") { return "已取消授权" }
        guard isError else { return text }
        if text.contains("恢复系统自动未通过回读") { return "上次调速结束时，未能确认系统已接管。" }
        let restored = text.hasPrefix("已确认系统恢复自动。")
        let cause: String
        if text.contains("没有回报请求") {
            cause = "风扇未保持手动模式或目标转速"
        } else if text.contains("回读不符") {
            cause = "风扇回报的目标转速与设置不符"
        } else if text.contains("退出手动模式") {
            cause = "风扇已退出手动模式"
        } else if text.contains("至少等于接管前") {
            cause = "目标转速超出当前可设范围"
        } else if text.contains("未交出风扇") {
            cause = "未取得风扇控制权"
        } else if text.contains("系统热状态") || text.contains("过热") {
            cause = "系统热状态异常"
        } else if text.contains("温度读数") {
            cause = "温度读数异常"
        } else if text.contains("另一个风扇工作台") || text.contains("另一个方匣调速会话") {
            return "无法建立调速会话，请检查是否还有方匣或旧版工具箱在运行。"
        } else if text.contains("调速连接已中断") {
            cause = "调速连接已中断，请确认风扇状态"
        } else if text.contains("找不到调速组件") {
            cause = "找不到调速组件，请从完整应用打开"
        } else {
            cause = "调速未完成"
        }
        return restored ? cause + "，已恢复系统自动。" : cause + "。"
    }
}
