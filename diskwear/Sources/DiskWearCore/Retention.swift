import Foundation

public struct Inventory: Codable, Sendable {
  public var files = [String]()
  public var problems = [String]()
  public var exclusions =
    "Previous roots and other manual destinations are outside inventory. Use verify FILE."
  public var text: String {
    ((files.isEmpty ? ["Empty inventory."] : files) + problems + [exclusions]).joined(
      separator: "\n")
  }
}

struct Removal: Equatable {
  let folder: Folder
  let name: String
  let file: Fingerprint
  let reason: String
  var entry: Entry?
  var output: UUID?
  var description: String { "\(folder.item(name).path) · \(file.size.groupedNumber) bytes · \(reason)" }
}

struct Cleanup: Equatable {
  let state: Manifest
  let options: MaintenanceSettings
  let live: Fingerprint?
  var removals = [Removal]()
  var exclusions = ["Manual backups, exports, diagnostics and unknown files are excluded."]
  var text: String {
    ((removals.isEmpty ? ["Nothing to remove."] : removals.map(\.description)) + exclusions).joined(
      separator: "\n")
  }
}

extension Recovery {
  func inventory() throws -> Inventory {
    let state = try manifest()
    var report = Inventory()
    if let prior = try policy.priorRoot { report.exclusions += " Previous root: \(prior)" }
    for item in [state.automatic, state.safety].compactMap({ $0 }) {
      report.problems.append("Pending publication: \(item.folder.item(item.final).path)")
    }
    for group in Group.allCases {
      var current: Folder?
      do { current = try destination(group, create: false) } catch {
        report.problems.append("\(group.rawValue): \(error.localizedDescription)")
      }
      for entry in state.entries where entry.group == group {
        do {
          guard current == entry.folder else { throw changed }
          try entry.verify()
          report.files.append(entry.url.path)
        } catch { report.problems.append("Missing or invalid: \(entry.url.path)") }
      }
    }
    let manual = access.file("Backups/Manual")
    do {
      if try Access.validate(access.file("Backups"), directory: true),
        try Access.validate(manual, directory: true)
      {
        let folder = try Folder(manual)
        for name in try FileManager.default.contentsOfDirectory(atPath: manual.path).sorted()
        where name.hasPrefix("DiskWear-") && name.hasSuffix(".sqlite") {
          let path = folder.item(name)
          do {
            _ = try folder.inspect(name)
            _ = try Store.inspect(path, compare: false)
            report.files.append(path.path)
          } catch { report.problems.append("Invalid manual backup: \(path.path)") }
        }
      }
    } catch { report.problems.append("Unavailable: \(manual.path)") }
    return report
  }

  func retained(_ entries: [Entry], group: Group, options: MaintenanceSettings) -> Set<FileID> {
    let sorted = entries.reversed().sorted { $0.date > $1.date }
    let keys = group == .automatic ? ["daily", "weekly", "monthly"] : [group.rawValue.lowercased()]
    var keep = Set(entries.filter { $0.pin != nil }.map { $0.file.id })
    for key in keys {
      var seen = Set<String>()
      let limit = options.number("backup.retention." + key)
      for item in sorted {
        let label = group == .automatic ? bucket(item.date, key) : item.name
        if seen.insert(label).inserted { keep.insert(item.file.id) }
        if seen.count == limit { break }
      }
    }
    return keep
  }

  func plan(groups: [Group] = Group.allCases, general: Bool) throws -> Cleanup {
    try checkInspection()
    let state = try manifest()
    let options = try policy
    let live =
      try Access.validate(access.database)
      ? Folder(access.root).fingerprint("DiskWear.sqlite") : nil
    var plan = Cleanup(state: state, options: options, live: live)
    for group in groups {
      if state[group] != nil { throw recoveryRequired }
      if state.blocked.contains(group) {
        plan.exclusions.append("Successful cleanup will resume \(group.rawValue) backups.")
      }
      let root = try destination(group, create: false)
      let entries = state.entries.filter { $0.group == group }
      for entry in entries {
        guard root == entry.folder else { throw changed }
        try entry.verify()
      }
      let keep = retained(entries, group: group, options: options)
      for entry in entries {
        if keep.contains(entry.file.id) {
          plan.exclusions.append("Retained or pinned: \(entry.url.path)")
        } else {
          plan.removals.append(
            Removal(
              folder: entry.folder, name: entry.name, file: entry.file,
              reason: "Outside \(group.rawValue) retention", entry: entry))
        }
      }
    }
    if general {
      for item in state.outputs {
        let path = item.folder.item(item.partial)
        if try item.folder.inspect(item.partial) == nil { continue }
        let snapshot = try item.folder.fingerprint(item.partial)
        guard snapshot.id == item.id,
          date.timeIntervalSince(item.date) >= Double(options.number("storage.temporaryHours"))
            * 3600
        else {
          plan.exclusions.append("Active or unknown: \(path.path)")
          continue
        }
        plan.removals.append(
          Removal(
            folder: item.folder, name: item.partial, file: snapshot,
            reason: "Abandoned user output", output: item.operation))
      }
      plan.removals += try LogBook(access: access).expired(date, options)
    }
    return plan
  }

