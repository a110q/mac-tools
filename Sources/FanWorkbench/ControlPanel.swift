import FanCore
import FangxiaAppearance
import SwiftUI

struct ControlPanel: View {
    @ObservedObject var model: WorkbenchModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    let reading: HardwareReading
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 13) {
            if reading.canControl {
                HStack(spacing: 10) {
                    Text("散热模式").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if model.deadline != nil {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            if let remaining = model.remaining(at: .now) {
                                Text("剩余 \(remaining)").monospacedDigit().fontWeight(.medium)
                                    .contentTransition(.numericText(countsDown: true))
                                    .animation(reduced ? nil : .easeOut(duration: 0.22), value: remaining)
                            }
                        }
                    } else {
                        GlassTabs(title: "运行时长", options: FanControl.durations, selection: $model.duration,
                                  label: { "\($0) 分钟" })
                            .frame(width: 224).disabled(!model.canEdit)
                            .accessibilityIdentifier("fan-duration")
                    }
                }
                ModeSwitch(model: model, reading: reading, compact: compact)
            } else {
                Text("仅监测").font(.headline)
                if model.canRestore { Button("结束调速", action: model.restore) }
            }

            feedback
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if reading.canControl && model.phase == .idle && reading.isAutomatic {
                DisclosureGroup(isExpanded: $model.customExpanded) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(reading.fans) { fan in FanEditor(model: model, fan: fan) }
                        HStack {
                            Text("自定义值尚未应用").font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            ApplyButton(model: model)
                        }
                    }
                    .padding(.top, 10)
                    .transition(reduced ? .identity : .opacity.combined(with: .offset(y: -6)))
                } label: {
                    Text("自定义转速").fontWeight(.medium)
                }
                .disabled(!model.canEdit && !model.customExpanded)
                .animation(reduced ? nil : LiquidSpring.slide.animation, value: model.customExpanded)
            }
        }
    }

    @ViewBuilder private var feedback: some View {
        if let error = model.readError {
            FeedbackLine(title: "实时读数中断，当前显示上次数据。", detail: error, error: true)
        } else if !model.fresh {
            if !model.confirming { Text("暂未收到新数据，显示上次读数。").foregroundStyle(Palette.warning(scheme)) }
        } else if model.phase != .idle {
            if let detail = model.status.detail {
                Text(detail).foregroundStyle(model.thermalBoost ? Palette.warning(scheme) : .secondary)
            }
            if model.phase == .manual { restrictions }
        } else {
            if let notice = model.notice {
                FeedbackLine(title: notice.summary, detail: notice.summary == notice.text ? nil : notice.text,
                             error: notice.isError && !notice.text.contains("已取消管理员授权"))
            }
            if let reason = model.blockedReason {
                Text(reason).foregroundStyle(Palette.warning(scheme))
            } else if !reading.isAutomatic, let detail = model.status.detail {
                Text(detail).foregroundStyle(.secondary)
            } else if model.canEdit {
                restrictions
                if let temperature = reading.cpuTemperature, temperature >= FanControl.boostTemperature {
                    Label("CPU 已达 \(Int(FanControl.boostTemperature))°C，手动调速将先请求最高转速。", systemImage: "thermometer.medium")
                        .foregroundStyle(Palette.warning(scheme))
                } else if !model.authorizationActive && model.notice == nil {
                    Label("首次调速需要管理员授权", systemImage: "lock").foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var restrictions: some View {
        let unavailable = CoolingPreset.allCases.filter { $0 != model.activePreset && !model.canSelect($0) }
        if !unavailable.isEmpty {
            let names = unavailable.map { String($0.title.prefix(2)) }.joined(separator: "、")
            let reasons = unavailable.compactMap { model.restriction(for: $0) }
            let detail = reasons.reduce(into: [String]()) { list, reason in
                if !list.contains(reason) { list.append(reason) }
            }.joined(separator: "；")
            Text("\(names)不可用：\(detail)。").foregroundStyle(.secondary)
        }
    }
}

private struct FeedbackLine: View {
    let title: String
    let detail: String?
    let error: Bool
    @ViewBuilder var body: some View {
        let label = Label(title, systemImage: error ? "exclamationmark.triangle.fill" : "info.circle")
            .foregroundStyle(error ? Color.red : .secondary)
        if let detail {
            DisclosureGroup {
                Text(detail).textSelection(.enabled).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
            } label: {
                label
            }
            .id(detail)
        } else {
            label
        }
    }
}
