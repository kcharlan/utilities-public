import DiskWearCore
import Foundation

private let invalid = Fault("Unexpected workbook layout, relationship or cell.")

private final class Element {
  let name: String
  let attributes: [String: String]
  var text = ""
  var children = [Element]()
  init(_ name: String, _ attributes: [String: String] = [:]) {
    self.name = name
    self.attributes = attributes
  }
  func all(_ name: String) -> [Element] { children.filter { $0.name == name } }
  func one(_ name: String) throws -> Element {
    let matches = all(name)
    guard matches.count == 1 else { throw invalid }
    return matches[0]
  }
}

// Cap nesting and node count as well as the process output. Reject DTDs before parsing.
private final class Reader: NSObject, XMLParserDelegate {
  private var stack = [Element("document")]
  private var nodes = 0

  static func member(_ file: URL, _ path: String, _ root: String) throws -> Element {
    let output = try Command().run("/usr/bin/unzip", ["-p", file.path, "xl/" + path])
    guard output.status == 0, output.stderr.isEmpty, !output.stdout.contains(0),
      let xml = String(data: output.stdout, encoding: .utf8), !xml.contains("<!DOCTYPE")
    else { throw invalid }
    let reader = Reader()
    let parser = XMLParser(data: output.stdout)
    parser.shouldResolveExternalEntities = false
    parser.externalEntityResolvingPolicy = .never
    parser.delegate = reader
    guard parser.parse(), reader.stack.count == 1 else { throw invalid }
    return try reader.stack[0].one(root)
  }

  func parser(
    _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
    qualifiedName: String?, attributes: [String: String]
  ) {
    nodes += 1
    guard nodes <= 50000, stack.count < 40 else {
      parser.abortParsing()
      return
    }
    let child = Element(name, attributes)
    stack.last?.children.append(child)
    stack.append(child)
  }
  func parser(_ parser: XMLParser, foundCharacters text: String) { stack.last?.text.append(text) }
  func parser(_ parser: XMLParser, foundCDATA data: Data) {
    guard let text = String(data: data, encoding: .utf8) else {
      parser.abortParsing()
      return
    }
    stack.last?.text.append(text)
  }
  func parser(
    _ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?
  ) {
    guard stack.count > 1 else {
      parser.abortParsing()
      return
    }
    stack.removeLast()
  }
}

struct Workbook {
  private static let headers = [
    "Start Date", "End Date", "Start Data Units", "End Data Units",
    "Start TBW (TB)", "End TBW (TB)", "Days", "Data Units Written", "TB Written",
    "Avg Per Day (TB)", "Avg Per Day (GB)", "Notes",
  ]
  private static let columns = Array("ABCDEFGHIJKL").map(String.init)
  private struct Cell: Codable {
    let type, raw, value: String
    let formula: String?
    let attributes: [String: String]?
  }