  func apply(_ plan: Cleanup, groups: [Group]) throws {
    var state = try manifest()
    guard state == plan.state else { throw changed }
    for item in plan.removals {
      if let entry = item.entry {
        guard try destination(entry.group, create: false) == item.folder else { throw changed }
        state.retiring.removeAll { $0.group == entry.group }
        state.retiring.append(entry)
        state.blocked.insert(entry.group)
        try save(state)
      }
      try checkpoint("retire")
      try item.folder.remove(item.name, item.file.id, hash: item.file.hash)
      if let entry = item.entry {
        state.entries.removeAll { $0 == entry }
        state.retiring.removeAll { $0 == entry }
      }
      if let output = item.output { state.outputs.removeAll { $0.operation == output } }
      try save(state)
    }
    state.blocked.subtract(groups)
    try save(state)
  }

  func rotate(_ group: Group) throws {
    do {
      let preview = try plan(groups: [group], general: false)
      if !preview.removals.isEmpty { try apply(preview, groups: [group]) }
    } catch {
      var state = try manifest()
      state.blocked.insert(group)
      try save(state)
      throw error
    }
  }

  func settleRetirement(_ group: Group) throws {
    var state = try manifest()
    guard let item = state.retiring.first(where: { $0.group == group }) else { return }
    guard try destination(item.group, create: false) == item.folder else { throw changed }
    if try item.folder.inspect(item.name) == nil {
      state.entries.removeAll { $0 == item }
    } else {
      try item.verify()
    }
    state.retiring.removeAll { $0 == item }
    try save(state)
  }
}

public struct StorageReport: Codable, Sendable {
  public var categories = [String: Int64]()
  public var problems = [String]()
  public var reclaimable: Int64 = 0
  public var warning = "Below threshold"
  public private(set) var total: Int64 = 0
  public var text: String {
    (categories.keys.sorted().map { "\($0) \((categories[$0] ?? 0).groupedNumber) bytes" } + [
      "\(problems.isEmpty ? "Total":"At least") \(total.groupedNumber) bytes, reclaimable \(reclaimable.groupedNumber) bytes. \(warning)"
    ] + problems).joined(separator: "\n")
  }

  mutating func classify(_ limit: Int) {
    total = categories.values.reduce(0, +)
    if limit == 0 {
      warning = "Warning off"
    } else if total >= limit * 1_048_576 {
      warning = "Threshold reached"
    } else if Double(total) >= Double(limit) * 1_048_576 * 0.9 {
      warning = "90% warning"
    }
  }
}

extension Collector {
  public func inventory() throws -> Inventory {
    try access.state(write: false) { try recovery.inventory() }
  }

  public func clean(general: Bool, dryRun: Bool, confirm: (String) -> Bool) throws -> String {
    let service = recovery
    func preview() throws -> Cleanup { try service.plan(general: general) }
    let plan = try access.state(write: false) {
      try LogBook(access: access).locked { try preview() }
    }
    if dryRun || (plan.removals.isEmpty && plan.state.blocked.isEmpty) { return plan.text }
    guard confirm(plan.text) else { throw Fault("Confirmation required. No change made.") }
    return try access.state(write: false) {
      var applying = false
      do {
        try LogBook(access: access).locked {
          guard try preview() == plan else { throw changed }
          applying = true
          try service.apply(plan, groups: Group.allCases)
        }
      } catch {
        if applying {
          service.evidence.record(.pruning, result: "failure", cause: .init(.pruning, error))
        }
        throw error
      }
      service.evidence.record(.pruning, result: "success")
      return plan.text
    }
  }

  public func storage() throws -> StorageReport {
    try access.state(write: false) {
      let service = recovery
      let state = try service.manifest()
      let options = try service.policy
      var report = StorageReport()
      var seen = Set<FileID>()
      func include(_ folder: Folder, _ name: String, _ category: String, _ expected: FileID? = nil)
      {
        do {
          guard let s = try folder.inspect(name) else {
            if expected != nil { throw changed }
            return
          }
          let id = FileID(s)
          guard expected == nil || expected == id else { throw changed }
          if seen.insert(id).inserted {
            report.categories[category, default: 0] += s.st_blocks * 512
          }
        } catch { report.problems.append("Unavailable: \(folder.item(name).path)") }
      }
      if try Access.validate(access.root, directory: true) {
        let root = try Folder(access.root)
        for name in try FileManager.default.contentsOfDirectory(atPath: access.root.path) {
          if name.hasPrefix("DiskWear.sqlite") {
            include(root, name, "Database")
          } else if name.hasSuffix(".json") || name.hasSuffix(".lock") {
            include(root, name, "Operational")
          }
        }
        if let op = state.replacement { include(root, op.name, "Staging") }
        if try Access.validate(access.file("Logs"), directory: true) {
          let folder = try Folder(access.file("Logs"))
          for name in try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
          where LogBook.ownedName(name) {
            include(folder, name, "Logs")
          }
        }
      }
      for item in state.entries {
        include(item.folder, item.name, item.group.rawValue, item.file.id)
      }
      for item in state.outputs + [state.automatic, state.safety].compactMap({ $0 }) {
        include(item.folder, item.partial, "Staging")
        if item.group != nil, let file = item.verified {
          include(item.folder, item.final, "Staging", file.id)
        }
      }
      if let external = options.external, (try? Folder(external.url)) != external {
        report.problems.append("Automatic volume unavailable.")
      }
      do {
        let preview = try LogBook(access: access).locked { try service.plan(general: true) }
        for item in preview.removals {
          if let s = try item.folder.inspect(item.name) { report.reclaimable += s.st_blocks * 512 }
        }
      } catch { report.problems.append("Reclaimable total incomplete.") }
      report.classify(options.number("storage.warningMiB"))
      return report
    }
  }
}
