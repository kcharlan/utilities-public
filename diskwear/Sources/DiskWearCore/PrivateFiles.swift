import CryptoKit
import Darwin
import Foundation

let changed = Fault("File or state changed. Reload and retry.")
let recoveryRequired = Fault("Recovery pending. Reopen Disk Wear normally before retrying.")

func digest(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func syncDirectory(_ root: URL) throws {
  let fd = open(root.path, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
  guard fd >= 0 else { throw Fault("Cannot open directory for sync.") }
  defer { close(fd) }
  guard fsync(fd) == 0 else { throw Fault("Cannot sync directory.") }
}

func requireSpace(_ root: URL, _ bytes: Int64) throws {
  var stats = statfs()
  guard statfs(root.path, &stats) == 0, bytes >= 0,
    Double(stats.f_bavail) * Double(stats.f_bsize) >= Double(bytes) + 65536
  else { throw Fault("Not enough free space.") }
}

struct FileID: Codable, Hashable, Sendable {
  let device: Int32
  let inode: UInt64
  let birth: Int
  let nanos: Int
  init(_ s: stat) {
    device = s.st_dev
    inode = s.st_ino
    birth = s.st_birthtimespec.tv_sec
    nanos = s.st_birthtimespec.tv_nsec
  }
}

struct Folder: Codable, Equatable, Sendable {
  let url: URL
  let id: FileID
  let privateRoot: Bool
  init(_ path: URL, privateRoot: Bool = true) throws {
    var s = stat()
    guard lstat(path.path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR,
      !privateRoot || (s.st_uid == geteuid() && s.st_mode & 0o777 == 0o700),
      let canonical = realpath(path.path, nil)
    else { throw Fault("Unavailable or unsafe directory \(path.path)") }
    defer { free(canonical) }
    url = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
    id = FileID(s)
    self.privateRoot = privateRoot
  }

  func directory<T>(_ body: (Int32) throws -> T) throws -> T {
    let fd = open(url.path, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
    guard fd >= 0 else { throw Fault("Unavailable directory \(url.path)") }
    defer { close(fd) }
    var s = stat()
    guard fstat(fd, &s) == 0, FileID(s) == id, try Folder(url, privateRoot: privateRoot) == self
    else { throw changed }
    return try body(fd)
  }

  func item(_ name: String) -> URL { url.appendingPathComponent(name) }

  func reserve(_ name: String) throws -> FileID {
    try directory { fd in
      let h = openat(fd, name, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard h >= 0 else { throw Fault("Cannot create private staging file.") }
      defer { close(h) }
      var s = stat()
      guard fstat(h, &s) == 0, fsync(h) == 0, fsync(fd) == 0 else { throw changed }
      return FileID(s)
    }
  }

  func inspect(_ name: String) throws -> stat? {
    try directory { fd in
      guard !name.isEmpty, !name.contains("/"), !name.utf8.contains(0) else { throw changed }
      var s = stat()
      guard fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0 else {
        if errno == ENOENT { return nil }
        throw changed
      }
      guard s.st_uid == geteuid(), s.st_mode & S_IFMT == S_IFREG,
        s.st_mode & 0o777 == 0o600, s.st_nlink == 1, s.st_dev == id.device,
        try item(name).resourceValues(forKeys: [.isAliasFileKey]).isAliasFile != true
      else { throw Fault("Unsafe file \(item(name).path)") }
      return s
    }
  }

  func remove(_ name: String, _ expected: FileID, hash: String? = nil) throws {
    try directory { fd in
      if let hash, try fingerprint(name).hash != hash { throw changed }
      guard let s = try inspect(name), FileID(s) == expected,
        unlinkat(fd, name, 0) == 0, fsync(fd) == 0, try inspect(name) == nil
      else { throw Fault("Cannot safely remove \(item(name).path)") }
    }
  }

  func publish(_ partial: String, as final: String, id expected: FileID) throws -> Bool {
    try directory { fd in
      guard try inspect(partial).map(FileID.init) == expected else { throw changed }
      if renameatx_np(fd, partial, fd, final, UInt32(RENAME_EXCL)) != 0 {
        if errno == EEXIST { return false }
        throw Fault("Cannot publish \(item(final).path)")
      }
      guard fsync(fd) == 0 else { throw changed }
      return true
    }
  }

  func write(_ data: Data, _ name: String, _ expected: FileID, halfway: () throws -> Void = {})
    throws
  {
    try directory { fd in
      let h = openat(fd, name, O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
      guard h >= 0 else { throw changed }
      defer { close(h) }
      var s = stat()
      guard fstat(h, &s) == 0, FileID(s) == expected, s.st_size == 0,
        try inspect(name).map(FileID.init) == expected
      else { throw changed }
      let handle = FileHandle(fileDescriptor: h, closeOnDealloc: false)
      try handle.write(contentsOf: data.prefix(data.count / 2))
      try halfway()
      try handle.write(contentsOf: data.dropFirst(data.count / 2))
      guard fsync(h) == 0 else { throw changed }
    }
  }

  func fingerprint(_ name: String, sync: Bool = false, bytes: ((Data) -> Void)? = nil) throws
    -> Fingerprint
  {
    try directory { fd in
      guard let before = try inspect(name) else { throw changed }
      let h = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
      guard h >= 0 else { throw changed }
      defer { close(h) }
      var s = stat()
      guard fstat(h, &s) == 0, FileID(s) == FileID(before), !sync || fsync(h) == 0 else {
        throw changed
      }
      let handle = FileHandle(fileDescriptor: h, closeOnDealloc: false)
      var hash = SHA256()
      var size: Int64 = 0
      while let chunk = try handle.read(upToCount: 262144), !chunk.isEmpty {
        size += Int64(chunk.count)
        hash.update(data: chunk)
        bytes?(chunk)
      }
      guard let after = try inspect(name), FileID(after) == FileID(before), size == before.st_size,
        before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
        before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
      else { throw changed }
      return Fingerprint(
        id: FileID(s), hash: hash.finalize().map { String(format: "%02x", $0) }.joined(), size: size
      )
    }
  }
}

struct Fingerprint: Codable, Equatable, Sendable {
  let id: FileID
  let hash: String
  let size: Int64
}

extension Access {
  var database: URL { file("DiskWear.sqlite") }
  func load<T: Decodable>(_ name: String, or fallback: T) throws -> T {
    let url = file(name)
    guard try Self.validate(url) else { return fallback }
    return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
  }
}
