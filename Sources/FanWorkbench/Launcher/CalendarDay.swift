import Foundation

enum HolidaySchedule: String {
    case off = "休", work = "班"

    var detail: String { self == .off ? "假期休息" : "调休上班" }

    // 国办发明电〔2023〕7号、〔2024〕12号、〔2025〕7号、〔2026〕10号。
    // MMDD comparisons also work for holidays that cross a month boundary.
    private static let holidays: [Int: [ClosedRange<Int>]] = [
        2024: [101...101, 210...217, 404...406, 501...505, 608...610, 915...917, 1001...1007],
        2025: [101...101, 128...204, 404...406, 501...505, 531...602, 1001...1008],
        2026: [101...103, 215...223, 404...406, 501...505, 619...621, 925...927, 1001...1007],
        2027: [101...103, 205...213, 403...405, 501...505, 609...609, 915...915, 1001...1007]
    ]
    private static let shifts: [Int: Set<Int>] = [
        2024: [204, 218, 407, 428, 511, 914, 929, 1012],
        2025: [126, 208, 427, 928, 1011],
        2026: [104, 214, 228, 509, 920, 1010],
        2027: [131, 214, 508, 926, 1009]
    ]

    static func includes(_ year: Int) -> Bool { holidays[year] != nil }

    static func status(year: Int, monthDay: Int) -> Self? {
        if shifts[year]?.contains(monthDay) == true { return .work }
        if holidays[year]?.contains(where: { $0.contains(monthDay) }) == true { return .off }
        return nil
    }
}

struct CalendarDay: Identifiable {
    let id: Date
    let year: Int
    let month: Int
    let day: Int
    let lunar: String
    let lunarCaption: String
    let festivals: [String]
    let term: String?
    let schedule: HolidaySchedule?

    var caption: String {
        if let festival = festivals.first { return Self.shortNames[festival] ?? festival }
        return term ?? lunarCaption
    }

    var summary: String {
        (["\(year)年\(month)月\(day)日", lunar] + festivals + [term, schedule?.detail].compactMap { $0 })
            .filter { !$0.isEmpty }.joined(separator: "，")
    }

    init(date: Date, calendar: Calendar) {
        id = date
        let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: date)
        year = parts.year ?? 0
        month = parts.month ?? 0
        day = parts.day ?? 0
        schedule = HolidaySchedule.status(year: year, monthDay: month * 100 + day)
        term = SolarTerms.name(year: year, month: month, day: day)

