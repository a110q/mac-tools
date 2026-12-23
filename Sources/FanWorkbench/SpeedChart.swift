import Charts
import FanCore
import SwiftUI

struct SpeedChart: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    let history: [WorkbenchModel.Sample]
    let fans: [FanReading]
    let fresh: Bool
    let lastRead: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("转速趋势").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text(fresh ? "最近 60 秒 · RPM" : "截至上次读取 · RPM").font(.callout).foregroundStyle(.secondary)
                Spacer()
                if fans.count <= 3 { legend }
                if fresh, let lastRead {
                    Text("更新于 \(lastRead.formatted(.dateTime.hour().minute().second()))")
                        .monospacedDigit().font(.callout).foregroundStyle(.secondary).padding(.leading, 6)
                }
            }
            if fans.count > 3 {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 88))]) { legend }
            }
            if history.count < 2 {
                Text(fresh ? "正在采集转速…" : "暂无可用趋势").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                chart.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func stroke(_ id: Int) -> StrokeStyle {
        StrokeStyle(lineWidth: 2, lineCap: .round, dash: id.isMultiple(of: 2) ? [] : [5, 4])
    }

    private var legend: some View {
        ForEach(fans) { fan in
            HStack(spacing: 6) {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: 3))
                    path.addLine(to: CGPoint(x: 22, y: 3))
                }
                .stroke(Palette.fan(fan.id, scheme: scheme), style: stroke(fan.id))
                .frame(width: 22, height: 6)
                Text("风扇 \(fan.id + 1)").font(.callout)
            }
        }
    }

    // Always show at least 1,000 RPM. Round bounds to avoid magnifying single-sample noise.
    static func bounds(_ values: [Double]) -> ClosedRange<Double> {
        let step = 500.0
        let low = max(0, floor(((values.min() ?? 0) - 100) / step) * step)
        let high = ceil(((values.max() ?? 0) + 100) / step) * step
        return low...max(low + 1000, high)
    }

    private var chart: some View {
        let end = history.last?.time ?? Date()
        let bounds = Self.bounds(history.flatMap(\.rpms))
        return Chart {
            ForEach(Array(fans.enumerated()), id: \.element.id) { index, fan in
                ForEach(history) { sample in
                    if sample.rpms.indices.contains(index) {
                        LineMark(x: .value("时间", sample.time), y: .value("转速", sample.rpms[index]),
                                 series: .value("风扇", fan.id))
                            .foregroundStyle(Palette.fan(fan.id, scheme: scheme))
                            .lineStyle(stroke(fan.id))
                            .accessibilityLabel("风扇 \(fan.id + 1)")
                            .accessibilityValue("\(Int(sample.rpms[index].rounded())) RPM")
                    }
                }
                if fresh, let last = history.last, last.rpms.indices.contains(index) {
                    PointMark(x: .value("时间", last.time), y: .value("转速", last.rpms[index]))
                        .symbolSize(36)
                        .foregroundStyle(Palette.fan(fan.id, scheme: scheme))
                        .accessibilityHidden(true)
                }
            }
        }
        .chartXScale(domain: end.addingTimeInterval(-60)...end)
        .chartXScale(range: .plotDimension(endPadding: 10))
        .chartYScale(domain: bounds)
        .chartXAxis {
            AxisMarks(values: [60, 45, 30, 15, 0].map { end.addingTimeInterval(-$0) }) { value in
                if let date = value.as(Date.self) {
                    let age = Int(end.timeIntervalSince(date).rounded())
                    AxisValueLabel(anchor: age == 0 ? .topTrailing : (age == 60 ? .topLeading : .top),
                                   collisionResolution: .disabled) {
                        Text(age == 0 ? (fresh ? "现在" : "上次读取") : "−\(age) 秒")
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.75, dash: [3, 4]))
                AxisValueLabel()
            }
        }
        .chartOverlay { proxy in
            GeometryReader { layout in
                if !reduced, fresh, let sample = history.last, let plot = proxy.plotFrame {
                    let origin = layout[plot].origin
                    ForEach(Array(fans.enumerated()), id: \.element.id) { index, fan in
                        if sample.rpms.indices.contains(index), sample.rpms[index] > 0,
                           let point = proxy.position(for: (x: sample.time, y: sample.rpms[index])) {
                            SamplePulse(time: sample.time, color: Palette.fan(fan.id, scheme: scheme))
                                .position(x: origin.x + point.x, y: origin.y + point.y)
                        }
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .accessibilityLabel("最近六十秒风扇转速图")
    }
}

// Keep the chart's actual points and axes fixed during the ripple.
private struct SamplePulse: View {
    let time: Date
    let color: Color

    var body: some View {
        Circle().stroke(color, lineWidth: 1.5).frame(width: 18, height: 18)
            .keyframeAnimator(initialValue: 1.0, trigger: time) { content, progress in
                content.scaleEffect(0.35 + progress * 0.65).opacity(0.8 * (1 - progress))
            } keyframes: { _ in
                MoveKeyframe(0)
                CubicKeyframe(1, duration: 0.62)
            }
    }
}
