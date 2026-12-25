import Darwin
import Foundation
import Synchronization
import zlib

typealias Fields = [String: String]

struct RepeatError: Codable {
  let first: Date
  let fields: Fields
  var count = 0
}

struct Segment: Codable {
  let name: String
  let id: FileID
  var oldest: Date
  var hash: String?
}

struct LogIndex: Codable {
  var active: Segment?
  var archives = [Segment]()
  var scratch: Segment?
  var errors = [String: RepeatError]()
}

struct LogBook {
  let access: Access
  var checkpoint: (String) throws -> Void = { _ in }
  static let reported = Mutex(false)
  static func unavailable() {
    reported.withLock { sent in
      if !sent {
        FileHandle.standardError.write(Data("Disk Wear logging unavailable.\n".utf8))
        sent = true
      }
    }
  }
  static let gate = DispatchSemaphore(value: 1)
  func locked<T>(_ body: () throws -> T) throws -> T {
    guard Self.gate.wait(timeout: .now() + 10) == .success else { throw Fault("Log busy.") }
    defer { Self.gate.signal() }
    if try !Access.validate(access.file("log.lock")) {
      guard try !Access.validate(access.file("Logs"), directory: true) else {
        throw Fault("Missing log lock.")
      }
      return try body()
    }
    return try access.locked("log.lock", body)
  }

  static func ownedName(_ name: String) -> Bool {
    name == "events.jsonl"
      || name.wholeMatch(of: /events-[A-F0-9-]{36}\.jsonl\.gz(\.partial)?/) != nil
  }

  static func sanitize(_ fields: Fields) -> Fields {
    fields.filter { key, value in
      switch key {
      case "timestamp": return (try? Date(value, strategy: .iso8601))?.ISO8601Format() == value
      case "level": return MaintenanceSettings.levels.contains(value)
      case "component": return value == "collection" || Evidence.Phase(rawValue: value) != nil
      case "phase": return Evidence.Phase(rawValue: value) != nil
      case "operation", "entry": return UUID(uuidString: value) != nil
      case "trigger":
        return ["manual", "operator", "automatic", "startup", "shutdown"].contains(value)
      case "version": return value.wholeMatch(of: /[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}/) != nil
      case "duration": return value.count <= 24 && Double(value)?.isFinite == true
      case "exit", "count": return Int(value).map { String($0) == value } ?? false
      case "result":
        return ["success", "failure", "pending", "recorded", "summary"].contains(value)
      case "cause": return Evidence.Cause(rawValue: value) != nil
      case "recovery": return ["none", "rollback", "committed", "blocked", "retry"].contains(value)
      case "key": return MaintenanceSettings.registry[value] != nil
      case "executable": return Fault.Tool(rawValue: value) != nil
      case "arguments": return ["-j -i -H -A <disk>", "info -plist <disk>"].contains(value)
      default: return false
      }
    }
  }
  var path: URL { access.file("Logs") }
  var index: LogIndex { get throws { try access.load("Logs.json", or: LogIndex()) } }
  func save(_ value: LogIndex) throws { try access.write(value, "Logs.json") }

