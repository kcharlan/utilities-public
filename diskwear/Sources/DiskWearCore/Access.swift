import Darwin
import Foundation
import Synchronization

struct Access: Sendable {
  let root: URL
  static let live = Access(root: URL.applicationSupportDirectory.appending(path: "DiskWear"))
  static let stateGate = DispatchSemaphore(value: 1)
  static let capturing = Mutex(Set<URL>())

  func file(_ name: String) -> URL { root.appendingPathComponent(name) }

  @discardableResult static func validate(_ url: URL, directory: Bool = false) throws -> Bool {
    var s = stat()
    guard lstat(url.path, &s) == 0 else {
      if errno == ENOENT { return false }
      throw Fault("Cannot inspect private state.")
    }
    guard s.st_uid == geteuid(), s.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
      s.st_mode & 0o777 == (directory ? 0o700 : 0o600), directory || s.st_nlink == 1
    else { throw Fault("Unsafe Disk Wear ownership, permissions or link.") }
    return true
  }

  static func ensureDirectory(_ url: URL) throws {
    if mkdir(url.path, 0o700) != 0 && errno != EEXIST {
      throw Fault("Cannot create private directory.")
    }
    guard try validate(url, directory: true) else { throw Fault("Private directory disappeared.") }
  }

  static func create(_ url: URL) throws {
    let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
    if fd >= 0 { close(fd) } else if errno != EEXIST { throw Fault("Cannot create private file.") }
    guard try validate(url) else { throw Fault("Private file disappeared.") }
  }

  func write<T: Encodable>(_ value: T, _ name: String) throws {
    let target = file(name)
    try Self.validate(target)
    let temporary = file(UUID().uuidString + ".partial")
    try Self.create(temporary)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let handle = try FileHandle(forWritingTo: temporary)
    defer { try? handle.close() }
    try handle.write(contentsOf: JSONEncoder().encode(value))
    try handle.synchronize()
    guard rename(temporary.path, target.path) == 0 else {
      throw Fault("Cannot save private state.")
    }
    try syncDirectory(root)
  }

  func locked<T>(_ name: String, wait: Bool = true, _ body: () throws -> T) throws -> T {
    let url = file(name)
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw Fault("Missing Disk Wear lock.") }
    defer { close(fd) }
    let deadline = ContinuousClock.now + .seconds(10)
    while flock(fd, LOCK_EX | LOCK_NB) != 0 {
      guard errno == EWOULDBLOCK, wait, ContinuousClock.now < deadline else {
        throw Fault("Disk Wear is busy.")
      }
      usleep(10000)
    }
    var before = stat()
    var current = stat()
    guard try Self.validate(url), fstat(fd, &before) == 0, lstat(url.path, &current) == 0,
      before.st_dev == current.st_dev, before.st_ino == current.st_ino
    else { throw Fault("Lock changed. Reload and retry.") }
    return try body()
  }

  func state<T>(write: Bool, _ body: () throws -> T) throws -> T {
    guard Self.stateGate.wait(timeout: .now() + 10) == .success else {
      throw Fault("Disk Wear is busy.")
    }
    defer { Self.stateGate.signal() }
    if write { try Self.ensureDirectory(root) }
    guard try Self.validate(root, directory: true) else { return try body() }
    let lock = file("state.lock")
    if try !Self.validate(lock) {
      let entries = try FileManager.default.contentsOfDirectory(atPath: root.path)
      if entries.isEmpty && write {
        try Self.create(lock)
      } else if entries.isEmpty {
        return try body()
      } else if try !Self.validate(lock) {
        throw Fault("Initialized state is missing its lock.")
      }
    }
    return try locked("state.lock") {
      if write {
        for name in ["Backups", "Exports", "staging"] { try Self.ensureDirectory(file(name)) }
        for name in ["capture.lock", "log.lock"] { try Self.create(file(name)) }
      }
      return try body()
    }
  }

  func capture<T>(_ body: () throws -> T) throws -> T {
    guard Self.capturing.withLock({ $0.insert(root).inserted }) else {
      throw Fault("Disk Wear is busy.")
    }
    defer { _ = Self.capturing.withLock { $0.remove(root) } }
    try state(write: true) {}
    return try locked("capture.lock", wait: false, body)
  }

  func settings(create: Bool = false) throws -> Settings {
    let url = file("Settings.json")
    guard try Self.validate(url) else {
      if create { try write(Settings(), "Settings.json") }
      return Settings()
    }
    guard let value = try? JSONDecoder().decode(Settings.self, from: Data(contentsOf: url)) else {
      throw Fault("Malformed Settings.json. Repair settings before retrying.")
    }
    try value.validate()
    return value
  }
}
