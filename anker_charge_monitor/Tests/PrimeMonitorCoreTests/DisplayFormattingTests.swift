import Foundation
import Testing
@testable import PrimeMonitorCore

@Test func dayLabelShowsYearOnlyWhenAsked() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let locale = Locale(identifier: "en_US")
    let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 10))!
    #expect(DisplayFormatter.dayLabel(date, showYear: false, calendar: calendar, locale: locale) == "Dec 10")
    #expect(DisplayFormatter.dayLabel(date, showYear: true, calendar: calendar, locale: locale) == "Dec 10, 2026")
    let instant = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 2))!
    calendar.timeZone = TimeZone(identifier: "America/Chicago")!
    #expect(DisplayFormatter.dayLabel(instant, showYear: false, calendar: calendar, locale: locale) == "Dec 31")
}

@Test func formatterShowsFieldResolutionAndNeverMore() {
    #expect(DisplayFormatter.watts(centi: 456) == "4.56 W")
    #expect(DisplayFormatter.watts(centi: 0) == "0.00 W")
    #expect(DisplayFormatter.volts(milli: 12345) == "12.345 V")
    #expect(DisplayFormatter.amps(milli: 20) == "0.020 A")
    #expect(DisplayFormatter.amps(milli: -5) == "-0.005 A")
    #expect(DisplayFormatter.watts(centi: -456) == "-4.56 W")
    #expect(DisplayFormatter.amps(milli: Int.min) == "-9223372036854775.808 A")
}

@Test func hexPadsToTheTypeWidth() {
    #expect(DisplayFormatter.hex(UInt8(0)) == "00" && DisplayFormatter.hex(UInt8(0x0b)) == "0B" && DisplayFormatter.hex(UInt8(0xff)) == "FF")
    #expect(DisplayFormatter.hex(UInt16(0x0a1b)) == "0A1B" && DisplayFormatter.hex(UInt16(0xfeed)) == "FEED")
}
@Test func wattsAcceptsACompactUnitSeparator() {
    #expect(DisplayFormatter.watts(centi: 448, separator: "\u{2009}") == "4.48\u{2009}W")
    #expect(DisplayFormatter.watts(centi: -5, separator: "") == "-0.05W")
}
@Test func menuBarTextSizesRunFromTenToTheSystemMenuBarSize() {
    #expect(MenuBarTextSize.allCases.map(\.pointSize) == [10, 11, 12, 13])
    #expect(MenuBarTextSize.default == .pt13)
}
@Test func ageReadsInWholeUnits() {
    #expect(DisplayFormatter.age(3) == "3 s ago" && DisplayFormatter.age(125) == "2 min ago")
    #expect(DisplayFormatter.age(59.9) == "59 s ago")
    #expect(DisplayFormatter.age(60) == "1 min ago")
}

@Test func historyEnergyAndCompactDurationBoundaries() {
    #expect(DisplayFormatter.energy(centiwattSeconds: 18_000) == "~0.1 Wh")
    #expect(DisplayFormatter.energy(centiwattSeconds: -18_000) == "~-0.1 Wh")
    #expect(DisplayFormatter.energy(centiwattSeconds: 3_582_000) == "~10 Wh")
    #expect(DisplayFormatter.energy(centiwattSeconds: -1) == "~0.0 Wh")
    #expect(DisplayFormatter.shortDuration(seconds: 59.9) == "59 s")
    #expect(DisplayFormatter.shortDuration(seconds: 60) == "1 min")
    #expect(DisplayFormatter.shortDuration(seconds: 3660) == "1 h 1 min")
}
