import Darwin
import Foundation

struct Replacement: Codable, Equatable {
  enum Kind: String, Codable { case restore, compact, upgrade, transfer }
  let id: UUID
  let kind: Kind
  let folder: Folder
  let old: Fingerprint?
  let name: String
  var context: UUID?
  var staging: FileID?
  var candidate: Fingerprint?
  var committed = false
  var group: Group { kind == .restore ? .restore : .maintenance }
}

struct RestoreInput {
  let source: URL
  let original: Fingerprint
  let bytes: Data
  let approved: String
  let summary: Summary
  func check() throws {
    try Store.standalone(source)
    guard
      try Folder(source.deletingLastPathComponent(), privateRoot: false).fingerprint(
        source.lastPathComponent) == original,
      digest(bytes) == approved
    else { throw changed }
  }
}

struct LivePreview: Equatable {
  let file: Fingerprint?
  let summary: Summary?
  let settings: Settings
  var description: String { summary?.description ?? "No live history" }
}

extension Recovery {
  private func checkSafety(_ op: Replacement) throws {
    guard op.old != nil else { return }
    let state = try manifest()
    let linked = state.entries.filter { $0.pin == op.id }
    guard state.replacement == op, linked.count == 1, let safety = linked.first,
      safety.group == op.group, try destination(op.group, create: false) == safety.folder
    else { throw Fault("Required safety copy is unavailable. Preserve rollback files.") }
    try safety.verify()
  }

