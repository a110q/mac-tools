import SwiftUI

enum Vital: String, CaseIterable {
    case cpu = "CPU 使用率", load = "1 分钟负载", thermal = "热状态"
    case pressure = "内存压力", swapIn = "内存换入", swapOut = "内存换出"

    var explanation: String {
        switch self {
        case .cpu: "所有逻辑核心合计的忙碌比例。短时峰值不代表持续满载。"
        case .load: "最近 1 分钟的系统平均负载，不是百分比。可与 \(ProcessInfo.processInfo.processorCount) 个逻辑核心对照。"
        case .thermal: "macOS 报告的热状态。严重或危急时系统可能限制性能。"
        case .pressure: "macOS 报告的内存压力。内存占用高、交换空间已用多，不一定表示当前压力大。"
        case .swapIn: "每秒从交换空间读回的内存页大小，按系统页大小折算。"
        case .swapOut: "每秒移入交换空间的内存页大小。压力升高且持续换出时，留意高内存占用的应用。"
        }
    }

    func value(_ sample: SystemSample) -> Double? {
        switch self {
        case .cpu: sample.cpu?.fraction
        case .load: sample.load.minute
        case .thermal: sample.load.thermal.map { Double($0.rawValue) }
        case .pressure: sample.load.pressure.map { Double($0.rawValue) }
        case .swapIn: sample.swapRate?.input
        case .swapOut: sample.swapRate?.output
        }
    }

    func peak(in samples: ArraySlice<SystemSample>) -> (value: Double, date: Date)? {
        var highest: (value: Double, date: Date)?
        for sample in samples {
            guard let number = value(sample), number > (highest?.value ?? -.infinity) else { continue }
            highest = (number, sample.date)
        }
        return highest
    }

    func format(_ number: Double?) -> String {
        guard let number else { return "—" }
        switch self {
        case .cpu: return MonitorFormat.percent(number)
        case .load: return String(format: "%.2f", number)
        case .thermal:
            switch ProcessInfo.ThermalState(rawValue: Int(number)) {
            case .nominal: return "正常"
            case .fair: return "偏高"
            case .serious: return "严重"
            case .critical: return "危急"
            default: return "—"
            }
        case .pressure:
            switch MemoryPressure(rawValue: Int32(number)) {
            case .normal: return "正常"
            case .warning: return "偏高"
            case .critical: return "危急"
            case nil: return "—"
            }
        case .swapIn, .swapOut:
            let speed = MonitorFormat.speed(number)
            return "\(speed.value) \(speed.unit)"
        }
    }

    func elevated(_ number: Double?) -> Bool {
        guard let number else { return false }
        switch self {
        case .thermal: return number > Double(ProcessInfo.ThermalState.nominal.rawValue)
        case .pressure: return number > Double(MemoryPressure.normal.rawValue)
        default: return false
        }
    }
}

struct MonitorVitals: View {
    let samples: ArraySlice<SystemSample>
    let range: MonitorRange
    let stale: Bool
    let compact: Bool
    @ObservedObject var cursor: MonitorCursor
    @Environment(\.colorScheme) private var scheme

    private func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour().minute().second())
    }

    var body: some View {
        let inspected = cursor.sample.flatMap { selected in samples.first { $0.date == selected.date } }
        let sample = inspected ?? samples.last
        let current = inspected.map { time($0.date) } ?? (stale ? "上次采样" : "当前")
        let peakTitle = "\(range.title)峰值"
        HStack(spacing: compact ? 4 : 10) {
            column("性能指标", current, peakTitle, leading: true)
                .foregroundStyle(inspected == nil ? Color.primary : MonitorInk.teal(scheme))
                .help("峰值按各列独立统计，可能出现在不同时刻。仅统计所选范围内实际采到的数据。")
            ForEach(Vital.allCases, id: \.self) { metric in
                let now = sample.flatMap(metric.value)
                let peak = metric.peak(in: samples)
                let reading = metric.format(now)
                let high = metric.format(peak?.value)
                let when = peak.map { "\n\(peakTitle) \(high)，首次出现在 \(time($0.date))" } ?? ""
                column(metric.rawValue, reading, high, warning: metric.elevated(now), peakWarning: metric.elevated(peak?.value))
                    .help(metric.explanation + when)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(metric.rawValue)
                    .accessibilityValue("\(current) \(reading)，\(peakTitle) \(high)")
                    .accessibilityIdentifier("vital-\(metric.rawValue)")
            }
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.82)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func column(_ name: String, _ reading: String, _ peak: String, leading: Bool = false,
                        warning: Bool = false, peakWarning: Bool = false) -> some View {
        VStack(alignment: leading ? .leading : .trailing, spacing: compact ? 2 : 4) {
            Text(name).font(.callout).foregroundStyle(.secondary)
            Text(reading).font(.system(size: compact ? 13 : 15, weight: .semibold, design: .rounded))
                .foregroundStyle(warning ? Palette.warning(scheme) : Color.primary)
            Text(peak).font(.callout.weight(.medium))
                .foregroundStyle(peakWarning ? Palette.warning(scheme) : Color.secondary)
        }
        .frame(maxWidth: .infinity, alignment: leading ? .leading : .trailing)
        .padding(.bottom, compact ? 7 : 11)
    }
}
