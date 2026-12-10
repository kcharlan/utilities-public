import Foundation

public struct HistoryMonth: Hashable, Comparable, Sendable {
    public let year: Int
    public let month: Int
    public init(year: Int, month: Int) { self.year = year; self.month = month }
    public init(containing date: Date, calendar: Calendar) {
        let parts = calendar.dateComponents([.year, .month], from: date)
        self.init(year: parts.year ?? 1, month: parts.month ?? 1)
    }
    public static func < (lhs: Self, rhs: Self) -> Bool { (lhs.year, lhs.month) < (rhs.year, rhs.month) }
    public var next: Self { month >= 12 ? Self(year: year + 1, month: 1) : Self(year: year, month: month + 1) }
    public var previous: Self { month <= 1 ? Self(year: year - 1, month: 12) : Self(year: year, month: month - 1) }
    public func start(calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? .distantPast
    }
}

public struct HistoryWindow: Equatable, Sendable {
    public enum Membership: Equatable, Sendable { case overlapping, startedWithin(endExclusive: Date) }
    public let span: DateInterval
    public let membership: Membership
    public let endsNow: Bool
    public static func overlapping(_ span: DateInterval) -> Self { Self(span: span, membership: .overlapping, endsNow: false) }
    public func contains(started: Date, lastSample: Date) -> Bool {
        switch membership {
        case .overlapping: started <= span.end && lastSample >= span.start
        case .startedWithin(let end): started >= span.start && started < end
        }
    }
}

public enum HistoryRangePreference: String, Codable, CaseIterable, Sendable { case day, week, thisMonth, all }
public enum HistoryRange: Hashable, Sendable {
    case day, week, thisMonth, month(HistoryMonth), all
    public init(_ preference: HistoryRangePreference) {
        switch preference { case .day: self = .day; case .week: self = .week; case .thisMonth: self = .thisMonth; case .all: self = .all }
    }
    public var preference: HistoryRangePreference? {
        switch self { case .day: .day; case .week: .week; case .thisMonth: .thisMonth; case .all: .all; case .month: nil }
    }
    public func window(now: Date, earliest: Date?, calendar: Calendar) -> HistoryWindow {
        switch self {
        case .day, .week, .all:
            let start: Date
            switch self {
            case .day: start = now.addingTimeInterval(-86_400)
            case .week: start = now.addingTimeInterval(-7 * 86_400)
            default:
                let oldest = now.addingTimeInterval(-HistoryPolicy.sessionRetention)
                start = max(oldest, min(earliest ?? oldest, now.addingTimeInterval(-86_400)))
            }
            return HistoryWindow(span: DateInterval(start: start, end: now), membership: .overlapping, endsNow: true)
        case .thisMonth, .month:
            let month: HistoryMonth
            if case .month(let selected) = self { month = selected } else { month = HistoryMonth(containing: now, calendar: calendar) }
            let actualStart = month.start(calendar: calendar)
            let end = calendar.dateInterval(of: .month, for: actualStart)?.end ?? now
            let start = min(actualStart, now)
            let visibleEnd = max(start, min(end, now))
            return HistoryWindow(span: DateInterval(start: start, end: visibleEnd), membership: .startedWithin(endExclusive: end), endsNow: visibleEnd == now)
        }
    }
    public static func menuMonths(now: Date, earliest: Date?, selected: HistoryRange, calendar: Calendar) -> [HistoryMonth] {
        let current = HistoryMonth(containing: now, calendar: calendar)
        var result: [HistoryMonth] = []
        if let earliest {
            let oldest = HistoryMonth(containing: earliest, calendar: calendar)
            var month = current.previous
            while month >= oldest && result.count < HistoryPolicy.rangeMenuMonthLimit { result.append(month); month = month.previous }
        }
        if case .month(let month) = selected, month < current, !result.contains(month) { result.append(month); result.sort(by: >) }
        return result
    }
    public static func deepLinkOrder(started: Date, now: Date, calendar: Calendar) -> [HistoryRange] {
        let month = HistoryMonth(containing: started, calendar: calendar)
        return [.day, .week, month == HistoryMonth(containing: now, calendar: calendar) ? .thisMonth : .month(month), .all]
    }
    public func label(now: Date, earliest: Date?, calendar: Calendar, locale: Locale) -> String {
        switch self {
        case .day: return "Last 24 hours"
        case .week: return "Last 7 days"
        case .all: return "All kept history"
        case .thisMonth, .month:
            let month: HistoryMonth
            if case .month(let selected) = self { month = selected } else { month = HistoryMonth(containing: now, calendar: calendar) }
            var style = Date.FormatStyle().month(.wide).locale(locale)
            style.calendar = calendar; style.timeZone = calendar.timeZone
            var result = month.start(calendar: calendar).formatted(style)
            if case .thisMonth = self { return result + " so far" }
            if month.year != HistoryMonth(containing: now, calendar: calendar).year { result += " \(month.year)" }
            if let earliest, HistoryMonth(containing: earliest, calendar: calendar) == month, calendar.component(.day, from: earliest) != 1 {
                result += ", from " + DisplayFormatter.dayLabel(earliest, showYear: false, calendar: calendar, locale: locale)
            }
            return result
        }
    }
}
