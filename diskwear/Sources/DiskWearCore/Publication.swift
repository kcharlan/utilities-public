import Foundation

enum Group: String, Codable, CaseIterable, Sendable {
  case automatic = "Automatic"
  case restore = "Restore"
  case maintenance = "Maintenance"
}

struct Entry: Codable, Equatable, Sendable {
  let folder: Folder
  let name: String
  let file: Fingerprint
  let group: Group
  let date: Date
  var pin: UUID?
  var url: URL { folder.item(name) }
  func verify() throws {
    guard try folder.fingerprint(name) == file else { throw changed }
    _ = try Store.inspect(url, compare: false)
    guard try folder.fingerprint(name) == file else { throw changed }
  }
}

struct Publication: Codable, Equatable {
  let operation: UUID
  let group: Group?
  let parent: UUID?
  let folder: Folder
  let date: Date
  let partial: String
  var final: String
  var id: FileID?
  var verified: Fingerprint?
  var stamp: String?
  var bucket: String?
  var context: UUID?
}

struct Manifest: Codable, Equatable {
  var rootToken: UUID?
  var entries = [Entry]()
  var blocked = Set<Group>()
  var automatic: Publication?
  var safety: Publication?
  var outputs = [Publication]()
  var lastStamp: String?
  var lastVerified: Fingerprint?
  var lastBucket: String?
  var lastAutomatic: Date?
  var retry: Date?
  var replacement: Replacement?
  var retiring = [Entry]()

  subscript(_ group: Group) -> Publication? {
    get { group == .automatic ? automatic : safety }
    set { if group == .automatic { automatic = newValue } else { safety = newValue } }
  }
}