  func append(_ raw: Fields, at date: Date) throws {
    let options = try access.settings().policy
    let fields = Self.sanitize(raw)
    guard let level = fields["level"], let component = fields["component"],
      let rank = MaintenanceSettings.levels.firstIndex(of: level)
    else { return }
    try Access.ensureDirectory(path)
    let folder = try Folder(path)
    var state = try index
    try reconcile(&state, folder)
    guard
      rank
        <= (MaintenanceSettings.levels.firstIndex(
          of: options.effective(date)["logging.level"] ?? "") ?? 2)
    else {
      try trim(&state, folder, date, options)
      try save(state)
      return
    }
    var batch = [Fields]()
    func flush(_ key: String) {
      guard let item = state.errors.removeValue(forKey: key), item.count > 0 else { return }
      var summary = Self.sanitize(item.fields)
      summary["timestamp"] = date.ISO8601Format()
      summary["result"] = "summary"
      summary["count"] = String(item.count)
      batch.append(summary)
    }
    for (key, item) in state.errors
    where date < item.first || date.timeIntervalSince(item.first) >= 300 { flush(key) }
    let key = component + "." + (fields["cause"] ?? "unknown")
    if level == "error", state.errors[key] != nil {
      state.errors[key]?.count += 1
    } else {
      if level == "error" {
        if state.errors.count >= 128,
          let oldest = state.errors.min(by: { $0.value.first < $1.value.first })
        {
          flush(oldest.key)
        }
        state.errors[key] = RepeatError(first: date, fields: fields)
      }
      batch.append(fields)
    }
    try trim(&state, folder, date, options)
    for var record in batch {
      record["entry"] = UUID().uuidString
      var line = try JSONEncoder().encode(record)
      line.append(10)
      guard line.count <= 16384 else { throw Fault("Log entry too large.") }
      let name = "events.jsonl"
      if let file = try folder.inspect(name) {
        if state.active == nil {
          guard file.st_size == 0 else {
            throw Fault("Unregistered nonempty log. Preserve events.jsonl.")
          }
          state.active = Segment(name: name, id: FileID(file), oldest: date)
          try save(state)
        }
        guard FileID(file) == state.active?.id else { throw changed }
        if file.st_size + Int64(line.count) > options.number("logging.fileMiB") * 1_048_576 {
          try rotate(&state, folder)
        }
      }
      if state.active == nil {
        state.active = Segment(name: name, id: try folder.reserve(name), oldest: date)
        try save(state)
      } else if let oldest = state.active?.oldest, date < oldest {
        state.active?.oldest = date
        try save(state)
      }
      try requireSpace(folder.url, Int64(line.count))
      try checkpoint("append")
      try folder.directory { fd in
        let h = openat(fd, name, O_NOFOLLOW | O_WRONLY | O_APPEND | O_CLOEXEC)
        guard h >= 0 else { throw changed }
        defer { close(h) }
        var s = stat()
        guard fstat(h, &s) == 0, FileID(s) == state.active?.id, s.st_nlink == 1 else {
          throw changed
        }
        try FileHandle(fileDescriptor: h, closeOnDealloc: false).write(contentsOf: line)
      }
    }
    try trim(&state, folder, date, options)
    try save(state)
  }