  static func read(_ file: URL) throws -> [ImportedInterval] {
    let workbook = try Reader.member(file, "workbook.xml", "workbook")
    guard ["0", "false"].contains(workbook.all("workbookPr").first?.attributes["date1904"] ?? "0"),
      let id = try workbook.one("sheets").one("sheet").attributes["r:id"]
    else { throw invalid }
    let rels = try Reader.member(file, "_rels/workbook.xml.rels", "Relationships").all(
      "Relationship")
    let matches = rels.filter { $0.attributes["Id"] == id }
    guard matches.count == 1, let rel = matches.first?.attributes,
      rel["Type"]?.hasSuffix("/worksheet") == true, rel["TargetMode"] == nil,
      let path = rel["Target"], path.wholeMatch(of: /worksheets\/sheet[0-9]+\.xml/) != nil
    else { throw invalid }
    let strings = try Reader.member(file, "sharedStrings.xml", "sst").all("si").map { item in
      try item.all("r").isEmpty
        ? item.one("t").text : item.all("r").map { try $0.one("t").text }.joined()
    }
    let rows = try Reader.member(file, path, "worksheet").one("sheetData").all("row")
    guard rows.count > 1 else { throw invalid }
    var anchors = [String: Anchor]()
    var output = [ImportedInterval]()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    func encoded<T: Encodable>(_ value: T) throws -> String {
      String(decoding: try encoder.encode(value), as: UTF8.self)
    }
    for (index, row) in rows.enumerated() {
      let n = index + 1
      do {
        guard row.attributes["r"] == String(n) else { throw invalid }
        let cells = try row.all("c").enumerated().map { i, element -> Cell in
          guard i < columns.count, element.attributes["r"] == columns[i] + String(n),
            element.all("f").count <= 1
          else { throw invalid }
          let raw = try element.one("v").text
          let type = element.attributes["t"] ?? "n"
          let formula = element.all("f").first
          let value: String
          if type == "s", let j = Int(raw), strings.indices.contains(j) {
            value = strings[j]
          } else if type == "n" {
            value = raw
          } else {
            throw invalid
          }
          if n > 1 && (4...10).contains(i) {
            guard let formula, type == "n" else { throw invalid }
            try checkFormula(formula, i, n, &anchors)
          } else if formula != nil {
            throw invalid
          }
          return Cell(
            type: type, raw: raw, value: value, formula: formula?.text,
            attributes: formula?.attributes)
        }
        let values = cells.map(\.value)
        if index == 0 {
          guard values == headers else { throw invalid }
          continue
        }
        guard (11...12).contains(cells.count), cells[2].type == "n", cells[3].type == "n",
          cells.count == 11 || cells[11].type == "s"
        else { throw invalid }
        let start = try date(cells[0])
        let end = try date(cells[1])
        guard let days = HistoryRow.days(start, end), (output.last?.end ?? "") <= end,
          let low = UInt128(values[2]), let high = UInt128(values[3]), high >= low,
          String(low) == values[2], String(high) == values[3],
          output.last == nil || output.last?.high == values[2]
        else { throw invalid }
        let delta = high - low
        guard values[6] == String(days), values[7] == String(delta) else { throw invalid }
        for (i, units, divisor) in [
          (4, low, 1), (5, high, 1), (8, delta, 1), (9, delta, days), (10, delta, days),
        ] {
          try checkDecimal(
            values[i], units: units, divisor: divisor, factor: i == 10 ? 512000 : 512)
        }
        let note = values.count == 12 ? values[11] : nil
        let timeHints = (note ?? "").lowercased().matches(
          of: /\b(?:[0-9]{1,2}:[0-9]{2}(?::[0-9]{2})?(?:\s*[ap]m)?|[0-9]{1,2}\s*[ap]m)\b/
        ).map { String($0.output) }
        output.append(
          ImportedInterval(
            order: n, start: start, end: end, low: values[2], high: values[3],
            cells: try encoded(Dictionary(uniqueKeysWithValues: zip(columns, cells))),
            results: try encoded(
              Dictionary(uniqueKeysWithValues: zip(columns[4...10], values[4...10]))),
            provenance: try encoded(["source": ["\(path)!L\(n)"], "localTimeHints": timeHints]),
            note: note, wear: try evidence(note ?? "")))
      } catch {
        throw Fault(
          "Workbook row \(n) failed validation. Check layout, formulas, saved results, dates, counters and wear."
        )
      }
    }
    guard anchors.values.allSatisfy({ $0.remaining == 0 }) else { throw invalid }
    return output
  }

  // In billionths of a TB (or GB), the permitted interval is exactly
  // units * factor - divisor <= saved * 10^9 * divisor <= units * factor + divisor.
  // Cross-multiply decimal digits so neither large counters nor repeating daily
  // averages require rounding. The largest multiplier is the calendar span in days.
  private static func checkDecimal(_ saved: String, units: UInt128, divisor: Int, factor: Int)
    throws
  {
    guard saved.utf8.count <= 256,
      let parts = saved.wholeMatch(of: /\+?([0-9]+)(?:\.([0-9]+))?(?:[Ee]([+-]?[0-9]+))?/),
      let exponent = Int(parts.3 ?? "0"), (-400...400).contains(exponent),
      (1...4_000_000).contains(divisor)
    else { throw invalid }
    let fraction = parts.2 ?? ""
    let shift = 9 + exponent - fraction.count

    // Least significant digit first. A negative lower endpoint clamps to zero.
    func product(_ digits: String, _ multiplier: Int, offset: Int = 0, zeros: Int) -> [Int] {
      var result = Array(repeating: 0, count: zeros)
      var carry = offset
      for byte in digits.utf8.reversed() {
        let value = Int(byte - 48) * multiplier + carry
        let digit = (value % 10 + 10) % 10
        result.append(digit)
        carry = (value - digit) / 10
      }
      if carry < 0 { return [] }
      while carry > 0 {
        result.append(carry % 10)
        carry /= 10
      }
      while result.last == 0 { result.removeLast() }
      return result.reversed()
    }
    func less(_ a: [Int], _ b: [Int]) -> Bool {
      a.count == b.count ? a.lexicographicallyPrecedes(b) : a.count < b.count
    }
    let actual = product(String(parts.1) + fraction, divisor, zeros: max(0, shift))
    let low = product(String(units), factor, offset: -divisor, zeros: max(0, -shift))
    let high = product(String(units), factor, offset: divisor, zeros: max(0, -shift))
    guard !less(actual, low), !less(high, actual) else { throw invalid }
  }

