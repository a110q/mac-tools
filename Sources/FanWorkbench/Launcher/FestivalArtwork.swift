import SwiftUI

// Use the full event name, never the shortened grid caption or a fixed civil date.
enum CalendarMotif: Equatable, Sendable {
    case bell, fir, lantern, moon, zongzi, fireworks, candle, ribbon
    case symbol(String, Color)

    static let festivals: [String: Self] = [
        "春节": .lantern, "元宵节": .lantern, "龙抬头": .symbol("cloud.bolt.rain.fill", .blue),
        "上巳节": .symbol("water.waves", .teal), "浴佛节": .symbol("camera.macro", .pink),
        "端午节": .zongzi, "七夕节": .symbol("heart.circle.fill", .pink), "中元节": .candle,
        "中秋节": .moon, "重阳节": .symbol("mountain.2.fill", .orange), "寒衣节": .symbol("tshirt.fill", .indigo),
        "下元节": .moon, "腊八节": .symbol("cup.and.saucer.fill", .orange), "北方小年": .lantern,
        "南方小年": .lantern, "除夕": .fireworks, "清明节": .symbol("leaf.fill", .teal),
        "母亲节": .symbol("camera.macro", .pink), "父亲节": .symbol("mustache.fill", .indigo),
        "感恩节": .symbol("leaf.fill", .orange), "元旦": .symbol("sunrise.fill", .orange),
        "中国人民警察节": .symbol("shield.fill", .blue), "情人节": .symbol("heart.fill", .pink),
        "学雷锋纪念日": .symbol("heart.circle.fill", .red), "妇女节": .symbol("camera.macro", .purple),
        "植树节": .symbol("tree.fill", .green), "消费者权益日": .symbol("checkmark.shield.fill", .teal),
        "世界水日": .symbol("drop.fill", .blue), "愚人节": .symbol("theatermasks.fill", .purple),
        "世界卫生日": .symbol("cross.case.fill", .teal), "全民国家安全教育日": .symbol("lock.shield.fill", .blue),
        "世界地球日": .symbol("globe.asia.australia.fill", .blue), "世界读书日": .symbol("book.fill", .indigo),
        "中国航天日": .symbol("airplane.circle.fill", .blue), "劳动节": .symbol("hammer.fill", .orange),
        "青年节": .symbol("figure.run", .teal), "护士节": .symbol("cross.fill", .pink),
        "国际博物馆日": .symbol("building.columns.fill", .brown), "中国旅游日": .symbol("suitcase.fill", .orange),
        "世界无烟日": .symbol("nosign", .red), "儿童节": .symbol("balloon.fill", .pink),
        "世界环境日": .symbol("leaf.circle.fill", .green), "全国爱眼日": .symbol("eye.fill", .blue),
        "国际禁毒日": .symbol("hand.raised.fill", .red), "建党节": .symbol("flag.fill", .red),
        "七七事变纪念日": .candle, "建军节": .symbol("star.fill", .red),
        "全民健身日": .symbol("figure.run", .orange), "中国医师节": .symbol("stethoscope", .blue),
        "抗战胜利纪念日": .symbol("bird.fill", .secondary), "教师节": .symbol("graduationcap.fill", .indigo),
        "九一八事变纪念日": .candle, "全国爱牙日": .symbol("mouth.fill", .pink), "烈士纪念日": .candle,
        "国庆节": .symbol("flag.fill", .red), "世界粮食日": .symbol("leaf.fill", .orange),
        "程序员节": .symbol("chevron.left.forwardslash.chevron.right", .indigo), "万圣夜": .symbol("moon.stars.fill", .purple),
        "万圣节": .symbol("theatermasks.fill", .orange), "记者节": .symbol("mic.fill", .blue),
        "消防宣传日": .symbol("flame.fill", .orange), "双十一": .symbol("bag.fill", .pink),
        "世界艾滋病日": .ribbon, "国家宪法日": .symbol("book.closed.fill", .indigo),
        "南京大屠杀死难者国家公祭日": .candle, "平安夜": .bell, "圣诞节": .fir, "跨年夜": .fireworks
    ]

