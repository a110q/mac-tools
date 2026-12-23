import FanCore
import SwiftUI

struct FanReadings: View {
    @ObservedObject var model: WorkbenchModel
    let reading: HardwareReading
    let compact: Bool

    var body: some View {
        let fans = reading.fans
        VStack(spacing: compact ? 10 : 18) {
            if !model.fresh, let last = model.lastRead {
                Text("上次有效读数  \(last.formatted(.dateTime.hour().minute().second()))")
                    .font(.callout.weight(.medium))
            }
            if fans.count == 2 {
                HStack(spacing: 0) {
                    dial(fans[0])
                    temperature
                    dial(fans[1])
                }
            } else if let only = fans.first, fans.count == 1 {
                HStack(spacing: 0) { dial(only); temperature }
            } else {
                temperature
                LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 182 : 220))], spacing: 20) {
                    ForEach(fans) { dial($0) }
                }
            }
        }
        .monospacedDigit()
    }

    private var temperature: some View {
        TemperatureReading(reading: reading, compact: compact, fresh: model.fresh)
            .frame(maxWidth: .infinity)
    }

    private func dial(_ fan: FanReading) -> some View {
        FanDial(fan: fan, target: model.targetLabel(for: fan), fresh: model.fresh, compact: compact)
            .frame(maxWidth: .infinity)
    }
}

private struct TemperatureReading: View {
    let reading: HardwareReading
    let compact: Bool
    let fresh: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let value = reading.cpuTemperature.map { ($0 * 10).rounded() }
        VStack(spacing: compact ? 6 : 9) {
            HStack(spacing: 6) {
                Image(systemName: "cpu").accessibilityHidden(true)
                Text("CPU 最高温度")
            }.font(.body.weight(.medium)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(reading.cpuTemperature?.formatted(.number.precision(.fractionLength(1))) ?? "—")
                    .font(.system(size: compact ? 39 : 50, weight: .medium, design: .rounded))
                    .contentTransition(.numericText(value: value ?? 0))
                    .animation(fresh && !reduced && value != nil ? .easeOut(duration: 0.28) : nil, value: value)
                Text("°C").font(.system(size: compact ? 19 : 24, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Text("macOS 热状态").foregroundStyle(.secondary)
                Text(pressure).fontWeight(.semibold)
                    .foregroundStyle(reading.thermalPressure >= 2 ? Palette.warning(scheme) : .primary)
            }.font(.callout)
        }
        .accessibilityElement(children: .combine)
    }

    private var pressure: String {
        switch reading.thermalPressure {
        case 0: "正常"
        case 1: "升温"
        case 2: "偏高"
        case 3: "过热"
        default: "未知"
        }
    }
}

private struct FanDial: View {
    let fan: FanReading
    let target: String
    let fresh: Bool
    let compact: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let diameter: CGFloat = compact ? 170 : 212
        let color = fresh ? Palette.fan(fan.id, scheme: scheme) : Color.secondary
        let speed = Int(fan.rpm.rounded())
        let fraction = Tachometer.fraction(rpm: fan.rpm, maximum: fan.maximum)
        let rate = RotorMotion.rate(fraction: fraction, fresh: fresh, reduced: reduced)
        let rotorSize: CGFloat = compact ? 22 : 28
        let stopped = fresh && fan.rpm == 0 && (fan.rawMode == 0 || fan.rawMode == 3)
        VStack(spacing: compact ? 6 : 10) {
            ZStack {
                if fresh && fraction != nil {
                    DialLens(tint: color).frame(width: diameter - 62, height: diameter - 62)
                        .mask(LinearGradient(colors: [.white, .clear], startPoint: UnitPoint(x: 0.5, y: 0.86), endPoint: .bottom))
                        .offset(y: diameter * 0.045)
                    PrismPulse(tint: color, trigger: target)
                        .frame(width: diameter - 30, height: diameter - 30).offset(y: diameter * 0.045)
                }
                Tachometer(fraction: fraction, color: color)
                    .animation(rate > 0 ? .easeInOut(duration: 0.42) : nil, value: fraction)
                if rate > 0, let fraction {
                    DialGlint(fraction: fraction, speed: speed)
                }
                VStack(spacing: compact ? 3 : 5) {
                    HStack(spacing: 5) {
                        Rotor(rate: rate, tint: color)
                            .frame(width: rotorSize, height: rotorSize)
                            .allowsHitTesting(false)
                        Text("风扇 \(fan.id + 1)").font(.body.weight(.medium))
                    }
                    Text(speed.formatted()).font(.system(size: compact ? 32 : 40, weight: .semibold, design: .rounded))
                        .contentTransition(.numericText(value: Double(speed)))
                        .animation(fresh && !reduced && speed > 0 ? .easeOut(duration: 0.32) : nil, value: speed)
                    Text(stopped ? "RPM · 停转" : "RPM").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                }
                .offset(y: diameter * 0.055)
                Text(target.hasSuffix(" RPM") ? "目标 \(target)" : target)
                    .font(.callout.weight(.medium))
                    .offset(y: diameter * 0.41)
            }
            .frame(width: diameter, height: diameter * 0.91)
            Text("手动范围  \(range)").font(.callout).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("风扇 \(fan.id + 1)，\(fan.modeName)，\(fresh ? "实际" : "上次")转速 \(speed) RPM，生效目标 \(target)，手动范围 \(range)")
    }