  func livePreview() throws -> LivePreview {
    try checkInspection()
    let settings = try access.settings()
    guard try Access.validate(access.database) else {
      return LivePreview(file: nil, summary: nil, settings: settings)
    }
    let folder = try Folder(access.root)
    let file = try folder.fingerprint("DiskWear.sqlite")
    let summary = try Store.inspect(access.database)
    if summary.schema == 1 {
      // Compare against an upgraded disposable copy without touching live state.
      let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
        "diskwear-\(UUID())")
      try Access.ensureDirectory(scratch)
      defer { try? FileManager.default.removeItem(at: scratch) }
      try requireSpace(scratch, 2 * file.size)
      let path = scratch.appendingPathComponent("previous.sqlite")
      try FileManager.default.copyItem(at: access.database, to: path)
      try Store(path, write: true, allowPrevious: true).upgrade()
      guard try summary.sameHistory(Store.inspect(path)) else { throw changed }
    }
    guard try folder.fingerprint("DiskWear.sqlite") == file else { throw changed }
    return LivePreview(file: file, summary: summary, settings: settings)
  }

  func prepare(_ url: URL, live: LivePreview) throws -> RestoreInput {
    try Store.standalone(url)
    let source = try Folder(url.deletingLastPathComponent(), privateRoot: false)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("diskwear-\(UUID())")
    try Access.ensureDirectory(root)
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = try Folder(root)
    let name = "candidate.sqlite"
    let path = folder.item(name)
    guard let s = try source.inspect(url.lastPathComponent) else { throw changed }
    try requireSpace(root, 2 * s.st_size)
    var raw = Data()
    let original = try source.fingerprint(url.lastPathComponent) { raw.append($0) }
    guard original.id != live.file?.id, try source.fingerprint(url.lastPathComponent) == original
    else { throw changed }
    try Store.standalone(url)
    try folder.write(raw, name, folder.reserve(name))
    let summary = try Store.inspect(path)
    do {
      let store = try Store(path, write: true, allowPrevious: true)
      try store.upgrade()
      let active = live.summary?.active
      let match = try store.scalar(
        "SELECT fingerprint FROM series JOIN devices ON devices.id=series.device WHERE series.id=?",
        [active])
      let binding = match != nil && match == live.summary?.fingerprint ? active : nil
      try store.transaction {
        try store.execute("DELETE FROM pending")
        try store.execute(
          "UPDATE metadata SET active=?,generation=?,rebind=?",
          [binding, UUID().uuidString, binding == nil ? "1" : "0"])
      }
    }
    _ = try Store.inspect(path)
    let approved = try folder.fingerprint(name)
    let bytes = try Data(contentsOf: path)
    guard digest(bytes) == approved.hash else { throw changed }
    return RestoreInput(
      source: url, original: original, bytes: bytes, approved: approved.hash, summary: summary)
  }

  // Called with the capture and state locks held. A transfer can supply both a builder
  // and a validator. Validate once before switching and again before committing.
  @discardableResult
  func replace(
    _ kind: Replacement.Kind, input: RestoreInput? = nil,
    build: (Store) throws -> Void = { _ in }, validate: (Store) throws -> Void = { _ in }
  ) throws -> String {
    try checkInspection()
    try access.reconcileSlot(includeGaps: true)
    if try Access.validate(access.database) {
      try evidence.reconcileClosures(Store(access.database, write: false, allowPrevious: true))
    }
    try input?.check()
    let before = try livePreview()
    if kind == .compact, (before.summary?.freePages ?? 0) == 0 { return "No free pages." }
    let folder = try Folder(access.root)
    let size = before.file?.size ?? 0
    try requireSpace(folder.url, 2 * size + 2 * max(size, Int64(input?.bytes.count ?? 0)))
    var state = try manifest()
    let id = UUID()
    var op = Replacement(
      id: id, kind: kind, folder: folder, old: before.file, name: ".\(id).replacement")
    op.context = context
    func persist() throws {
      state = try manifest()
      state.replacement = op
      try save(state)
    }
    try persist()
    do {
      try checkpoint("parent")
      if before.file != nil {
        try evidence.measured(.backup) { try managed(op.group, parent: id) }
        try checkpoint("safety")
      }
      let path = folder.item(op.name)
      let staging = try folder.reserve(op.name)
      op.staging = staging
      try persist()
      try checkpoint("staging")
      guard try folder.inspect(op.name).map(FileID.init) == staging else { throw changed }
      if let input {
        try folder.write(input.bytes, op.name, staging)
      } else {
        if before.file != nil {
          try Store.snapshot(access.database, path, reserved: staging, compare: true)
        } else {
          guard kind == .transfer else { throw changed }
          _ = try Store(path, write: true, creating: true)
        }
        guard try folder.inspect(op.name).map(FileID.init) == staging else { throw changed }
        let db = try Store(path, write: true, allowPrevious: true)
        try db.upgrade()
        try db.transaction {
          try build(db)
          try db.execute("UPDATE metadata SET generation=?", [UUID().uuidString])
        }
      }
      let candidate = try Store.inspect(path)
      if kind == .compact || kind == .upgrade {
        guard before.summary?.sameHistory(candidate) == true else { throw changed }
      }
      try validate(Store(path, write: false))
      let ready = try folder.fingerprint(op.name, sync: true)
      guard ready.id == staging, input == nil || ready.hash == input?.approved else {
        throw changed
      }
      op.candidate = ready
      try persist()
      try checkpoint("switch")
      try input?.check()
      try Store.standalone(path)
      if before.file != nil {
        try Store.standalone(access.database)
        guard try folder.fingerprint("DiskWear.sqlite") == before.file else { throw changed }
      }
      guard try folder.fingerprint(op.name) == ready else { throw changed }
      try checkSafety(op)
      try switchFiles(op)
      try checkpoint("switched")
      guard try folder.fingerprint("DiskWear.sqlite") == ready,
        try Store.inspect(access.database) == candidate
      else { throw changed }
      try validate(Store(access.database, write: false))
      try checkpoint("validated")
      try checkSafety(op)
      op.committed = true
      try persist()
    } catch {
      let original = error
      let phase: Evidence.Phase = kind == .restore ? .restore : .maintenance
      evidence.record(phase, result: "failure", cause: .init(phase, error))
      do { try recoverReplacement() } catch {
        throw Fault(
          "Recovery blocked. Preserve \(access.database.path) and \(folder.item(op.name).path). \(error.localizedDescription)"
        )
      }
      throw original
    }
    let result =
      "\(kind.rawValue) complete. \(size.groupedNumber) bytes before, \((op.candidate?.size ?? 0).groupedNumber) bytes after."
    evidence.record(kind == .restore ? .restore : .maintenance, result: "success")
    do {
      try checkpoint("committed")
      try recoverReplacement()
    } catch { return result + " Cleanup pending. \(error.localizedDescription)" }
    afterChange()
    return result
  }

  private func switchFiles(_ op: Replacement) throws {
    try op.folder.directory { fd in
      let flag = op.old == nil ? RENAME_EXCL : RENAME_SWAP
      guard renameatx_np(fd, op.name, fd, "DiskWear.sqlite", UInt32(flag)) == 0, fsync(fd) == 0
      else { throw changed }
    }
  }

  func recoverReplacement() throws {
    guard let op = try manifest().replacement else { return }
    try reconcile(op.group)
    var state = try manifest()
    let folder = op.folder
    guard try Folder(access.root) == folder else { throw changed }
    let live = "DiskWear.sqlite"
    let current = try folder.inspect(live) == nil ? nil : folder.fingerprint(live)
    let other = try folder.inspect(op.name).map(FileID.init)
    if op.committed {
      guard let candidate = op.candidate, candidate == current else { throw changed }
      if op.kind == .restore { try access.reconcileSlot(restored: true) }
      if let other {
        guard let old = op.old, other == old.id else { throw changed }
        try checkSafety(op)
        try folder.remove(op.name, other, hash: old.hash)
      }
    } else {
      if let candidate = op.candidate, candidate == current {
        try checkpoint("rollback")
        if let old = op.old {
          guard try folder.fingerprint(op.name) == old else { throw changed }
          try switchFiles(op)
        } else {
          try folder.remove(live, candidate.id, hash: candidate.hash)
        }
      } else if current != op.old {
        throw changed
      }
      if let id = try folder.inspect(op.name).map(FileID.init) {
        guard id == op.staging else { throw changed }
        let path = folder.item(op.name)
        if try Access.validate(URL(fileURLWithPath: path.path + "-journal")) {
          _ = try Store(path, write: true, allowPrevious: true).scalar("PRAGMA user_version")
        }
        try Store.standalone(path)
        try folder.remove(op.name, id)
      }
    }
    let published = state.entries.contains { $0.pin == op.id }
    for index in state.entries.indices where state.entries[index].pin == op.id {
      state.entries[index].pin = nil
    }
    state.replacement = nil
    try save(state)
    Evidence(access: access, operation: op.context ?? op.id, started: started).record(
      .maintenance, result: "success", recovery: op.committed ? "committed" : "rollback")
    if published {
      do { try rotate(op.group) } catch {
        FileHandle.standardError.write(Data("Safety copy cleanup pending.\n".utf8))
      }
    }
  }

  func resume() throws {
    do { try recoverReplacement() } catch {
      if let op = try manifest().replacement {
        throw Fault(
          "Recovery blocked. Preserve \(access.database.path) and \(op.folder.item(op.name).path). \(error.localizedDescription)"
        )
      }
      throw error
    }
    try reclaimCompletedOutputs()
    if try Access.validate(access.database) {
      // SQLite must replay a hot DELETE journal before inspecting or moving the file.
      let version = try Store(access.database, write: true, allowPrevious: true).scalar(
        "PRAGMA user_version")
      if version == "1" { try replace(.upgrade) }
    }
  }
}