    static let terms: [String: Self] = [
        "小寒": .symbol("snowflake", .cyan), "大寒": .symbol("thermometer.snowflake", .blue),
        "立春": .symbol("leaf.fill", .green), "雨水": .symbol("cloud.rain.fill", .blue),
        "惊蛰": .symbol("cloud.bolt.fill", .indigo), "春分": .symbol("camera.macro", .pink),
        "清明": .symbol("leaf.fill", .teal), "谷雨": .symbol("cloud.sun.rain.fill", .teal),
        "立夏": .symbol("sunrise.fill", .orange), "小满": .symbol("leaf.fill", .green),
        "芒种": .symbol("leaf.fill", .orange), "夏至": .symbol("sun.max.fill", .orange),
        "小暑": .symbol("sun.min.fill", .orange), "大暑": .symbol("thermometer.sun.fill", .orange),
        "立秋": .symbol("leaf.fill", .orange), "处暑": .symbol("sunset.fill", .orange),
        "白露": .symbol("drop.fill", .cyan), "秋分": .symbol("leaf.fill", .red),
        "寒露": .symbol("drop.fill", .blue), "霜降": .symbol("snowflake", .cyan),
        "立冬": .symbol("wind", .teal), "小雪": .symbol("snowflake", .cyan),
        "大雪": .symbol("cloud.snow.fill", .blue), "冬至": .symbol("moon.stars.fill", .indigo)
    ]
}

extension CalendarDay {
    var festivalArt: [CalendarMotif] { festivals.compactMap { CalendarMotif.festivals[$0] } }
    var termArt: CalendarMotif? { term.flatMap { CalendarMotif.terms[$0] } }
    var captionArt: CalendarMotif? { festivalArt.first ?? termArt }
}

struct FestivalArtwork: View {
    let motif: CalendarMotif
    let size: CGFloat

    var body: some View {
        Group {
            if case let .symbol(name, tint) = motif {
                Image(systemName: name).resizable().scaledToFit().foregroundStyle(tint.gradient)
                    .padding(size * 0.06)
            } else {
                Canvas { context, bounds in
                    context.scaleBy(x: bounds.width / 64, y: bounds.height / 64)
                    motif.draw(in: context, small: bounds.width < 24)
                }
            }
        }
        .frame(width: size, height: size).accessibilityHidden(true).allowsHitTesting(false)
    }
}