struct Recovery {
  let access: Access
  var date: Date
  let zone: TimeZone
  var backupDiagnostic: @Sendable (String) -> Void = Recovery.standardError
  static func standardError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
  }
  let context = UUID()
  let started = Date()
  var evidence: Evidence { Evidence(access: access, operation: context, started: started) }
  var checkpoint: (String) throws -> Void = { _ in }
  var policy: MaintenanceSettings { get throws { try access.settings().policy } }
  func manifest() throws -> Manifest {
    var state = try access.load("Recovery.json", or: Manifest())
    let token = try policy.rootToken
    if token != state.rootToken {
      guard state.automatic == nil else { throw recoveryRequired }
      state.entries.removeAll { $0.group == .automatic }
      state.blocked.remove(.automatic)
      state.lastStamp = nil
      state.lastVerified = nil
      state.retry = nil
      state.retiring.removeAll { $0.group == .automatic }
      state.rootToken = token
    }
    return state
  }
  func save(_ state: Manifest) throws { try access.write(state, "Recovery.json") }
  func checkInspection() throws {
    guard try manifest().replacement == nil else { throw recoveryRequired }
  }

  func destination(_ group: Group, create: Bool) throws -> Folder? {
    let root: URL
    if group == .automatic, let external = try policy.external {
      guard try Folder(external.url) == external else { throw changed }
      root = external.url
    } else {
      root = access.file("Backups")
      guard try Access.validate(root, directory: true) else {
        if !create { return nil }
        throw changed
      }
    }
    let path = root.appendingPathComponent(group.rawValue)
    if create { try Access.ensureDirectory(path) }
    guard try Access.validate(path, directory: true) else { return nil }
    return try Folder(path)
  }

  func bucket(_ date: Date, _ unit: String) -> String {
    var calendar = Calendar(identifier: .iso8601)
    calendar.timeZone = zone
    let c = calendar.dateComponents(
      [.year, .month, .day, .yearForWeekOfYear, .weekOfYear], from: date)
    if unit == "weekly" { return "W\(c.yearForWeekOfYear!)-\(c.weekOfYear!)" }
    let month = "\(c.year!)-\(c.month!)"
    return unit == "monthly" ? month : month + "-\(c.day!)"
  }

  func reservation(_ folder: Folder, group: Group?, parent: UUID?, stem: String, ext: String)
    -> Publication
  {
    let operation = UUID()
    let timestamp = date.ISO8601Format().replacingOccurrences(of: ":", with: "-")
    return Publication(
      operation: operation, group: group, parent: parent, folder: folder, date: date,
      partial: ".\(operation).partial", final: "\(stem)-\(timestamp).\(ext)")
  }

  func move(_ item: inout Publication, persist: (Publication) throws -> Void) throws {
    let base = item.final
    guard let expected = item.verified else { throw changed }
    var suffix = 0
    while true {
      if suffix > 0 {
        let path = base as NSString
        item.final = "\(path.deletingPathExtension)-\(suffix).\(path.pathExtension)"
      }
      try persist(item)
      try checkpoint("beforeRename")
      guard try item.folder.fingerprint(item.partial) == expected else { throw changed }
      if try item.folder.publish(item.partial, as: item.final, id: expected.id) { break }
      suffix += 1
    }
    try checkpoint("published")
  }

  func managed(_ group: Group, parent: UUID? = nil) throws {
    try settleRetirement(group)
    try reconcile(group)
    var state = try manifest()
    guard !state.blocked.contains(group), let folder = try destination(group, create: true) else {
      throw Fault("Backup paused. Resolve the destination and run cleanup.")
    }
    guard state.entries.filter({ $0.group == group }).allSatisfy({ $0.folder == folder }) else {
      throw Fault("Backup directory was replaced. Restore the original directory.")
    }
    let source = try Store.inspect(access.database, compare: false)
    let size = try Folder(access.root).fingerprint("DiskWear.sqlite").size
    try requireSpace(folder.url, 2 * size)
    try checkpoint("beforeReservation")
    var item = reservation(folder, group: group, parent: parent, stem: "DiskWear", ext: "sqlite")
    item.context = context
    item.stamp = source.stamp
    item.bucket = try bucket(date, policy["backup.frequency"])
    func persist(_ candidate: Publication) throws {
      state[group] = candidate
      try save(state)
    }
    try persist(item)
    try checkpoint("reserved")
    let reserved = try folder.reserve(item.partial)
    item.id = reserved
    try checkpoint("created")
    try persist(item)
    try checkpoint("registered")
    let verified = try Store.snapshot(
      access.database, folder.item(item.partial), reserved: reserved,
      compare: policy["backup.verify"] == "true"
    ) {
      try checkpoint("midSnapshot")
    }
    try checkpoint("snapshot")
    guard try folder.fingerprint(item.partial) == verified else { throw changed }
    item.verified = verified
    try move(&item, persist: persist)
    try reconcile(group)
    guard try manifest().entries.contains(where: { $0.file == item.verified }) else {
      throw Fault("Published backup failed verification.")
    }
  }

  func reconcile(_ group: Group) throws {
    var state = try manifest()
    guard let item = state[group], let actual = item.group else { return }
    let folder = item.folder
    let conflict = Fault(
      "Uncertain backup. Preserve \(folder.item(item.partial).path) and \(folder.item(item.final).path)."
    )
    guard try destination(actual, create: false) == folder else { throw conflict }
    if let partial = try folder.inspect(item.partial) {
      guard let id = item.id, FileID(partial) == id else { throw conflict }
      try checkpoint("removePartial")
      try folder.remove(item.partial, id)
    } else if let expected = item.verified, let final = try folder.inspect(item.final) {
      guard FileID(final) == expected.id else { throw conflict }
      let log = Evidence(
        access: access, operation: item.context ?? item.operation, started: started)
      let trigger = actual == .automatic ? "automatic" : "manual"
      let entry = Entry(
        folder: folder, name: item.final, file: expected, group: actual, date: item.date,
        pin: item.parent)
      let observed: Fingerprint
      do {
        try checkpoint("verifyFinal")
        observed = try folder.fingerprint(item.final)
      } catch {
        log.record(
          .verification, result: "failure", cause: .init(.verification, error), trigger: trigger)
        throw error
      }
      if observed != expected {
        try checkpoint("removeInvalid")
        try folder.remove(item.final, expected.id, hash: observed.hash)
        log.record(.verification, result: "failure", cause: .invalidSnapshot, trigger: trigger)
      } else {
        try log.measured(.verification, trigger: trigger) { try entry.verify() }
        state.entries.append(entry)
        if actual == .automatic {
          state.lastStamp = item.stamp
          state.lastVerified = entry.file
          state.lastBucket = item.bucket
          state.lastAutomatic = item.date
          state.retry = nil
        }
      }
    }
    state[group] = nil
    try save(state)
  }

  func automatic() throws {
    let options = try policy
    guard options["backup.enabled"] == "true", try Access.validate(access.database) else { return }
    var state = try manifest()
    if let retry = state.retry, date < retry { return }
    do {
      let outstanding = state.automatic
      try reconcile(.automatic)
      state = try manifest()
      if let outstanding, state.entries.contains(where: { $0.file == outstanding.verified }) {
        finishAutomaticRotation()
      }
      let frequency = options["backup.frequency"]
      let key = bucket(date, frequency)
      guard state.lastBucket != key,
        state.lastAutomatic.map({ bucket($0, frequency) != key && date >= $0 }) ?? true
      else { return }
      let stamp = try Store.inspect(access.database, compare: false).stamp
      if options["backup.changedOnly"] == "true", state.lastStamp == stamp,
        let entry = state.entries.first(where: {
          $0.group == .automatic && $0.file == state.lastVerified
        }),
        try destination(.automatic, create: false) == entry.folder, (try? entry.verify()) != nil
      {
        return
      }
      try managed(.automatic)
      finishAutomaticRotation()
      evidence.record(.backup, result: "success", trigger: "automatic")
    } catch {
      var failed = try manifest()
      failed.retry = date.addingTimeInterval(3600)
      try save(failed)
      evidence.record(
        .backup, result: "failure", cause: .init(.backup, error), trigger: "automatic")
      throw error
    }
  }

  func afterChange() {
    do { try automatic() } catch {
      backupDiagnostic("Automatic backup unavailable. \(error.localizedDescription)")
    }
  }

  private func finishAutomaticRotation() {
    do { try rotate(.automatic) } catch {
      evidence.record(
        .pruning, result: "failure", cause: .init(.pruning, error), trigger: "automatic")
      FileHandle.standardError.write(
        Data(
          "Automatic copy verified. Cleanup blocked. Check inventory before retrying cleanup.\n"
            .utf8))
    }
  }

  func reclaimCompletedOutputs() throws {
    var state = try manifest()
    let count = state.outputs.count
    state.outputs.removeAll { item in
      do { return try item.folder.inspect(item.partial) == nil } catch { return false }
    }
    if state.outputs.count != count { try save(state) }
  }

  func output(
    folder: Folder, stem: String, ext: String, bytes: Int64,
    write: (URL, FileID) throws -> Void, validate: (URL) throws -> Void
  ) throws -> URL {
    // Once the partial is absent, any published user file is permanently outside management.
    try reclaimCompletedOutputs()
    var state = try manifest()
    guard state.outputs.count < 32 else {
      throw Fault("Too many outstanding outputs. Run cleanup.")
    }
    try requireSpace(folder.url, bytes)
    var item = reservation(folder, group: nil, parent: nil, stem: stem, ext: ext)
    func persist(_ value: Publication?) throws {
      state.outputs.removeAll { $0.operation == item.operation }
      if let value { state.outputs.append(value) }
      try save(state)
    }
    try persist(item)
    do {
      let reserved = try folder.reserve(item.partial)
      item.id = reserved
      try persist(item)
      let path = folder.item(item.partial)
      try write(path, reserved)
      item.verified = try folder.fingerprint(item.partial, sync: true)
      guard item.verified?.id == item.id else { throw changed }
      try validate(path)
      guard try folder.fingerprint(item.partial) == item.verified else { throw changed }
      let token = item.operation
      try move(&item) { value in
        state.outputs.removeAll { $0.operation == token }
        state.outputs.append(value)
        try save(state)
      }
      let result = folder.item(item.final)
      try persist(nil)
      do {
        try evidence.measured(.verification) {
          try checkpoint("manualVerification")
          guard try folder.fingerprint(item.final) == item.verified else { throw changed }
          try validate(result)
        }
      } catch { throw Fault("Verification failed. Inspect \(result.path)") }
      return result
    } catch {
      if let id = item.id, (try? folder.remove(item.partial, id)) != nil { try? persist(nil) }
      throw error
    }
  }
}

