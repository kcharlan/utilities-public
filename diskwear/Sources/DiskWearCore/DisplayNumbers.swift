import Foundation

// Group only presentation values. SMART counters may exceed UInt64 and must
// never pass through Double or a spreadsheet-style scientific representation.
extension BinaryInteger {
  package var groupedNumber: String {
    IntegerFormatStyle<Self>(locale: Locale(identifier: "en_US")).format(self)
  }
}

extension String {
  package var groupedNumber: String {
    let whole = prefix { $0 != "." }
    guard whole.count > 3, let value = UInt128(whole) else { return self }
    return value.groupedNumber + self[whole.endIndex...]
  }
}
