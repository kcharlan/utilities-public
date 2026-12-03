public enum IntervalUnit: String, CaseIterable, Sendable { case minutes, hours, days }
public struct Interval: Equatable, Sendable {
  public let seconds: Int
  public static let range = 60...(365 * 86_400)
  public init?(count: Int, unit: IntervalUnit) {
    guard count > 0 else { return nil }
    let multiplier =
      switch unit {
      case .minutes: 60
      case .hours: 3_600
      case .days: 86_400
      }
    let (value, overflow) = count.multipliedReportingOverflow(by: multiplier)
    guard !overflow else { return nil }
    self.init(seconds: value)
  }
  public init?(seconds: Int) {
    guard Self.range.contains(seconds), seconds % 60 == 0 else { return nil }
    self.seconds = seconds
  }
  public var parts: (count: Int, unit: IntervalUnit) {
    if seconds % 86_400 == 0 { return (seconds / 86_400, .days) }
    if seconds % 3_600 == 0 { return (seconds / 3_600, .hours) }
    return (seconds / 60, .minutes)
  }
  public var phrase: String {
    let (count, unit) = parts
    return count == 1 ? "every \(unit.rawValue.dropLast())" : "every \(count) \(unit.rawValue)"
  }
}
