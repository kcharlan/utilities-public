import Darwin
import Foundation

/// What one read of the system memory-pressure level found.
enum MemoryLevel: Equatable, Sendable { case normal, elevated, unreadable }

/// What memory pressure is doing to checks, as of the latest read.
enum MemoryState: Equatable, Sendable {
  case normal
  case slowed(since: Date)
  case unreadable
}

enum MemoryPressure {
  static func level() -> MemoryLevel {
    var level: Int32 = 0
    var size = MemoryLayout<Int32>.size
    guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0
    else { return .unreadable }
    return level > 1 ? .elevated : .normal
  }
}
