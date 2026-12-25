import Foundation
import Testing

@testable import LegacyTransfer

private func withHome(_ body: (URL) throws -> Void) throws {
  let root = FileManager.default.temporaryDirectory.appending(path: "diskwear-\(UUID())")
  try FileManager.default.createDirectory(
    at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: root) }
  try body(root)
}

struct AlfredSourceTests {
  @Test func activePointerEnabledUniqueReadableAndRecheck() throws {
    try withHome { home in
      let preferences = home.appending(path: "FAKE.alfredpreferences")
      let pointer = home.appending(path: "Library/Application Support/Alfred/prefs.json")
      try FileManager.default.createDirectory(
        at: pointer.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(["current": preferences.path]).write(to: pointer)
      func workflow(_ name: String, disabled: Bool) throws {
        let plist = preferences.appending(path: "workflows/\(name)/info.plist")
        try FileManager.default.createDirectory(
          at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        let info: [String: Any] = [
          "name": "Disk Wear", "disabled": disabled,
          "objects": [
            ["type": "alfred.workflow.input.keyword", "config": ["keyword": "FAKE"]],
            [
              "type": "alfred.workflow.trigger.hotkey",
              "config": ["hotkey": 99, "hotmod": 0, "hotstring": "FAKE"],
            ],
            ["type": "alfred.workflow.action.openfile", "config": ["sourcefile": "~/FAKE.xlsx"]],
          ],
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
          .write(to: plist)
      }
      try workflow("FAKE-A", disabled: true)
      let file = home.appending(path: "FAKE.xlsx")
      try Data([0]).write(to: file)
      #expect(throws: (any Error).self) { try AlfredSource.resolve(home: home) }
      try workflow("FAKE-B", disabled: false)
      let source = try AlfredSource.resolve(home: home)
      #expect(source.file.path == file.path)
      #expect(source.bindings == ["FAKE", "0:99:FAKE"])
      let hash = try source.digest()
      try source.check(hash)
      try Data([1]).write(to: file)
      #expect(throws: (any Error).self) { try source.check(hash) }
      try workflow("FAKE-C", disabled: false)
      #expect(throws: (any Error).self) { try AlfredSource.resolve(home: home) }
      try FileManager.default.removeItem(at: file)
      #expect(throws: (any Error).self) { try AlfredSource.resolve(home: home) }
    }
  }
}

struct WorkbookMappingTests {
  private func workbook(
    _ root: URL, replace: String = "unused", with replacement: String = "", large: Bool = false
  )
    throws -> URL
  {
    let headers = [
      "Start Date", "End Date", "Start Data Units", "End Data Units", "Start TBW (TB)",
      "End TBW (TB)", "Days", "Data Units Written", "TB Written", "Avg Per Day (TB)",
      "Avg Per Day (GB)", "Notes",
    ]
    let strings = headers + ["1/1/1970", "1/2/1970", "FAKE crossed 17% used above 777 TB at 15:05"]
    let archive = root.appending(path: "FAKE-\(UUID()).xlsx")
    func write(_ name: String, _ contents: String) throws {
      let path = root.appending(path: "xl/" + name)
      try FileManager.default.createDirectory(
        at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(contents.replacingOccurrences(of: replace, with: replacement).utf8).write(to: path)
    }
    try write(
      "workbook.xml",
      """
      <workbook xmlns:r="urn:fake"><sheets><sheet name="FAKE" r:id="rId7"/></sheets></workbook>
      """)
    try write(
      "_rels/workbook.xml.rels",
      """
      <Relationships><Relationship Id="rId7" Type="urn:fake/worksheet" Target="worksheets/sheet9.xml"/></Relationships>
      """)
    try write(
      "sharedStrings.xml", "<sst>" + strings.map { "<si><t>\($0)</t></si>" }.joined() + "</sst>")
    let columns = Array("ABCDEFGHIJKL")
    var sheet = "<worksheet><sheetData><row r=\"1\">"
    for i in columns.indices { sheet += "<c r=\"\(columns[i])1\" t=\"s\"><v>\(i)</v></c>" }
    sheet += """
      </row><row r="2">
      <c r="A2" t="s"><v>12</v></c><c r="B2" t="s"><v>13</v></c>
      <c r="C2"><v>0</v></c><c r="D2"><v>10</v></c>
      <c r="E2"><f t="shared" si="0" ref="E2:F3">C2*512000/1000000000000</f><v>0</v></c>
      <c r="F2"><f t="shared" si="0"/><v>0.00000512</v></c>
      <c r="G2"><f t="shared" si="1" ref="G2:G3">B2-A2+1</f><v>2</v></c>
      <c r="H2"><f>D2-C2</f><v>10</v></c>
      <c r="I2"><f>H2*512000/1000000000000</f><v>0.00000512</v></c>
      <c r="J2"><f>I2/G2</f><v>2.56E-6</v></c>
      <c r="K2"><f>J2*1000</f><v>0.00256</v></c>
      <c r="L2" t="s"><v>14</v></c></row>
      <row r="3"><c r="A3"><v>25570</v></c><c r="B3"><v>25571</v></c>
      <c r="C3"><v>10</v></c><c r="D3"><v>20</v></c>
      <c r="E3"><f t="shared" si="0"/><v>0.00000512</v></c>
      <c r="F3"><f t="shared" si="0"/><v>0.00001024</v></c>
      <c r="G3"><f t="shared" si="1"/><v>2</v></c>
      <c r="H3"><f>D3-C3</f><v>10</v></c>
      <c r="I3"><f>H3*512000/1000000000000</f><v>0.00000512</v></c>
      <c r="J3"><f>I3/G3</f><v>2.56E-6</v></c>
      <c r="K3"><f>J3*1000</f><v>0.00256</v></c></row></sheetData></worksheet>
      """
    if large {
      for (old, new) in [
        ("C2\"><v>0", "C2\"><v>10000000000000000"),
        ("D2\"><v>10", "D2\"><v>10000000000000010"),
        ("C3\"><v>10", "C3\"><v>10000000000000010"),
        ("D3\"><v>20", "D3\"><v>10000000000000020"),
        ("</f><v>0</v>", "</f><v>5120000000</v>"),
        ("si=\"0\"/><v>0.00000512", "si=\"0\"/><v>5120000000.00000512"),
        ("si=\"0\"/><v>0.00001024", "si=\"0\"/><v>5120000000.00001024"),
      ] {
        sheet = sheet.replacingOccurrences(of: old, with: new)
      }
    }
    try write("worksheets/sheet9.xml", sheet)
    let zip = Process()
    zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    zip.currentDirectoryURL = root
    zip.arguments = ["-qr", archive.path, "xl"]
    try zip.run()
    zip.waitUntilExit()
    try #require(zip.terminationStatus == 0)
    return archive
  }

  @Test func mappingPreservesSource() throws {
    try withHome { root in
      let file = try workbook(root)
      let before = try Data(contentsOf: file)
      let rows = try Workbook.read(file)
      #expect(rows.map(\.start) == ["1970-01-01", "1970-01-02"])
      #expect(rows.map(\.end) == ["1970-01-02", "1970-01-03"])
      #expect(rows[0].wear?.bound == true)
      #expect(rows[0].wear?.qualifierTB == "above 777")
      #expect(rows[0].provenance.contains("15:05"))
      #expect(rows[1].note == nil)
      #expect(try Data(contentsOf: file) == before)
    }
    #expect(try Workbook.evidence("FAKE 11% wear")?.bound == false)
    #expect(try Workbook.evidence("FAKE 11% used")?.percent == 11)
    #expect(throws: (any Error).self) { try Workbook.evidence("FAKE 11% wear and 22% used") }
  }

  @Test func largeCountersKeepAbsoluteTolerance() throws {
    try withHome { root in
      let valid = try workbook(
        root, replace: ">5120000000<", with: ">5120000000.000000001<", large: true)
      #expect(try Workbook.read(valid).first?.low == "10000000000000000")
      for value in ["5120000000.0000001", "5119999999.9999999989", "5.120000000000000002E+9"] {
        let invalid = try workbook(root, replace: ">5120000000<", with: ">\(value)<", large: true)
        #expect(throws: (any Error).self) { try Workbook.read(invalid) }
      }
    }
  }

  @Test func distinguishWearAndCrossings() throws {
    #expect(try Workbook.evidence("FAKE 80% disk space used") == nil)
    #expect(try Workbook.evidence("FAKE 70% completed, wear unchanged") == nil)
    #expect(try Workbook.evidence("FAKE 70% completed, wear 12%")?.percent == 12)
    #expect(try Workbook.evidence("FAKE 17% wear at 50 TB")?.bound == false)
    #expect(try Workbook.evidence("FAKE passed a test, 17% wear")?.bound == false)
    #expect(try Workbook.evidence("FAKE crossed over the 17% used mark > 50 TB")?.bound == true)
    #expect(try Workbook.evidence("FAKE Percentage Used: 23%")?.percent == 23)
    for note in ["FAKE 12.5% wear", "FAKE .5% used", "FAKE wear: 1.2%"] {
      #expect(throws: (any Error).self) { try Workbook.evidence(note) }
    }
  }

  @Test func wearBeforeCrossingVerb() throws {
    let crossing = try #require(try Workbook.evidence("FAKE wear crossed 17% above 50 TB"))
    #expect(crossing.percent == 17)
    #expect(crossing.bound)
    #expect(crossing.qualifierTB == "above 50")
    #expect(try Workbook.evidence("FAKE percentage used passed 24%")?.bound == true)
    #expect(try Workbook.evidence("FAKE disk space crossed 17% above 50 TB") == nil)
  }

  @Test func mixedCDATAIsPreserved() throws {
    try withHome { root in
      let file = try workbook(
        root, replace: "crossed 17% used", with: "<![CDATA[17% wear & <FAKE>]]>")
      let first = try #require(try Workbook.read(file).first)
      #expect(first.note == "FAKE 17% wear & <FAKE> above 777 TB at 15:05")
      #expect(first.wear?.percent == 17)
    }
  }

  @Test func refuseDrift() throws {
    try withHome { root in
      for (bad, edit) in [
        ("Start Date", "Fake Date"), ("J3*1000", "J2*1000"), ("2.56E-6", "2.6E-6"),
        ("D2-C2", "D3-C3"), ("E2:F3", "E2:E3"), ("C2*512000", "D2*512000"), ("25570", "60"),
        ("<v>20</v>", "<v>21</v>"), ("<v>2</v></c>\n<c r=\"H3\"", "<v>3</v></c>\n<c r=\"H3\""),
        ("Target=\"worksheets", "Target=\"../worksheets"), ("<sst>", "<!DOCTYPE sst><sst>"),
      ] {
        let file = try workbook(root, replace: bad, with: edit)
        #expect(throws: (any Error).self) { try Workbook.read(file) }
      }
    }
  }
}
