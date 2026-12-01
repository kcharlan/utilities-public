import Foundation

public enum DisplayFormatter {
    /// The menu bar passes a thin space as the separator; other readings keep a full space.
    public static func watts(centi: Int, separator: String = " ") -> String { scaled(centi, divisor: 100, places: 2) + separator + "W" }
    public static func volts(milli: Int) -> String { scaled(milli, divisor: 1000, places: 3) + " V" }
    public static func amps(milli: Int) -> String { scaled(milli, divisor: 1000, places: 3) + " A" }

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
