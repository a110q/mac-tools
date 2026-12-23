import SwiftUI

enum MonitorMetric: Equatable {
    case cpu, memory, disks, network(NetworkPort?)

    func values(_ sample: SystemSample) -> (Double?, Double?) {
        switch self {
        case .cpu: return (sample.cpu?.fraction, nil)
        case .memory: return (sample.memory?.capacity.fraction, nil)
        case .disks: return (sample.disks?.input, sample.disks?.output)
        case .network(let port):
            let rate = sample.networkRate(on: port)
            return (rate?.input, rate?.output)
        }
    }
}

enum MonitorFormat {
    static func percent(_ fraction: Double?) -> String {
        guard let fraction else { return "—" }
        return String(format: "%.1f%%", fraction * 100)
    }

    static func memory(_ bytes: UInt64?) -> String {
        guard let bytes else { return "—" }
        if bytes > 0, bytes < 107_374_182 { return String(format: "%.0f MB", Double(bytes) / 1_048_576) }
        return String(format: "%.1f GB", Double(bytes) / 1_073_741_824)
    }

    static func disk(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1e9
        return gb >= 1000 ? String(format: "%.2f TB", gb / 1000) : String(format: "%.1f GB", gb)
    }

    static func linkSpeed(_ mbps: Double?) -> String {
        guard let mbps, mbps > 0, mbps.isFinite else { return "—" }
        let value = mbps >= 1000 ? mbps / 1000 : mbps
        return value.formatted(.number.precision(.fractionLength(0...2))) + (mbps >= 1000 ? " Gbps" : " Mbps")
    }

    static func speed(_ bytes: Double?) -> (value: String, unit: String) {
        guard let bytes, bytes.isFinite, bytes >= 0 else { return ("—", "") }
        let units = ["B/s", "KB/s", "MB/s", "GB/s", "TB/s"]
        var level = 0, n = bytes
        while n >= 1000 && level < units.count - 1 { n /= 1000; level += 1 }
        return (String(format: level == 0 || n >= 100 ? "%.0f" : "%.1f", n), units[level])
    }
}

