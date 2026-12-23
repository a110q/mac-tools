import AppKit
import Testing
@testable import FanWorkbench

struct CalendarTests {
    @Test @MainActor func artworkMatchesEveryEvent() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 8 * 3600))
        let start = try #require(calendar.date(from: DateComponents(year: 2025, month: 1, day: 1)))
        var events = Set<String>()
        for i in 0..<730 {
            let date = try #require(calendar.date(byAdding: .day, value: i, to: start))
            let item = CalendarDay(date: date, calendar: calendar)
            events.formUnion(item.festivals)
            #expect(item.festivalArt.count == item.festivals.count)
            #expect((item.termArt != nil) == (item.term != nil))
            #expect((item.captionArt == nil) == (item.festivals.isEmpty && item.term == nil))
        }
        #expect(events == Set(CalendarMotif.festivals.keys))
        #expect(Set(SolarTerms.names) == Set(CalendarMotif.terms.keys))
        for motif in Array(CalendarMotif.festivals.values) + CalendarMotif.terms.values {
            if case let .symbol(name, _) = motif {
                #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
            }
        }
        #expect(try day(2026, 12, 24).captionArt == .bell)
        #expect(try day(2026, 12, 25).captionArt == .fir)
        #expect(try day(2026, 12, 13).captionArt == .candle)
        let double = try day(2020, 10, 1)
        #expect(double.captionArt == .moon && double.festivalArt.count == 2)
        #expect(try day(2026, 6, 19).captionArt == .zongzi)
    }

    private func day(_ year: Int, _ month: Int, _ day: Int, offset: Int = 8) throws -> CalendarDay {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: offset * 3600))
        let date = try #require(calendar.date(from: DateComponents(year: year, month: month, day: day)))
        return CalendarDay(date: date, calendar: calendar)
    }

    @Test func novemberGridAndMovingFestivals() throws {
        #expect(try day(2026, 11, 17).lunar == "农历十月初九")
        #expect(try day(2026, 11, 9).festivals == ["寒衣节", "消防宣传日"])
        #expect(try day(2026, 11, 7).caption == "立冬")
        #expect(try day(2026, 11, 22).term == "小雪")
        #expect(try day(2026, 11, 26).caption == "感恩节")
        #expect(try day(2026, 5, 10).caption == "母亲节")
        let june = try day(2026, 6, 21)
        #expect(june.term == "夏至" && june.festivals == ["父亲节"])
        #expect(june.summary.contains("夏至") && june.summary.contains("父亲节"))
    }

    @Test func lunarYearsLeapMonthAndFestivalCollisions() throws {
        for offset in [-8, 8, 13] {
            #expect(try day(2026, 2, 17, offset: offset).caption == "春节")
            #expect(try day(2026, 2, 16, offset: offset).caption == "除夕")
        }
        #expect(try day(2024, 2, 9).caption == "除夕")
        #expect(try day(2025, 7, 25).lunar == "农历闰六月初一")
        #expect(try day(2023, 3, 23).festivals.isEmpty) // leap second month, not another 龙抬头
        #expect(try day(2020, 10, 1).festivals == ["中秋节", "国庆节"])
        #expect(try day(2026, 4, 5).caption == "清明节")
        #expect(try day(2026, 6, 19).caption == "端午节")
        #expect(try day(2026, 9, 25).caption == "中秋节")
    }

    @Test func publishedScheduleIsDistinctFromCelebrations() throws {
        let saturday = try day(2026, 2, 14)
        #expect(saturday.schedule == .work && saturday.caption == "情人节")
        #expect(try day(2024, 2, 9).schedule == nil)
        #expect(try day(2025, 2, 4).schedule == .off)
        #expect(try day(2025, 2, 5).schedule == nil)
        #expect(try day(2026, 2, 23).schedule == .off)
        #expect(try day(2026, 9, 20).schedule == .work)
        #expect(try day(2026, 12, 25).schedule == nil)
        #expect(try day(2027, 1, 31).schedule == .work)
        #expect(try day(2027, 2, 6).schedule == .off)
        #expect(try day(2027, 6, 10).schedule == nil)
        #expect(try day(2028, 1, 1).schedule == nil)
        #expect(!HolidaySchedule.includes(2028))
    }

    @Test func solarTermTableAndBoundaries() {
        #expect(SolarTerms.days.count == 200)
        for (index, row) in SolarTerms.days.enumerated() {
            #expect(row.count == 24)
            for (term, date) in row.enumerated() {
                #expect(SolarTerms.name(year: index + 1901, month: term / 2 + 1, day: Int(date)) == SolarTerms.names[term])
            }
        }
        #expect(SolarTerms.name(year: 1900, month: 1, day: 6) == nil)
        #expect(SolarTerms.name(year: 2101, month: 12, day: 22) == nil)
    }
}