    private var range: String {
        guard let min = fan.minimum, let max = fan.maximum else { return "未知" }
        return "\(min.formatted())–\(max.formatted()) RPM"
    }
}

struct Tachometer: View, Animatable {
    var fraction: Double?
    let color: Color

    nonisolated var animatableData: Double {
        get { fraction ?? 0 }
        set { if fraction != nil { fraction = min(1, max(0, newValue)) } }
    }

    static func fraction(rpm: Double, maximum: Int?) -> Double? {
        guard let maximum, maximum > 0, rpm.isFinite, rpm >= 0 else { return nil }
        return min(1, rpm / Double(maximum))
    }

    var body: some View {
        Canvas { context, size in
            let radius = size.width / 2
            let center = CGPoint(x: radius, y: radius)
            let track = radius - 17
            let style = StrokeStyle(lineWidth: 8, lineCap: .round)
            func angle(_ t: Double) -> Angle { .degrees(140 + 260 * t) }
            func point(_ t: Double, _ distance: CGFloat) -> CGPoint {
                CGPoint(x: center.x + cos(angle(t).radians) * distance,
                        y: center.y + sin(angle(t).radians) * distance)
            }
            func arc(to t: Double) -> Path {
                Path { $0.addArc(center: center, radius: track, startAngle: angle(0), endAngle: angle(t), clockwise: false) }
            }
            context.stroke(arc(to: 1), with: .color(.primary.opacity(0.085)), style: style)
            guard let fraction else { return }
            for i in 0...60 {
                let t = Double(i) / 60
                let major = i.isMultiple(of: 5)
                var tick = Path()
                tick.move(to: point(t, radius - 9))
                tick.addLine(to: point(t, radius - (major ? 1 : 5)))
                let ink = t <= fraction && fraction > 0 ? color : Color.primary.opacity(major ? 0.36 : 0.18)
                context.stroke(tick, with: .color(ink), lineWidth: major ? 1.6 : 1)
            }
            guard fraction > 0 else { return }
            let fill = arc(to: fraction)
            context.stroke(fill, with: .color(color.opacity(0.09)), style: StrokeStyle(lineWidth: 13, lineCap: .round))
            context.stroke(fill, with: .conicGradient(Gradient(colors: [color.opacity(0.62), color, color]),
                                                     center: center, angle: .degrees(132)), style: style)
            let tip = point(fraction, track)
            context.fill(Path(ellipseIn: CGRect(x: tip.x - 5, y: tip.y - 5, width: 10, height: 10)), with: .color(color))
            context.fill(Path(ellipseIn: CGRect(x: tip.x - 2.5, y: tip.y - 2.5, width: 5, height: 5)), with: .color(.white))
        }
        .accessibilityHidden(true)
    }
}

// Start after the gauge settles; the highlight never travels past the measured tip.
private struct DialGlint: View {
    let fraction: Double
    let speed: Int

    var body: some View {
        Color.clear.keyframeAnimator(initialValue: 0.0, trigger: speed) { content, progress in
            content.overlay {
                Canvas { context, size in
                    guard progress > 0, progress < 1 else { return }
                    let radius = size.width / 2
                    let center = CGPoint(x: radius, y: radius)
                    let end = 140 + 260 * fraction * progress
                    let start = max(140, end - 30)
                    var path = Path()
                    path.addArc(center: center, radius: radius - 17, startAngle: .degrees(start),
                                endAngle: .degrees(end), clockwise: false)
                    let light = Gradient(colors: [.clear, .white.opacity(0.6), .clear])
                    func point(_ degrees: Double) -> CGPoint {
                        let angle = Angle.degrees(degrees).radians
                        return CGPoint(x: radius + cos(angle) * (radius - 17), y: radius + sin(angle) * (radius - 17))
                    }
                    context.stroke(path, with: .linearGradient(light, startPoint: point(start), endPoint: point(end)), lineWidth: 5)
                }
            }
        } keyframes: { _ in
            MoveKeyframe(0)
            LinearKeyframe(0, duration: 0.42)
            CubicKeyframe(1, duration: 0.48)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct FanEditor: View {
    @ObservedObject var model: WorkbenchModel
    let fan: FanReading

    private var text: Binding<String> {
        Binding(get: { model.targetInputs[fan.id] ?? "" }, set: { model.editTarget($0, for: fan.id) })
    }

    var body: some View {
        let title = "风扇 \(fan.id + 1)"
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text(title)
                if let min = model.lowerLimit(fan), let max = fan.maximum, min < max {
                    let limits = Double(min)...Double(max)
                    Slider(value: Binding(get: {
                        let number = Int(text.wrappedValue.trimmingCharacters(in: .whitespaces)) ?? min
                        return Double(Swift.min(max, Swift.max(min, number)))
                    }, set: { text.wrappedValue = String(Int($0.rounded())) }), in: limits)
                    .accessibilityLabel("\(title) 自定义转速")
                } else { Spacer() }
                TextField("转速", text: text)
                    .accessibilityLabel("\(title) 自定义输入，单位 RPM")
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 84)
                Text("RPM").foregroundStyle(.secondary)
            }
            if let reason = model.inputProblem(fan) {
                Label(reason, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.red)
            }
        }
        .disabled(!model.canEdit)
    }
}