private extension CalendarMotif {
    func draw(in context: GraphicsContext, small: Bool) {
        let gold = Color(red: 1, green: 0.75, blue: 0.12)
        let cherry = Color(red: 0.88, green: 0.08, blue: 0.16)
        let pine = Color(red: 0.01, green: 0.45, blue: 0.29)
        func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: Color) {
            context.fill(Path(ellipseIn: CGRect(x: x-r, y: y-r, width: 2*r, height: 2*r)), with: .color(color))
        }
        func fill(_ path: Path, _ light: Color, _ shade: Color) {
            let box = path.boundingRect
            context.fill(path, with: .linearGradient(Gradient(colors: [light, shade]),
                         startPoint: box.origin, endPoint: CGPoint(x: box.maxX, y: box.maxY)))
        }
        func line(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ width: CGFloat) {
            var path = Path()
            path.move(to: a); path.addLine(to: b)
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        func star(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
            var path = Path()
            for i in 0..<10 {
                let angle = CGFloat(i) * .pi / 5
                let r = i.isMultiple(of: 2) ? radius : radius * 0.48
                let pt = CGPoint(x: x + sin(angle)*r, y: y - cos(angle)*r)
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            fill(path, .yellow, .orange)
        }
        switch self {
        case .bell:
            dot(32, 53, 7, .brown)
            var bell = Path()
            bell.move(to: CGPoint(x: 8, y: 49))
            bell.addCurve(to: CGPoint(x: 32, y: 13), control1: CGPoint(x: 22, y: 39), control2: CGPoint(x: 7, y: 15))
            bell.addCurve(to: CGPoint(x: 56, y: 49), control1: CGPoint(x: 57, y: 15), control2: CGPoint(x: 42, y: 39))
            bell.closeSubpath()
            fill(bell, .yellow, .orange)
            line(.init(x: 9, y: 49), .init(x: 55, y: 49), gold, 7)
            for sign: CGFloat in [-1, 1] {
                var bow = Path()
                bow.move(to: .init(x: 32, y: 14))
                bow.addCurve(to: .init(x: 32, y: 17), control1: .init(x: 32 + sign*25, y: -13),
                             control2: .init(x: 32 + sign*28, y: 34))
                fill(bow, .red, cherry)
            }
            dot(32, 15, 5, cherry)
            if !small { line(.init(x: 22, y: 27), .init(x: 20, y: 36), .white.opacity(0.8), 3); star(55, 26, 6) }
        case .fir:
            line(.init(x: 32, y: 50), .init(x: 32, y: 59), .brown, 9)
            for (y, w): (CGFloat, CGFloat) in [(53, 27), (40, 22), (28, 16)] {
                var tier = Path()
                tier.move(to: .init(x: 32, y: y-w-4))
                tier.addLine(to: .init(x: 32-w, y: y-2))
                tier.addQuadCurve(to: .init(x: 32+w, y: y-2), control: .init(x: 32, y: y+6))
                fill(tier, .mint, pine)
            }
            star(32, 10, 10)
            dot(26, 31, 3.5, cherry); dot(41, 45, 3.5, .red); dot(20, 46, 3, gold)
            if !small { dot(37, 25, 2, gold); dot(31, 41, 2, .white); star(53, 18, 5); dot(9, 30, 2, pine) }
        case .lantern:
            line(.init(x: 32, y: 47), .init(x: 32, y: 60), cherry, 7)
            fill(Path(ellipseIn: .init(x: 4, y: 9, width: 56, height: 42)), .red, cherry)
            context.stroke(Path(ellipseIn: .init(x: 19, y: 9, width: 26, height: 42)), with: .color(gold), lineWidth: 2)
            for y: CGFloat in [9, 50] { line(.init(x: 22, y: y), .init(x: 42, y: y), gold, 7) }
            if !small { star(32, 30, 9) }
        case .moon:
            fill(Path(ellipseIn: .init(x: 8, y: 5, width: 49, height: 49)), .yellow, .orange)
            dot(21, 22, 5, gold); dot(34, 16, 3, gold)
            line(.init(x: 29, y: 43), .init(x: 59, y: 43), .teal, 7)
            line(.init(x: 15, y: 52), .init(x: 46, y: 52), .mint, 6)
            if !small { star(7, 36, 5); star(55, 9, 6) }
        case .zongzi:
            var leaf = Path()
            leaf.move(to: .init(x: 26, y: 9))
            leaf.addQuadCurve(to: .init(x: 38, y: 9), control: .init(x: 32, y: 1))
            leaf.addQuadCurve(to: .init(x: 58, y: 47), control: .init(x: 56, y: 37))
            leaf.addCurve(to: .init(x: 6, y: 47), control1: .init(x: 62, y: 62), control2: .init(x: 2, y: 62))
            leaf.addQuadCurve(to: .init(x: 26, y: 9), control: .init(x: 8, y: 37))
            fill(leaf, .green, pine)
            line(.init(x: 17, y: 26), .init(x: 48, y: 54), gold, 4)
            line(.init(x: 47, y: 25), .init(x: 14, y: 54), gold, 4)
            dot(32, 40, 5, .yellow)
        case .fireworks:
            for i in 0..<12 {
                let angle = CGFloat(i) * .pi / 6
                func point(_ r: CGFloat) -> CGPoint { .init(x: 32 + r*sin(angle), y: 32 + r*cos(angle)) }
                line(point(13), point(i.isMultiple(of: 2) ? 28 : 23), i.isMultiple(of: 2) ? cherry : gold, small ? 6 : 4)
            }
            star(32, 32, 9)
            if !small { star(8, 9, 6); star(55, 53, 6) }
        case .ribbon:
            var loop = Path()
            loop.move(to: .init(x: 49, y: 58))
            loop.addCurve(to: .init(x: 32, y: 8), control1: .init(x: 39, y: 45), control2: .init(x: 1, y: 8))
            loop.addCurve(to: .init(x: 15, y: 58), control1: .init(x: 63, y: 8), control2: .init(x: 25, y: 45))
            context.stroke(loop, with: .color(cherry), lineWidth: 10)
            line(.init(x: 39, y: 28), .init(x: 25, y: 46), .red, 10)
        case .candle:
            var flame = Path()
            flame.move(to: .init(x: 34, y: 2))
            flame.addCurve(to: .init(x: 34, y: 2), control1: .init(x: 4, y: 35), control2: .init(x: 58, y: 35))
            fill(flame, gold, .orange)
            fill(Path(roundedRect: .init(x: 21, y: 28, width: 22, height: 29), cornerRadius: 4),
                 Color(white: 0.84), Color(white: 0.48))
            line(.init(x: 13, y: 58), .init(x: 51, y: 58), .secondary, 5)
        case .symbol: break
        }
    }
}
