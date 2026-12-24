import DiskWearCLI
import Testing

@Test func usageFailsBeforeAccess() {
  for args in [
    ["status", "--note", "bad"], ["capture", "--json"], ["capture", "--note"],
    ["capture", "--note", "a", "--note", "b"], ["--json", "--json"], ["unknown"],
  ] {
    #expect(CLI.run(args) == 2)
  }
}