        // Use the displayed civil date at noon in China, even when the Mac is abroad.
        let chinaDate = Self.gregorian.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
        let chinese = Self.chineseDate(chinaDate)
        lunar = chinese.full
        lunarCaption = chinese.short
        var events = chinese.festivals
        if term == "清明" { events.append("清明节") }
        if let name = Self.fixed[month * 100 + day] { events.append(name) }
        switch (month, parts.weekday, (day - 1) / 7 + 1) {
        case (5, 1, 2): events.append("母亲节")
        case (6, 1, 3): events.append("父亲节")
        case (11, 5, 4): events.append("感恩节")
        default: break
        }
        festivals = events
    }

    private static let gregorian = inChina(.gregorian)
    private static let chinese = inChina(.chinese)

    private static func inChina(_ identifier: Calendar.Identifier) -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return calendar
    }

    private static let months = ["正", "二", "三", "四", "五", "六", "七", "八", "九", "十", "冬", "腊"]
    private static let digits = ["十", "一", "二", "三", "四", "五", "六", "七", "八", "九"]

    private static func chineseDate(_ date: Date?) -> (full: String, short: String, festivals: [String]) {
        guard let date else { return ("", "", []) }
        let parts = chinese.dateComponents([.month, .day, .isLeapMonth], from: date)
        guard let month = parts.month, (1...12).contains(month), let day = parts.day, (1...30).contains(day) else {
            return ("", "", [])
        }
        let leap = parts.isLeapMonth == true
        let monthName = (leap ? "闰" : "") + months[month - 1] + "月"
        let prefix = day <= 10 ? "初" : (day < 20 ? "十" : (day == 20 ? "二" : (day == 30 ? "三" : "廿")))
        let dayName = prefix + digits[day % 10]
        var events: [String] = []
        if !leap, let name = traditional[month * 100 + day] { events.append(name) }
        if month == 12, day >= 29, let tomorrow = gregorian.date(byAdding: .day, value: 1, to: date),
           chinese.component(.month, from: tomorrow) == 1 { events.append("除夕") }
        return ("农历" + monthName + dayName, day == 1 ? monthName : dayName, events)
    }

    private static let traditional = [
        101: "春节", 115: "元宵节", 202: "龙抬头", 303: "上巳节", 408: "浴佛节", 505: "端午节",
        707: "七夕节", 715: "中元节", 815: "中秋节", 909: "重阳节", 1001: "寒衣节", 1015: "下元节",
        1208: "腊八节", 1223: "北方小年", 1224: "南方小年"
    ]
    private static let fixed = [
        101: "元旦", 110: "中国人民警察节", 214: "情人节", 305: "学雷锋纪念日", 308: "妇女节", 312: "植树节",
        315: "消费者权益日", 322: "世界水日", 401: "愚人节", 407: "世界卫生日", 415: "全民国家安全教育日",
        422: "世界地球日", 423: "世界读书日", 424: "中国航天日", 501: "劳动节", 504: "青年节",
        512: "护士节", 518: "国际博物馆日", 519: "中国旅游日", 531: "世界无烟日", 601: "儿童节",
        605: "世界环境日", 606: "全国爱眼日", 626: "国际禁毒日", 701: "建党节", 707: "七七事变纪念日",
        801: "建军节", 808: "全民健身日", 819: "中国医师节", 903: "抗战胜利纪念日", 910: "教师节",
        918: "九一八事变纪念日", 920: "全国爱牙日", 930: "烈士纪念日", 1001: "国庆节", 1016: "世界粮食日",
        1024: "程序员节", 1031: "万圣夜", 1101: "万圣节", 1108: "记者节", 1109: "消防宣传日",
        1111: "双十一", 1201: "世界艾滋病日", 1204: "国家宪法日", 1213: "南京大屠杀死难者国家公祭日",
        1224: "平安夜", 1225: "圣诞节", 1231: "跨年夜"
    ]
    private static let shortNames = [
        "中国人民警察节": "警察节", "学雷锋纪念日": "学雷锋日", "消费者权益日": "消费者日", "世界卫生日": "卫生日",
        "全民国家安全教育日": "安全教育日", "世界地球日": "地球日", "世界读书日": "读书日", "中国航天日": "航天日",
        "国际博物馆日": "博物馆日", "中国旅游日": "旅游日", "世界无烟日": "无烟日", "世界环境日": "环境日",
        "全国爱眼日": "爱眼日", "国际禁毒日": "禁毒日", "七七事变纪念日": "七七事变", "全民健身日": "健身日",
        "中国医师节": "医师节", "抗战胜利纪念日": "抗战胜利", "九一八事变纪念日": "九一八", "全国爱牙日": "爱牙日",
        "烈士纪念日": "纪念烈士", "世界粮食日": "粮食日", "消防宣传日": "消防日", "世界艾滋病日": "艾滋病日",
        "国家宪法日": "宪法日", "南京大屠杀死难者国家公祭日": "公祭日"
    ]
}

extension SolarTerms {
    static func name(year: Int, month: Int, day: Int) -> String? {
        guard days.indices.contains(year - firstYear), (1...12).contains(month) else { return nil }
        let index = (month - 1) * 2 + (day <= 15 ? 0 : 1)
        return days[year - firstYear][index] == day ? names[index] : nil
    }
}
