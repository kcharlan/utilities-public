import Darwin
import Foundation

public struct TripwirePaths: Sendable {
  public let appSupport: URL
  public let database: URL
  public let appLock: URL
  public init(home: URL) {
    appSupport = home.appending(
      path: "Library/Application Support/Tripwire", directoryHint: .isDirectory)
    database = appSupport.appending(path: "tripwire.sqlite")
    appLock = appSupport.appending(path: "app.lock")
  }
  public static func live() -> TripwirePaths {
    TripwirePaths(home: FileManager.default.homeDirectoryForCurrentUser)
  }
  public func prepareDirectory() throws { try Self.prepareDirectory(appSupport) }
  public static func prepareDirectory(_ directory: URL) throws {
    var info = stat()
    if lstat(directory.path, &info) != 0 {
      guard errno == ENOENT else { throw unsafePath(directory) }
      try FileManager.default.createDirectory(
        at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
      guard mkdir(directory.path, 0o700) == 0 || errno == EEXIST else {
        throw unsafePath(directory)
      }
    }
    try validate(directory, directory: true, required: true)
  }
  public static func validate(_ path: URL, directory: Bool = false, required: Bool = false) throws {
    var info = stat()
    guard lstat(path.path, &info) == 0 else {
      if errno == ENOENT && !required { return }
      throw unsafePath(path)
    }
    try validateStat(info, path: path, directory: directory)
  }
  public static func validateDescriptor(_ fd: Int32, path: URL) throws {
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw unsafePath(path) }
    try validateStat(info, path: path, directory: false)
  }
  private static func validateStat(_ info: stat, path: URL, directory: Bool) throws {
    let type = info.st_mode & mode_t(S_IFMT)
    guard info.st_uid == geteuid(), type == mode_t(directory ? S_IFDIR : S_IFREG),
      info.st_mode & 0o7777 == (directory ? 0o700 : 0o600), directory || info.st_nlink == 1
    else { throw unsafePath(path) }
  }
  private static func unsafePath(_ path: URL) -> NSError {
    NSError(
      domain: "TripwirePaths", code: 1,
      userInfo: [NSLocalizedDescriptionKey: "Unsafe path needs attention: \(path.path)"])
  }
}