struct MonitorTrend: View {
    let samples: ArraySlice<SystemSample>
    let range: MonitorRange
    let metric: MonitorMetric
    let color: Color
    var secondary: Color? = nil
    @ObservedObject var cursor: MonitorCursor
    let stale: Bool
    let animate: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let points = samples.map { metric.values($0) }
        let maximum = points.reduce(0.0) { max($0, $1.0 ?? 0, $1.1 ?? 0) }
        let limit = secondary == nil ? 1 : Self.ceiling(maximum)
        let ceiling = MonitorFormat.speed(limit)
        let showFill = contrast != .increased && !opaque
        let inspected = cursor.sample.flatMap { value in samples.contains { $0.date == value.date } ? value : nil }
        VStack(spacing: 6) {
            Canvas { context, size in
                let width = size.width - 12, height = size.height - 12
                guard width > 0, height > 0, let end = samples.last?.date else { return }
                context.translateBy(x: 6, y: 6)
                var grid = Path()
                for i in 0...6 {
                    let x = width * CGFloat(i) / 6
                    grid.move(to: CGPoint(x: x, y: 0))
                    grid.addLine(to: CGPoint(x: x, y: height))
                }
                context.stroke(grid, with: .color(.primary.opacity(showFill ? 0.08 : 0.2)), lineWidth: 0.75)
                for index in 0...4 {
                    var path = Path()
                    let y = height * CGFloat(index) / 4
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: width, y: y))
                    context.stroke(path, with: .color(.primary.opacity(index == 4 || !showFill ? 0.26 : 0.14)),
                                   style: StrokeStyle(lineWidth: 0.75, dash: index == 4 ? [] : [2, 3]))
                }
                func plot(_ color: Color, second: Bool) {
                    var path = Path(), area = Path()
                    var last: CGPoint?
                    for (sample, pair) in zip(samples, points) {
                        if sample.startsSegment { last = nil }
                        guard let value = second ? pair.1 : pair.0 else { last = nil; continue }
                        let age = end.timeIntervalSince(sample.date)
                        let point = CGPoint(x: width * (1 - age / Double(range.rawValue)),
                                            y: height * (1 - value / limit))
                        if let last {
                            path.addLine(to: point)
                            area.move(to: CGPoint(x: last.x, y: height))
                            area.addLine(to: last)
                            area.addLine(to: point)
                            area.addLine(to: CGPoint(x: point.x, y: height))
                            area.closeSubpath()
                        } else {
                            path.move(to: point)
                        }
                        last = point
                    }
                    if showFill {
                        context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(second ? 0.21 : 0.47), color.opacity(0.035)]),
                                                                startPoint: .zero, endPoint: CGPoint(x: 0, y: height)))
                        if !second {
                            context.stroke(path, with: .color(color.opacity(0.12)),
                                           style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                        }
                    }
                    context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: showFill ? 2 : 2.5, lineCap: .round,
                                                                                 lineJoin: .round, dash: second ? [5, 4] : []))
                    if let last, !stale {
                        context.fill(Path(ellipseIn: CGRect(x: last.x - 3.5, y: last.y - 3.5, width: 7, height: 7)),
                                     with: .color(color))
                    }
                }
                plot(color, second: false)
                if let secondary { plot(secondary, second: true) }
                if let inspected {
                    let x = width * (1 - end.timeIntervalSince(inspected.date) / Double(range.rawValue))
                    var rule = Path()
                    rule.move(to: CGPoint(x: x, y: 0))
                    rule.addLine(to: CGPoint(x: x, y: height))
                    if showFill { context.stroke(rule, with: .color(color.opacity(0.14)), lineWidth: 9) }
                    context.stroke(rule, with: .color(.primary.opacity(0.72)), lineWidth: 1)
                    let pair = metric.values(inspected)
                    for (value, tint) in [(pair.0, color), (pair.1, secondary)] {
                        if let value, let tint {
                            let y = height * (1 - value / limit)
                            let dot = Path(ellipseIn: CGRect(x: x - 4, y: y - 4, width: 8, height: 8))
                            context.fill(dot, with: .color(tint))
                            context.stroke(dot, with: .color(.primary), lineWidth: 1.5)
                        }
                    }
                }
            }
            .overlay {
                GeometryReader { proxy in
                    let width = max(1, proxy.size.width - 12)
                    if animate && showFill && inspected == nil, let time = samples.last?.date, let last = points.last {
                        pulse(last.0, color: color, time: time, limit: limit, size: proxy.size)
                        if let secondary {
                            pulse(last.1, color: secondary, time: time, limit: limit, size: proxy.size)
                        }
                    }
                    Color.clear.contentShape(Rectangle())
                        .onContinuousHover { event in
                            switch event {
                            case .active(let point):
                                cursor.inspect(fraction: (point.x - 6) / width, samples: samples, range: range)
                            case .ended: if !cursor.pinned { cursor.clear() }
                            }
                        }
                        .onTapGesture { point in
                            cursor.togglePin(fraction: (point.x - 6) / width, samples: samples, range: range)
                        }
                        .help(cursor.pinned ? "点按取消固定" : "点按固定四图的时间点")
                }
            }
            HStack(spacing: 6) {
                if let inspected {
                    if cursor.pinned { Image(systemName: "pin.fill").foregroundStyle(color) }
                    Text(inspected.date.formatted(.dateTime.hour().minute().second()))
                    Spacer(minLength: 4)
                    let pair = metric.values(inspected)
                    if let secondary {
                        Text("\(metric == .disks ? "读" : "收") \(formatSpeed(pair.0))").foregroundStyle(color)
                        Text("\(metric == .disks ? "写" : "发") \(formatSpeed(pair.1))").foregroundStyle(secondary)
                    } else {
                        Text(MonitorFormat.percent(pair.0)).foregroundStyle(color)
                    }
                } else {
                    Text("\(range.title)前")
                    Spacer()
                    Text(secondary == nil ? "0–100%" : "0–\(ceiling.value) \(ceiling.unit)")
                    Spacer()
                    Text(stale ? "上次读取" : "现在")
                }
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("最近\(range.title)的趋势")
        .accessibilityValue(points.contains { $0.0 != nil } ? "峰值 " + (secondary == nil ? MonitorFormat.percent(maximum) :
            formatSpeed(maximum)) : "暂无数据")
    }

    @ViewBuilder private func pulse(_ value: Double?, color: Color, time: Date, limit: Double, size: CGSize) -> some View {
        if let value, value > 0 {
            MonitorRipple(time: time, color: color)
                .frame(width: 18, height: 18)
                .position(x: size.width - 6, y: 6 + (size.height - 12) * (1 - value / limit))
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private func formatSpeed(_ value: Double?) -> String {
        let speed = MonitorFormat.speed(value)
        return speed.value + " " + speed.unit
    }

    static func ceiling(_ maximum: Double) -> Double {
        let peak = max(1000, maximum)
        let step = pow(10, floor(log10(peak)))
        return ceil(peak / step) * step
    }
}