extension Collector {
  public func verify(_ file: URL? = nil) throws -> String {
    try access.state(write: false) {
      if let file {
        let root = try Folder(file.deletingLastPathComponent(), privateRoot: false)
        let before = try root.fingerprint(file.lastPathComponent)
        let summary = try Store.inspect(file)
        guard try root.fingerprint(file.lastPathComponent) == before else { throw changed }
        return summary.description
      }
      return try recovery.livePreview().description
    }
  }

  public func rebuild(restore: URL? = nil, dryRun: Bool, confirm: (String) -> Bool) throws -> String
  {
    let service = recovery
    let (live, input) = try access.state(write: false) {
      let live = try service.livePreview()
      return (live, try restore.map { try service.prepare($0, live: live) })
    }
    var preview = "Live: \(live.description)"
    if let file = live.file { preview += "\nSHA-256 \(file.hash)" }
    if let input {
      preview +=
        "\nRestore \(input.source.path): \(input.summary.description)\nSHA-256 \(input.original.hash)"
    } else {
      guard let pages = live.summary?.freePages, pages > 0 else {
        return preview + "\nNo free pages."
      }
      preview += "\nCompact \(pages) free pages."
    }
    if dryRun { return preview }
    guard confirm(preview) else { throw Fault("Confirmation required. No change made.") }
    try input?.check()
    return try access.capture {
      try access.state(write: true) {
        guard try service.livePreview() == live else { throw changed }
        return try service.replace(input == nil ? .compact : .restore, input: input)
      }
    }
  }

  public func startup() throws {
    try access.capture {
      try access.state(write: true) {
        let service = recovery
        try service.resume()
        try access.reconcileSlot(allowDamagedSchedule: true, includeGaps: true)
        if try Access.validate(access.database) {
          let db = try Store(access.database, write: true)
          try service.evidence.reconcileClosures(db)
          try db.transaction { try service.evidence.reconcile(db) }
        }
        for group in Group.allCases {
          do { try service.settleRetirement(group) } catch {
            FileHandle.standardError.write(Data("Backup cleanup pending.\n".utf8))
          }
        }
        service.evidence.record(.startup, result: "success", trigger: "startup")
        service.afterChange()
      }
    }
  }
  public func shutdown() {
    Evidence(access: access).record(.shutdown, result: "success", trigger: "shutdown")
  }
}