extension Collector {
  var recovery: Recovery {
    #if DEBUG
      if let directory = ProcessInfo.processInfo.environment["DISKWEAR_TEST_ROOT"],
        access.root == URL(fileURLWithPath: directory).appending(path: "state"),
        let phase = ProcessInfo.processInfo.environment["DISKWEAR_TEST_CRASH_PHASE"]
      {
        return Recovery(access: access, date: now(), zone: zone, backupDiagnostic: backupDiagnostic)
        { point in
          if phase == point { _exit(88) }
        }
      }
    #endif
    return Recovery(access: access, date: now(), zone: zone, backupDiagnostic: backupDiagnostic)
  }

  public func backup(output: URL? = nil) throws -> URL {
    try access.capture {
      try access.state(write: true) {
        let service = recovery
        return try service.evidence.measured(.backup) {
          try service.resume()
          let manual = output ?? access.file("Backups/Manual")
          if output == nil { try Access.ensureDirectory(manual) }
          let folder = try Folder(manual, privateRoot: output == nil)
          let size = try Folder(access.root).fingerprint("DiskWear.sqlite").size
          let compare = try service.policy["backup.verify"] == "true"
          var approved: Fingerprint?
          let result = try service.output(
            folder: folder, stem: "DiskWear", ext: "sqlite", bytes: 2 * size
          ) {
            approved = try Store.snapshot(access.database, $0, reserved: $1, compare: compare)
          } validate: {
            guard try folder.fingerprint($0.lastPathComponent) == approved else { throw changed }
            _ = try Store.inspect($0, compare: compare)
          }
          return result
        }
      }
    }
  }
}