  private static func date(_ cell: Cell) throws -> String {
    if cell.type == "s",
      let match = cell.value.wholeMatch(of: /([0-9]{1,2})\/([0-9]{1,2})\/([0-9]{4})/),
      let month = Int(match.1), let day = Int(match.2), let year = Int(match.3)
    {
      return String(format: "%04d-%02d-%02d", year, month, day)
    }
    guard cell.type == "n", let serial = Int(cell.value), (1...2_958_465).contains(serial),
      serial != 60
    else { throw invalid }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let date = Date(timeIntervalSince1970: Double(serial - (serial < 60 ? 25568 : 25569)) * 86400)
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }

  static func evidence(_ note: String) throws -> WearEvidence? {
    let text = note.lowercased()
    var values = Set<UInt8>()
    var bound = false
    for match in text.matches(of: /[+-]?(?:[0-9]+(?:[.,][0-9]+)?|[.,][0-9]+)\s*%/) {
      let before = text[..<match.range.lowerBound]
      let after = text[match.range.upperBound...]
      let crossing = before.firstMatch(
        of: /\b(?:crossed|crossing|passed|exceeded)\s+(?:over\s+)?(?:the\s+)?(?:wear\s+)?$/)
      let wearPrefix = /\b(?:wear|percentage used)\s*(?:is|at|:|=)?\s*$/
      guard
        after.prefixMatch(of: /\s*(?:used|wear)\b/) != nil
          || before.contains(wearPrefix)
          || crossing.map({ before[..<$0.range.lowerBound].contains(wearPrefix) }) == true
      else { continue }
      let number = match.output.dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
      guard number.wholeMatch(of: /[0-9]+/) != nil, let percent = UInt8(number) else {
        throw invalid
      }
      values.insert(percent)
      if crossing != nil { bound = true }
    }
    guard let percent = values.first else { return nil }
    guard values.count == 1 else { throw invalid }
    let qualifier = text.firstMatch(
      of:
        /((?:[<>]=?|~|above|below|over|under|about|around|before|after|at)\s*[0-9]+(?:\.[0-9]+)?)\s*tbw?\b/
    )
    return WearEvidence(percent: percent, bound: bound, qualifierTB: qualifier.map { String($0.1) })
  }

  private struct Anchor {
    let column, row, lastColumn, lastRow: Int
    let formula: String
    var remaining: Int
  }

  private static func checkFormula(
    _ f: Element, _ i: Int, _ n: Int, _ anchors: inout [String: Anchor]
  ) throws {
    let expected = [
      "C\(n)*512000/1000000000000", "D\(n)*512000/1000000000000",
      "B\(n)-A\(n)+1", "D\(n)-C\(n)", "H\(n)*512000/1000000000000", "I\(n)/G\(n)", "J\(n)*1000",
    ][i - 4]
    if f.attributes.isEmpty {
      guard f.text == expected else { throw invalid }
      return
    }
    guard f.attributes["t"] == "shared", let key = f.attributes["si"], UInt(key) != nil else {
      throw invalid
    }
    if let ref = f.attributes["ref"] {
      let range = ref.components(separatedBy: ":")
      guard anchors[key] == nil, range.count <= 2, range[0] == columns[i] + String(n),
        let last = range.last, let col = columns.firstIndex(of: String(last.prefix(1))),
        let row = Int(last.dropFirst()), col >= i, col <= 10, row >= n, row <= 50000,
        f.text == expected
      else { throw invalid }
      anchors[key] = Anchor(
        column: i, row: n, lastColumn: col, lastRow: row, formula: f.text,
        remaining: (row - n + 1) * (col - i + 1) - 1)
    } else {
      guard var anchor = anchors[key], f.text.isEmpty,
        (anchor.column...anchor.lastColumn).contains(i), (anchor.row...anchor.lastRow).contains(n)
      else { throw invalid }
      var formula = anchor.formula
      for ref in formula.matches(of: /([A-L])([0-9]+)/).reversed() {
        guard let original = columns.firstIndex(of: String(ref.1)), let row = Int(ref.2),
          columns.indices.contains(original + i - anchor.column)
        else { throw invalid }
        formula.replaceSubrange(
          ref.range, with: columns[original + i - anchor.column] + String(row + n - anchor.row))
      }
      guard formula == expected else { throw invalid }
      anchor.remaining -= 1
      anchors[key] = anchor
    }
  }
}
