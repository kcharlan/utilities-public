import Foundation
import Testing
@testable import PrimeMonitorCore

struct HistoryRangeTests {
    @Test func retentionCoversLeapYearAndMonth() {
        #expect(HistoryPolicy.sessionRetention >= 397 * 86_400)
        #expect(HistoryPolicy.readingRetention == 30 * 86_400)
    }
}

extension HistoryRangeTests {
    var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; return c }
    func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date { utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour))! }
    @Test func rollingWindows() {
        let now = date(2026, 12, 10, 12)
        let day = HistoryRange.day.window(now: now, earliest: nil, calendar: utc)
        let week = HistoryRange.week.window(now: now, earliest: nil, calendar: utc)
        #expect(day.span.start == now.addingTimeInterval(-86_400) && day.span.end == now && day.membership == .overlapping && day.endsNow)
        #expect(week.span.start == now.addingTimeInterval(-7 * 86_400) && week.span.end == now && week.membership == .overlapping && week.endsNow)
    }
    @Test func allKeptHistoryFitsTheData() {
        let now = date(2026, 12, 10, 12)
        for (earliest, expected) in [(nil, now.addingTimeInterval(-HistoryPolicy.sessionRetention)), (now.addingTimeInterval(-30 * 86_400), now.addingTimeInterval(-30 * 86_400)), (now.addingTimeInterval(-7200), now.addingTimeInterval(-86_400)), (now.addingTimeInterval(-500 * 86_400), now.addingTimeInterval(-HistoryPolicy.sessionRetention))] {
            #expect(HistoryRange.all.window(now: now, earliest: earliest, calendar: utc).span.start == expected)
        }
    }
    @Test func monthWindows() {
        let now = date(2026, 12, 3), boundary = date(2026, 12, 1)
        let november = HistoryRange.month(HistoryMonth(year: 2026, month: 11)).window(now: now, earliest: nil, calendar: utc)
        let december = HistoryRange.thisMonth.window(now: now, earliest: nil, calendar: utc)
        #expect(november.span.start == date(2026, 11, 1) && november.span.end == boundary && !november.endsNow)
        #expect(december.span.start == boundary && december.span.end == now && december.membership == .startedWithin(endExclusive: date(2027, 1, 1)) && december.endsNow)
        #expect(HistoryRange.month(HistoryMonth(year: 2024, month: 2)).window(now: now, earliest: nil, calendar: utc).span.duration == 29 * 86_400)
        #expect(HistoryRange.month(HistoryMonth(year: 2026, month: 2)).window(now: now, earliest: nil, calendar: utc).span.duration == 28 * 86_400)
        var chicago = utc; chicago.timeZone = TimeZone(identifier: "America/Chicago")!
        #expect(HistoryRange.month(HistoryMonth(year: 2026, month: 11)).window(now: now, earliest: nil, calendar: chicago).span.duration == 30 * 86_400 + 3600)
    }
    @Test func monthMembership() {
        let now = date(2026, 12, 3), boundary = date(2026, 12, 1), prior = boundary.addingTimeInterval(-1)
        let november = HistoryRange.month(HistoryMonth(year: 2026, month: 11)).window(now: now, earliest: nil, calendar: utc)
        let december = HistoryRange.thisMonth.window(now: now, earliest: nil, calendar: utc)
        #expect(november.contains(started: prior, lastSample: boundary.addingTimeInterval(7200)))
        #expect(!december.contains(started: prior, lastSample: boundary.addingTimeInterval(7200)))
        #expect(december.contains(started: boundary, lastSample: boundary) && !november.contains(started: boundary, lastSample: boundary))
        let week = HistoryRange.week.window(now: now, earliest: nil, calendar: utc)
        #expect(week.contains(started: prior, lastSample: boundary))
        #expect(week.contains(started: boundary, lastSample: boundary))
    }
    @Test func menuMonths() {
        let now = date(2026, 12, 10, 12), earliest = date(2026, 9, 11)
        let nov = HistoryMonth(year: 2026, month: 11), oct = HistoryMonth(year: 2026, month: 10), sep = HistoryMonth(year: 2026, month: 9), jul = HistoryMonth(year: 2026, month: 7)
        #expect(HistoryRange.menuMonths(now: now, earliest: nil, selected: .day, calendar: utc).isEmpty)
        #expect(HistoryRange.menuMonths(now: now, earliest: now, selected: .day, calendar: utc).isEmpty)
        #expect(HistoryRange.menuMonths(now: now, earliest: earliest, selected: .day, calendar: utc) == [nov, oct, sep])
        let capped = HistoryRange.menuMonths(now: now, earliest: date(2023, 1, 1), selected: .day, calendar: utc)
        #expect(capped.count == HistoryPolicy.rangeMenuMonthLimit && capped.first == nov)
        #expect(HistoryRange.menuMonths(now: now, earliest: earliest, selected: .month(jul), calendar: utc) == [nov, oct, sep, jul])
    }
    @Test func deepLinkOrder() {
        let now = date(2026, 12, 10, 12), oct = HistoryMonth(year: 2026, month: 10)
        #expect(HistoryRange.deepLinkOrder(started: date(2026, 12, 2), now: now, calendar: utc) == [.day, .week, .thisMonth, .all])
        #expect(HistoryRange.deepLinkOrder(started: date(2026, 10, 31), now: now, calendar: utc) == [.day, .week, .month(oct), .all])
    }
    @Test func labels() {
        let now = date(2026, 12, 10, 12), earliest = date(2026, 9, 11), locale = Locale(identifier: "en_US")
        let nov = HistoryMonth(year: 2026, month: 11), sep = HistoryMonth(year: 2026, month: 9)
        for (range, label) in [(HistoryRange.day, "Last 24 hours"), (.week, "Last 7 days"), (.all, "All kept history"), (.thisMonth, "December so far"), (.month(nov), "November"), (.month(sep), "September, from Sep 11")] {
            #expect(range.label(now: now, earliest: earliest, calendar: utc, locale: locale) == label)
        }
        #expect(HistoryRange.month(sep).label(now: now, earliest: date(2026, 9, 1), calendar: utc, locale: locale) == "September")
        #expect(HistoryRange.month(nov).label(now: date(2027, 1, 20), earliest: date(2025, 12, 5), calendar: utc, locale: locale) == "November 2026")
        #expect(HistoryRange.month(HistoryMonth(year: 2025, month: 12)).label(now: date(2027, 1, 20), earliest: date(2025, 12, 5), calendar: utc, locale: locale) == "December 2025, from Dec 5")
    }
    @Test func preferences() {
        let nov = HistoryMonth(year: 2026, month: 11)
        for preference in HistoryRangePreference.allCases { #expect(HistoryRange(preference).preference == preference) }
        #expect(HistoryRange.month(nov).preference == nil)
    }
}
