import Darwin
import Foundation
import TripwireCore

enum AppInstanceGateError: Error { case alreadyRunning }
@MainActor final class AppInstanceLease {
  private var relinquish: (@MainActor () -> Void)?
  init(release: @escaping @MainActor () -> Void) { relinquish = release }
  func release() {
    let action = relinquish
    relinquish = nil
    action?()
  }
}
@MainActor enum AppInstanceGate {
  static func acquire(at path: URL) throws -> AppInstanceLease {
    try TripwirePaths.prepareDirectory(path.deletingLastPathComponent())
    try TripwirePaths.validate(path)
    let fd = open(path.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    do { try TripwirePaths.validateDescriptor(fd, path: path) } catch {
      close(fd)
      throw error
    }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      let code = errno
      close(fd)
      if code == EWOULDBLOCK { throw AppInstanceGateError.alreadyRunning }
      throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
    return AppInstanceLease {
      _ = flock(fd, LOCK_UN)
      close(fd)
    }
  }
}
