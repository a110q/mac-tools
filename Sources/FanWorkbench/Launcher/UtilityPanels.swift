import FangxiaAppearance
import SwiftUI

struct CalendarPanel: View {
    @ObservedObject var month: MonthSelection
    let compact: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Namespace private var selection

    private var tint: Color { scheme == .dark ? Color(red: 1, green: 0.49, blue: 0.42) : Color(red: 0.81, green: 0.16, blue: 0.13) }
    private var jade: Color { scheme == .dark ? Color(red: 0.31, green: 0.85, blue: 0.72) : Color(red: 0.0, green: 0.43, blue: 0.35) }

    var body: some View {
        let cal = month.calendar
        HStack(spacing: compact ? 18 : 32) {
            if let selection = month.selected { detail(selection) }
            Divider().frame(height: compact ? 208 : 254)
            VStack(spacing: compact ? 5 : 9) {
                HStack(spacing: 12) {
                    Text("\(String(cal.component(.year, from: month.date))) 年 \(cal.component(.month, from: month.date)) 月")
                        .font(.title3.weight(.semibold))
                    Spacer()
                    Button { month.shift(-1) } label: { Image(systemName: "chevron.left").frame(width: 22, height: 24) }
                        .buttonStyle(GlassPress(height: 28, inset: 3)).help("上个月").accessibilityLabel("上个月").accessibilityIdentifier("calendar-previous")
                    Button("今天") { month.select(.now) }.buttonStyle(GlassPress(height: 28)).accessibilityIdentifier("calendar-today")
                    Button { month.shift(1) } label: { Image(systemName: "chevron.right").frame(width: 22, height: 24) }
                        .buttonStyle(GlassPress(height: 28, inset: 3)).help("下个月").accessibilityLabel("下个月").accessibilityIdentifier("calendar-next")
                }
                .groupedGlass()
                .padding(.horizontal, 8)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 0) {
                    ForEach(Array("一二三四五六日"), id: \.self) { letter in
                        Text(String(letter)).font(.callout.weight(.medium))
                            .foregroundStyle(letter == "六" || letter == "日" ? tint : Color.secondary)
                            .frame(height: compact ? 19 : 24)
                    }
                    ForEach(month.cells) { day in cell(day) }
                }
                .animation(still ? nil : LiquidSpring.slide.animation, value: month.date)
            }
            .frame(maxWidth: 518)
        }
        .onAppear { month.updateToday() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in month.updateToday() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in month.updateToday() }
    }

    private func detail(_ day: CalendarDay) -> some View {
        let art = day.festivalArt
        return VStack(spacing: compact ? 6 : 8) {
            if !art.isEmpty {
                HStack(spacing: 6) {
                    ForEach(art.indices, id: \.self) { index in
                        FestivalArtwork(motif: art[index], size: compact ? 46 : 62)
                    }
                }
            } else if let motif = day.termArt {
                FestivalArtwork(motif: motif, size: compact ? 40 : 54)
            }
            Text(day.id, format: .dateTime.weekday(.wide).locale(Locale(identifier: "zh_CN")))
                .font(.title3.weight(.semibold)).foregroundStyle(tint)
            Text("\(day.day)").font(.system(size: compact ? 70 : 88, weight: .semibold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText(value: Double(day.day)))
                .animation(still ? nil : .snappy(duration: 0.26), value: day.day)
                .background { PrismPulse(tint: tint, trigger: day.id).frame(width: compact ? 128 : 158) }
            Text(day.lunar).font(.body.weight(.medium)).foregroundStyle(.secondary)
            if !day.festivals.isEmpty {
                Text(day.festivals.joined(separator: " · ")).font(.title3.weight(.semibold)).foregroundStyle(tint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let term = day.term {
                HStack(spacing: 4) {
                    if !art.isEmpty, let motif = day.termArt, motif != art.first {
                        FestivalArtwork(motif: motif, size: 15)
                    }
                    Text("节气 · \(term)").fontWeight(.medium).foregroundStyle(jade)
                }
            }
            if let status = day.schedule {
                Text(status.detail).font(.callout.weight(.semibold)).foregroundStyle(status == .off ? tint : Color.primary)
            } else if !HolidaySchedule.includes(day.year) {
                Text("未收录本年调休").font(.caption).foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center).frame(width: compact ? 140 : 174)
    }

    private func cell(_ day: CalendarDay) -> some View {
        let active = day.id == month.date
        let current = day.month == month.selected?.month
        let today = day.id == month.today
        let side: CGFloat = compact ? 22 : 26
        let art = day.captionArt
        let longCaption = day.caption.count >= 5
        let iconSize: CGFloat = compact ? 13 : 16
        let color = !day.festivals.isEmpty ? tint : (day.term == nil ? Color.secondary : jade)
        return Button { month.select(day.id) } label: {
            VStack(spacing: 1) {
                Text(String(day.day)).monospacedDigit().fontWeight(active || today ? .bold : .medium)
                    .frame(width: side, height: side)
                    .foregroundStyle(active ? Color.white : (today ? tint : (current ? Color.primary : Color.secondary)))
                    .background {
                        if active {
                            Circle().fill(Color(red: 0.82, green: 0.15, blue: 0.13))
                                .shadow(color: tint.opacity(opaque || contrast == .increased ? 0 : 0.64), radius: 6)
                                .matchedGeometryEffect(id: "selected-date", in: selection)
                        }
                    }
                    .overlay { if today && !active { Circle().strokeBorder(tint) } }
                    .overlay(alignment: .leading) {
                        if longCaption, let art {
                            FestivalArtwork(motif: art, size: iconSize).offset(x: -iconSize - 1)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if let status = day.schedule {
                            Text(status.rawValue).font(.system(size: 10, weight: .bold))
                                .foregroundStyle(status == .off ? tint : Color.secondary).offset(x: 11, y: 1)
                        }
                    }
                HStack(spacing: 2) {
                    if !longCaption, let art {
                        FestivalArtwork(motif: art, size: iconSize).opacity(current ? 1 : 0.55)
                    }
                    Text(day.caption).font(.system(size: compact ? 10.5 : 11.5, weight: .medium))
                        .foregroundStyle(current ? color : Color.secondary).lineLimit(1).minimumScaleFactor(0.9)
                }.frame(height: iconSize)
            }
            .frame(maxWidth: .infinity).frame(height: compact ? 41 : 49).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(day.summary).accessibilityLabel((today ? "今天，" : "") + day.summary)
        .accessibilityIdentifier("calendar-day-\(day.year)-\(day.month)-\(day.day)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct FocusPanel: View {
    @ObservedObject var timer: FocusTimer
    let compact: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    private var actionTitle: String {
        switch timer.status {
        case .ready: "开始" + timer.kind.rawValue
        case .running: "暂停"
        case .paused: "继续"
        case .done: timer.kind == .focus ? "开始休息" : "开始专注"
        }
    }

    var body: some View {
        let tint = timer.kind == .focus ? Color(red: 0.84, green: 0.18, blue: 0.12) : Palette.accent(scheme)
        let light = timer.kind == .focus ? Utility.focus.colors[0] : MonitorInk.mint
        let diameter: CGFloat = compact ? 204 : 244
        HStack(spacing: compact ? 44 : 68) {
            ZStack {
                DialLens(tint: light).padding(22)
                PrismPulse(tint: light, trigger: timer.status)
                Canvas { context, size in
                    context.translateBy(x: size.width / 2, y: size.height / 2)
                    for i in 0..<60 {
                        let major = i.isMultiple(of: 5)
                        let edge = -size.width / 2 + 9
                        var tick = Path()
                        tick.move(to: CGPoint(x: 0, y: edge))
                        tick.addLine(to: CGPoint(x: 0, y: edge + (major ? 9 : 4)))
                        context.stroke(tick, with: .color(.primary.opacity(major ? 0.68 : 0.32)), lineWidth: major ? 1.6 : 1)
                        context.rotate(by: .degrees(6))
                    }
                }.allowsHitTesting(false).accessibilityHidden(true)
                Circle().stroke(.primary.opacity(0.07), lineWidth: 9)
                Circle().trim(from: 0, to: Double(timer.seconds) / Double(timer.duration * 60))
                    .stroke(AngularGradient(colors: [tint, timer.kind == .focus ? .orange : .cyan, tint], center: .center),
                            style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .shadow(color: light.opacity(opaque || contrast == .increased ? 0 : 0.5), radius: 7)
                    .rotationEffect(.degrees(-90)).animation(still ? nil : .linear(duration: 0.25), value: timer.seconds)
                VStack(spacing: 6) {
                    Text(timer.clock).monospacedDigit().font(.system(size: compact ? 46 : 55, weight: .semibold, design: .rounded))
                        .contentTransition(.numericText(countsDown: true))
                        .animation(still ? nil : .smooth(duration: 0.2), value: timer.seconds)
                    Text(timer.status == .done ? timer.kind.rawValue + "结束" : (timer.status == .paused ? "已暂停" : timer.kind.rawValue))
                        .foregroundStyle(.secondary)
                }
            }.frame(width: diameter, height: diameter)
            VStack(spacing: 22) {
                GlassTabs(title: "计时类型", options: FocusTimer.Kind.allCases,
                          selection: Binding(get: { timer.kind }, set: { timer.configure($0) }), label: { $0.rawValue })
                    .disabled(!timer.editable).accessibilityIdentifier("focus-kind")
                Stepper(value: Binding(get: { timer.duration }, set: { timer.configure(timer.kind, minutes: $0) }), in: 1...90) {
                    Text("\(timer.duration) 分钟").monospacedDigit().font(.title3.weight(.medium))
                }.disabled(!timer.editable)
                HStack(spacing: 12) {
                    Button {
                        if timer.status == .running { timer.pause() } else { timer.start() }
                    } label: {
                        Label(actionTitle, systemImage: timer.status == .running ? "pause.fill" : "play.fill").frame(maxWidth: .infinity)
                    }.buttonStyle(GlassPress(tint: timer.kind == .focus ? Utility.focus.colors[1] : Palette.accent(.light), height: 36))
                        .accessibilityIdentifier("focus-action")
                    Button { timer.reset() } label: { Image(systemName: "arrow.counterclockwise") }
                        .buttonStyle(GlassPress(height: 36, inset: 11))
                        .help("重置计时").accessibilityLabel("重置计时").disabled(timer.status == .ready)
                        .accessibilityIdentifier("focus-reset")
                }.groupedGlass().controlSize(.large)
                Text("本次已完成 \(timer.completed) 轮专注").foregroundStyle(.secondary)
            }.frame(width: 210)
        }
    }
}

struct ScreenActionPanel: View {
    let tool: Utility
    let perform: () -> Void
    var body: some View {
        let lock = tool == .lock
        VStack(spacing: 16) {
            ScreenEmblem(tool: tool)
            Text(lock ? "锁定这台 Mac？" : "让所有显示器变黑 60 秒？").font(.title2.weight(.semibold))
            Text(lock ? "应用会继续运行，返回时需要解锁。" : "键盘和系统快捷键仍然有效。切到其他应用时会自动退出。")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button(action: perform) {
                Label(lock ? "立即锁屏" : "开始清洁", systemImage: lock ? "lock.fill" : "sparkles")
            }.buttonStyle(GlassPress(tint: tool.colors[1], height: 38, inset: 20)).padding(.top, 8)
                .accessibilityIdentifier(lock ? "confirm-lock" : "confirm-clean")
        }
    }
}

private struct ScreenEmblem: View {
    let tool: Utility
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    private final class Entrance: ObservableObject { @Published var entered = false }
    @StateObject private var entrance = Entrance()

    var body: some View {
        let tint = tool.colors[0]
        let appear = !still && !entrance.entered
        ZStack {
            if !opaque && contrast == .standard {
                ForEach(0..<3) { i in
                    let span = CGFloat(96 + 22 * i)
                    Circle().strokeBorder(AngularGradient(colors: [tint, .clear, tint.opacity(0.68), .clear, tint], center: .center), lineWidth: 1)
                        .frame(width: span, height: span)
                        .rotationEffect(.degrees(Double(i) * 58 + (appear ? -120 : 0)))
                        .scaleEffect(appear ? 0.55 : 1)
                        .animation(still ? nil : .smooth(duration: 0.52 + Double(i) * 0.1), value: appear)
                }
            }
            ToolIcon(tool: tool).scaleEffect(appear ? 0.74 : 1)
                .rotationEffect(.degrees(appear && tool == .clean ? -16 : 0))
                .animation(still ? nil : .spring(duration: 0.52, bounce: 0.24), value: appear)
        }
        .frame(width: 144, height: 144).onAppear { entrance.entered = true }
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}