  func rotate(_ state: inout LogIndex, _ folder: Folder) throws {
    guard let active = state.active, let source = try folder.inspect(active.name),
      FileID(source) == active.id
    else { throw changed }
    try requireSpace(folder.url, source.st_size * 2)
    var raw = Data()
    let approved = try folder.fingerprint(active.name) { raw.append($0) }
    guard approved.id == active.id else { throw changed }
    state.active?.hash = approved.hash
    let name = "events-\(UUID()).jsonl.gz"
    let partial = name + ".partial"
    let id = try folder.reserve(partial)
    state.scratch = Segment(name: partial, id: id, oldest: active.oldest)
    try save(state)
    try checkpoint("rotation")
    var data = Data()
    for line in raw.split(separator: 10) where line.count <= 16384 {
      if let fields = try? JSONDecoder().decode(Fields.self, from: line) {
        data.append(try JSONEncoder().encode(Self.sanitize(fields)))
        data.append(10)
      }
    }
    try folder.directory { fd in
      guard try folder.inspect(partial).map(FileID.init) == id,
        let length = UInt32(exactly: data.count)
      else { throw changed }
      let h = openat(fd, partial, O_WRONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
      guard h >= 0 else { throw changed }
      var s = stat()
      guard fstat(h, &s) == 0, FileID(s) == id, s.st_nlink == 1, s.st_size == 0,
        s.st_mode & S_IFMT == S_IFREG, s.st_mode & 0o777 == 0o600, s.st_uid == geteuid(),
        let gz = gzdopen(h, "wb")
      else {
        close(h)
        throw changed
      }
      let count = data.withUnsafeBytes { gzwrite(gz, $0.baseAddress, length) }
      guard gzclose(gz) == Z_OK, count == data.count else { throw changed }
    }
    let file = try folder.fingerprint(partial, sync: true)
    guard file.id == id, try decompress(folder.item(partial)) == data else { throw changed }
    state.scratch?.hash = file.hash
    try save(state)
    guard try folder.fingerprint(active.name) == approved else { throw changed }
    guard try folder.publish(partial, as: name, id: id) else { throw changed }
    try checkpoint("rotated")
    try reconcile(&state, folder)
  }

  func reconcile(_ state: inout LogIndex, _ folder: Folder) throws {
    if let scratch = state.scratch {
      let name = String(scratch.name.dropLast(".partial".count))
      if try folder.inspect(scratch.name) != nil {
        if let active = state.active, let hash = active.hash {
          let current = try folder.fingerprint(active.name)
          guard current.id == active.id, current.hash == hash else { throw changed }
        }
        try folder.remove(scratch.name, scratch.id)
        state.active?.hash = nil
      } else if let file = try folder.inspect(name) {
        guard FileID(file) == scratch.id, try folder.fingerprint(name).hash == scratch.hash else {
          throw changed
        }
        state.archives.append(
          Segment(name: name, id: scratch.id, oldest: scratch.oldest, hash: scratch.hash))
        if let active = state.active, try folder.inspect(active.name) != nil {
          guard let hash = active.hash else { throw changed }
          try folder.remove(active.name, active.id, hash: hash)
        }
        state.active = nil
      }
      state.scratch = nil
      try save(state)
    }
    state.archives = try state.archives.filter { try folder.inspect($0.name) != nil }
    if let active = state.active, try folder.inspect(active.name) == nil { state.active = nil }
  }

  func expired(_ date: Date, _ options: MaintenanceSettings) throws -> [Removal] {
    guard try Access.validate(path, directory: true) else { return [] }
    let state = try index
    guard state.scratch == nil else { throw recoveryRequired }
    return try removals(state, Folder(path), date, options)
  }
  func removals(_ state: LogIndex, _ folder: Folder, _ date: Date, _ options: MaintenanceSettings)
    throws -> [Removal]
  {
    let cutoff = date.addingTimeInterval(-Double(options.number("logging.days")) * 86400)
    var budget = Int64(options.number("logging.totalMiB")) * 1_048_576
    var result = [Removal]()
    for segment in ([state.active].compactMap { $0 } + state.archives.reversed()) {
      guard Self.ownedName(segment.name) else { throw changed }
      guard let file = try folder.inspect(segment.name) else { continue }
      guard FileID(file) == segment.id else { throw changed }
      if segment.oldest < cutoff || file.st_size > budget {
        // After the first capacity miss, evict every older archive too.
        if segment.oldest >= cutoff { budget = 0 }
        let snapshot = try folder.fingerprint(segment.name)
        guard segment.hash == nil || segment.hash == snapshot.hash else { throw changed }
        result.append(
          Removal(
            folder: folder, name: segment.name, file: snapshot, reason: "Log age or byte limit"))
      } else {
        budget -= file.st_size
      }
    }
    return result.reversed()
  }
  func trim(_ state: inout LogIndex, _ folder: Folder, _ date: Date, _ options: MaintenanceSettings)
    throws
  {
    for item in try removals(state, folder, date, options) {
      try folder.remove(item.name, item.file.id, hash: item.file.hash)
      state.archives.removeAll { $0.id == item.file.id }
      if state.active?.id == item.file.id { state.active = nil }
    }
  }

  func decompress(_ url: URL) throws -> Data {
    guard let gz = gzopen(url.path, "rb") else { throw changed }
    defer { gzclose(gz) }
    var buffer = [UInt8](repeating: 0, count: 65536)
    var data = Data()
    while true {
      let n = gzread(gz, &buffer, 65536)
      guard n >= 0 else { throw changed }
      if n == 0 { return data }
      data.append(contentsOf: buffer.prefix(Int(n)))
    }
  }

  func read() throws -> [Fields] {
    guard try Access.validate(path, directory: true) else { return [] }
    let folder = try Folder(path)
    let state = try index
    guard state.scratch == nil else { throw recoveryRequired }
    var records = [Fields]()
    for name in state.archives.map(\.name) + ["events.jsonl"] {
      guard Self.ownedName(name), let file = try folder.inspect(name) else { continue }
      if let segment = state.archives.first(where: { $0.name == name }) {
        guard FileID(file) == segment.id, try folder.fingerprint(name).hash == segment.hash else {
          throw changed
        }
      } else if state.active?.id != FileID(file) {
        throw changed
      }
      let data =
        try name.hasSuffix(".gz")
        ? decompress(folder.item(name)) : Data(contentsOf: folder.item(name))
      for line in data.split(separator: 10) where line.count <= 16384 {
        if let row = try? JSONDecoder().decode(Fields.self, from: line) {
          records.append(Self.sanitize(row))
        }
      }
    }
    return records
  }
}

extension Collector {
  public func logs() throws -> [[String: String]] {
    let book = LogBook(access: access)
    return try access.state(write: false) { try book.locked { try book.read() } }
  }
}
