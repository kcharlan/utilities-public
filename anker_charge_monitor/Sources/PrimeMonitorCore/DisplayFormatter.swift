import Foundation

public enum DisplayFormatter {
    public static func dayLabel(_ date: Date, showYear: Bool, calendar: Calendar, locale: Locale) -> String {
        var style = Date.FormatStyle().month(.abbreviated).day().locale(locale)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        if showYear { style = style.year() }
        return date.formatted(style)
    }
    /// The menu bar passes a thin space as the separator; other readings keep a full space.
    public static func watts(centi: Int, separator: String = " ") -> String { scaled(centi, divisor: 100, places: 2) + separator + "W" }
    public static func volts(milli: Int) -> String { scaled(milli, divisor: 1000, places: 3) + " V" }
    public static func amps(milli: Int) -> String { scaled(milli, divisor: 1000, places: 3) + " A" }

    public static func energy(centiwattSeconds: Double) -> String {
        let wh = centiwattSeconds / 360_000
        let tenths = (wh * 10).rounded()
        if abs(tenths) < 100 {
            let value = tenths == 0 ? 0 : tenths / 10
            return "~" + String(format: "%.1f", value) + " Wh"
        }
        return "~" + String(format: "%.0f", wh.rounded()) + " Wh"
    }

    public static func shortDuration(seconds: TimeInterval) -> String {
        let whole = seconds.isFinite ? max(0, min(seconds.rounded(.down), Double(Int.max / 2))) : 0
        let count = Int(whole)
        if count < 60 { return "\(count) s" }
        let minutes = count / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60, remainder = minutes % 60
        return remainder == 0 ? "\(hours) h" : "\(hours) h \(remainder) min"
    }

    public static func duration(seconds: Int) -> String {
        let seconds = max(0, seconds)
        if seconds < 60 { return "\(seconds) second\(seconds == 1 ? "" : "s")" }
        let minutes = seconds / 60, remainder = seconds % 60
        if remainder == 0 { return "\(minutes) minute\(minutes == 1 ? "" : "s")" }
        return "\(minutes) min \(remainder) s"
    }

    public static func doneAge(_ seconds: TimeInterval) -> String {
        let whole = seconds.isFinite ? max(0, min(seconds.rounded(.down), Double(Int.max / 2))) : 0
        let minutes = Int(whole) / 60
        if minutes == 0 { return "Done just now" }
        if minutes < 60 { return "Done \(minutes) min" }
        let hours = minutes / 60, remainder = minutes % 60
        return remainder == 0 ? "Done \(hours) h" : "Done \(hours) h \(remainder) min"
    }

    private static func scaled(_ value: Int, divisor: UInt, places: Int) -> String {
        let magnitude = value.magnitude
        let fraction = String(magnitude % divisor)
        return (value < 0 ? "-" : "") + String(magnitude / divisor) + "."
            + String(repeating: "0", count: places - fraction.count) + fraction
    }

    /// Uppercase hexadecimal padded to the type's full width, without a prefix.
    public static func hex(_ value: some FixedWidthInteger) -> String {
        let digits = String(value, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, value.bitWidth / 4 - digits.count)) + digits
    }

    public static func age(_ seconds: TimeInterval) -> String {
        let whole = seconds.isFinite ? max(0, seconds.rounded(.down)) : 0
        // Clamp before converting, including TimeInterval values outside Int's range.
        let count = whole >= Double(Int.max) ? Int.max : Int(whole)
        return count < 60 ? "\(count) s ago" : "\(count / 60) min ago"
    }
}
