import Testing

@testable import TripwireCore

@Test func intervalBoundariesAndUnits() {
  #expect(Interval(seconds: 59) == nil)
  #expect(Interval(seconds: 61) == nil)
  #expect(Interval(seconds: 365 * 86400) != nil)
  #expect(Interval(count: Int.max, unit: .days) == nil)
  #expect(Interval(count: 0, unit: .minutes) == nil)
  #expect(Interval(seconds: 7200)?.parts.unit == .hours)
  #expect(Interval(seconds: 86400)?.phrase == "every day")
}
