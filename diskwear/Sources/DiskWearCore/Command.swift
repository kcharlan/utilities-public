import Darwin
import Foundation

public let diskWearVersion = "0.1.3"

public struct Fault: LocalizedError, Equatable, Sendable {
  public let message: String
  enum Tool: String, Sendable { case diskutil, smartctl }
  let tool: Tool?
  let status: Int32?
  public init(_ message: String) { self.init(message, tool: nil, status: nil) }
  init(_ message: String, tool: Tool?, status: Int32?) {
    self.message = message
    self.tool = tool
    self.status = status
  }
  public var errorDescription: String? { message }
}

public struct Output: Sendable {
  public var status: Int32
  public var stdout: Data
  public var stderr = Data()
}

public struct Command {
  public static func pairedExecutable() throws -> String { try AppIdentity.current().path }
  public static func openApp() throws {
    #if DEBUG
      if ProcessInfo.processInfo.environment["DISKWEAR_TEST_ROOT"] != nil {
        guard try captureApp(["--inspect-window"]).status == 0 else {
          throw Fault("Window inspection failed.")
        }
        return
      }
    #endif
    let executable = URL(fileURLWithPath: try AppIdentity.current().path)
    let bundle = executable.deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    guard try Command().run("/usr/bin/open", [bundle.path]).status == 0 else {
      throw Fault("Cannot open Disk Wear. Check the signed app beside diskwear.")
    }
  }
  public static func captureApp(_ arguments: [String]) throws -> Output {
    let executable: String
    #if DEBUG
      if ProcessInfo.processInfo.environment["DISKWEAR_TEST_ROOT"] != nil,
        let caller = Bundle.main.executableURL
      {
        executable =
          caller.resolvingSymlinksInPath().deletingLastPathComponent().appending(
            path: "DiskWearApp"
          ).path
      } else {
        executable = try AppIdentity.current().path
      }
    #else
      executable = try AppIdentity.current().path
    #endif
    return try Command(timeout: .seconds(180)).run(executable, arguments)
  }
  public init() {}
  init(timeout: Duration) { self.timeout = timeout }
  var timeout: Duration = .seconds(15)
  static let limit = 1 << 20

  // Multiplex both pipes in one bounded poll loop, including after the child exits.
  public func run(_ path: String, _ arguments: [String]) throws -> Output {
    let process = Process()
    let pipes = [Pipe(), Pipe()]
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipes[0]
    process.standardError = pipes[1]
    var streams = pipes.map {
      pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
    }
    var data = [Data(), Data()]
    var bytes = [UInt8](repeating: 0, count: 32768)
    let deadline = ContinuousClock.now + timeout
    do { try process.run() } catch { throw Fault("Cannot launch probe tool.") }
    defer {
      if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      process.waitUntilExit()
    }
    while streams.contains(where: { $0.fd >= 0 }) || process.isRunning {
      guard ContinuousClock.now < deadline else { throw Fault("Probe timed out.") }
      if poll(&streams, 2, 10) < 0 {
        if errno == EINTR { continue }
        throw Fault("Cannot poll probe output.")
      }
      for i in streams.indices where streams[i].revents != 0 {
        let n = read(streams[i].fd, &bytes, bytes.count)
        if n == 0 {
          streams[i].fd = -1
          continue
        }
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw Fault("Cannot read probe output.") }
        guard data[i].count + n <= Self.limit else { throw Fault("Probe output exceeds 1 MiB.") }
        data[i].append(contentsOf: bytes.prefix(n))
      }
    }
    guard process.terminationReason == .exit else { throw Fault("Probe stopped unexpectedly.") }
    return Output(status: process.terminationStatus, stdout: data[0], stderr: data[1])
  }
}
