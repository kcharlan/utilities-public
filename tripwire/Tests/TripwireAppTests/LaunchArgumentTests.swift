import Testing

@testable import Tripwire

@Test func launchArguments() {
  #expect(LaunchCommand.parse(["Tripwire"]) == .app)
  #expect(LaunchCommand.parse(["Tripwire", "-psn_1_2"]) == .app)
  #expect(LaunchCommand.parse(["Tripwire", "-NSFoo", "value", "-AppleBar", "value"]) == .app)
  #expect(LaunchCommand.parse(["Tripwire", "--bogus"]) == .usageError)
  #expect(LaunchCommand.parse(["Tripwire", "-NSFoo"]) == .usageError)
  #expect(LaunchCommand.usageExitCode == 64)
}
