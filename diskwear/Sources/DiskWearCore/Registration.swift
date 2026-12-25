// Adapted from Telltale's LaunchAgentManager. launchctl print establishes presence only.
import Foundation
import Security
import ServiceManagement

let registrationConflict = Fault(
  "Registration evidence is missing or damaged. Restore matching files from a trusted backup and recheck after login."
)
private let signOut = Fault(
  "Service ownership uncertain. Sign out and back in, then retry repair or removal.")
private let binaryConflict = Fault(
  "Restore the original trusted signed Disk Wear executable before retrying.")

struct AppIdentity: Codable, Equatable, Sendable {
  let path: String
  let signature: String
  let file: FileID

  static func current() throws -> Self {
    guard let caller = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
      throw binaryConflict
    }
    let isApp = Bundle.main.bundleIdentifier == "local.diskwear.app"
    let url =
      isApp
      ? Bundle.main.bundleURL : caller.deletingLastPathComponent().appending(path: "Disk Wear.app")
    guard let bundle = Bundle(url: url), bundle.bundleIdentifier == "local.diskwear.app",
      bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        == diskWearVersion,
      let exe = bundle.executableURL, exe.path == exe.resolvingSymlinksInPath().path,
      exe.deletingLastPathComponent().path == url.appending(path: "Contents/MacOS").path,
      !isApp || caller == exe, FileManager.default.isExecutableFile(atPath: exe.path)
    else { throw binaryConflict }
    var code: SecStaticCode?
    var info: CFDictionary?
    var file = stat()
    guard lstat(exe.path, &file) == 0, file.st_mode & S_IFMT == S_IFREG,
      SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
      SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), nil)
        == errSecSuccess,
      SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        == errSecSuccess,
      let dictionary = info as? [String: Any],
      dictionary[kSecCodeInfoIdentifier as String] as? String == "local.diskwear.app",
      let certificates = dictionary[kSecCodeInfoCertificates as String] as? [SecCertificate],
      !certificates.isEmpty,
      let hash = dictionary[kSecCodeInfoUnique as String] as? Data
    else { throw binaryConflict }
    return Self(path: exe.path, signature: hash.base64EncodedString(), file: FileID(file))
  }
}

enum Presence { case present, absent, denied }

struct Agent: Sendable {
  static let label = "local.diskwear.capture"
  static let name = label + ".plist"
  let directory: URL
  let domain: String
  let identity: @Sendable () throws -> AppIdentity
  let run: @Sendable ([String]) throws -> Int32
  let denied: @Sendable (URL) -> Bool
  var checkpoint: @Sendable (String) -> Void = { _ in }
  var service: String { domain + "/" + Self.label }
  var plist: URL { directory.appending(path: Self.name) }

  static var live: Self {
    Self(
      directory: URL.homeDirectory.appending(path: "Library/LaunchAgents"),
      domain: "gui/\(getuid())",
      identity: AppIdentity.current, run: { try Command().run("/bin/launchctl", $0).status },
      denied: { SMAppService.statusForLegacyPlist(at: $0) == .requiresApproval })
  }
  func presence() throws -> Presence {
    switch try run(["print", service]) {
    case 0: return .present
    case 3, 113: return denied(plist) ? .denied : .absent
    default: throw Fault("Cannot verify launchd service presence.")
    }
  }
  func fingerprint() throws -> Fingerprint? {
    var s = stat()
    if lstat(directory.path, &s) != 0 && errno == ENOENT { return nil }
    guard s.st_uid == geteuid(), s.st_mode & 0o022 == 0 else { throw registrationConflict }
    let folder = try Folder(directory, privateRoot: false)
    guard try folder.inspect(Self.name) != nil else { return nil }
    return try folder.fingerprint(Self.name)
  }
  func contents(_ job: Schedule, _ app: AppIdentity) throws -> Data {
    try PropertyListSerialization.data(
      fromPropertyList: [
        "Label": Self.label,
        "ProgramArguments": [app.path, "--scheduled", job.generation.uuidString],
        "RunAtLoad": true, "StartCalendarInterval": job.cadence.minutes.map { ["Minute": $0] },
        "ProcessType": "Background", "StandardOutPath": "/dev/null",
        "StandardErrorPath": "/dev/null",
      ], format: .xml, options: 0)
  }
}

struct Receipt: Codable, Equatable {
  let domain, label: String
  let app: AppIdentity
  let generation: UUID
  let cadence: Cadence
  let zone: String
  let plist: Fingerprint?
  let bootstrapped: Bool
}

struct Registration {
  let access: Access
  let agent: Agent
  let now: @Sendable () -> Date
  let zone: TimeZone
  private let journal = "RegistrationTransition.json"
  private let receipt = "Registration.json"

  struct State {
    let job: Schedule?
    let proof: Receipt?
    let presence: Presence
    let file: Fingerprint?
  }
  struct Transition: Codable {
    let prior: Schedule?
    let previous: Receipt?
    var intended: Schedule?
    let app: AppIdentity
    var created: Fingerprint?
    var priorLoaded = false
    var confirmed = false
  }

  func inspect() throws -> State {
    let (job, proof) = try access.state(write: false) {
      guard try !Access.validate(access.file(journal)) else {
        throw Fault("Registration interrupted. Retry repair.")
      }
      let proof = try access.load(receipt, or: Optional<Receipt>.none)
      if proof == nil, try Access.validate(access.file(receipt)) { throw registrationConflict }
      return try (access.schedule(), proof)
    }
    let presence = try agent.presence()
    let file = try agent.fingerprint()
    if let job {
      guard let proof, proof.domain == agent.domain, proof.label == Agent.label,
        proof.generation == job.generation, proof.cadence == job.cadence, proof.zone == job.zone,
        job.enabled == proof.bootstrapped, job.enabled == (proof.plist != nil)
      else { throw registrationConflict }
      guard try agent.identity() == proof.app else { throw binaryConflict }
      if job.enabled {
        guard try digest(agent.contents(job, proof.app)) == proof.plist?.hash else {
          throw registrationConflict
        }
        if file == nil && presence == .present { throw signOut }
        if let file, file != proof.plist { throw registrationConflict }
      } else if file != nil || presence != .absent {
        throw registrationConflict
      }
    } else if proof != nil || file != nil || presence != .absent {
      throw registrationConflict
    }
    return State(job: job, proof: proof, presence: presence, file: file)
  }

  func change(_ action: JobAction, _ cadence: Cadence?, _ timeOnly: Bool) throws {
    let old = try inspect()
    var next = old.job
    let requested = cadence ?? .daily("23:55")
    if var job = next {
      if old.file == nil && job.enabled && ![.repair, .remove].contains(action) {
        throw Fault("Startup plist missing. Use repair or remove.")
      }
      switch action {
      case .install:
        guard requested == job.cadence else { throw Fault("Schedule differs. Use update.") }
        return
      case .remove: next = nil
      case .disable:
        guard job.enabled else { return }
        job.enabled = false
        next = job
      case .repair:
        if !job.enabled { return }
      case .enable, .update:
        if action == .enable && job.enabled { return }
        if timeOnly, case .every = job.cadence { throw Fault("--at requires a daily schedule.") }
        if action == .update && requested == job.cadence { return }
        let value = action == .enable ? job.cadence : requested
        next = Schedule(
          generation: job.generation, cadence: value, zone: job.zone,
          enabled: action == .enable || job.enabled,
          next: value.next(after: now(), zone: job.timeZone))
      }
    } else {
      if action == .remove { return }
      guard action == .install else { throw Fault("No schedule installed.") }
      next = Schedule(
        generation: UUID(), cadence: requested, zone: zone.identifier,
        next: requested.next(after: now(), zone: zone))
    }
    if next?.enabled == true { next?.prepareBootstrap() }
    let app = try agent.identity()
    if let prior = old.proof, prior.app != app { throw binaryConflict }
    var change = Transition(prior: old.job, previous: old.proof, intended: next, app: app)
    change.priorLoaded = old.presence == .present
    try save(change)
    do {
      agent.checkpoint("intent")
      if old.presence == .present {
        guard try agent.fingerprint() == old.proof?.plist, try agent.identity() == app,
          try agent.run(["bootout", agent.service]) == 0, try agent.presence() == .absent
        else { throw Fault("Could not unload the registered job.") }
      }
      agent.checkpoint("unloaded")
      if let file = old.file { try withdraw(file) }
      agent.checkpoint("withdrawn")
      try apply(&change)
    } catch {
      let original = error
      try recover()
      throw original
    }
  }

  private func save(_ value: Transition) throws {
    try access.state(write: true) { try access.write(value, journal) }
  }
  private func withdraw(_ file: Fingerprint) throws {
    try Folder(agent.directory, privateRoot: false).remove(Agent.name, file.id, hash: file.hash)
  }
  private func apply(_ change: inout Transition) throws {
    guard try agent.identity() == change.app else { throw binaryConflict }
    if let job = change.intended, job.enabled {
      guard try agent.presence() != .present, try agent.fingerprint() == nil else {
        throw registrationConflict
      }
      if mkdir(agent.directory.path, 0o700) != 0 && errno != EEXIST { throw registrationConflict }
      let folder = try Folder(agent.directory, privateRoot: false)
      let name = ".\(job.generation).partial"
      let id = try folder.reserve(name)
      agent.checkpoint("reserved")
      defer {
        if (try? folder.inspect(name).map(FileID.init)) == id { try? folder.remove(name, id) }
      }
      try folder.write(agent.contents(job, change.app), name, id)
      change.created = try folder.fingerprint(name)
      try save(change)
      agent.checkpoint("prepared")
      guard try folder.publish(name, as: Agent.name, id: id),
        try agent.fingerprint() == change.created,
        try agent.identity() == change.app, try agent.presence() != .present
      else { throw registrationConflict }
      agent.checkpoint("published")
      guard try agent.run(["bootstrap", agent.domain, agent.plist.path]) == 0 else {
        throw Fault("Bootstrap failed. Check Login Items.")
      }
      agent.checkpoint("bootstrap")
      guard try agent.presence() == .present, try agent.fingerprint() == change.created,
        try agent.identity() == change.app
      else { throw signOut }
    } else {
      guard try agent.presence() == .absent, try agent.fingerprint() == nil else {
        throw registrationConflict
      }
    }
    change.confirmed = true
    try save(change)
    agent.checkpoint("confirmed")
    try finish(change)
  }

  private func finish(_ change: Transition) throws {
    try access.state(write: true) {
      if let job = change.intended {
        let proof = Receipt(
          domain: agent.domain, label: Agent.label, app: change.app,
          generation: job.generation, cadence: job.cadence, zone: job.zone, plist: change.created,
          bootstrapped: job.enabled)
        try access.write(job, "Schedule.json")
        try access.write(proof, receipt)
      } else {
        try access.removeState("Schedule.json")
        try access.removeState(receipt)
      }
      // A new cadence resets the displayed baseline. Failure episodes end only
      // after a successful capture, even if their sole evidence is host-side.
      try access.removeState(journal)
    }
  }

  // A journal cannot prove bootstrap. Only a synced successful outcome may be completed.
  func recover() throws {
    guard
      var change = try access.state(
        write: false,
        {
          guard try Access.validate(access.file(journal)) else { return Optional<Transition>.none }
          guard let value = try access.load(journal, or: Optional<Transition>.none) else {
            throw registrationConflict
          }
          return value
        })
    else { return }
    guard try agent.identity() == change.app else { throw binaryConflict }
    let file = try agent.fingerprint()
    if change.confirmed {
      guard file == change.created, (change.intended?.enabled == true) == (file != nil)
      else { throw registrationConflict }
      if file == nil, try agent.presence() != .absent { throw registrationConflict }
      try finish(change)
      return
    }
    if let file {
      if let created = change.created, file == created, let job = change.intended,
        try digest(agent.contents(job, change.app)) == file.hash
      {
        try withdraw(file)
      } else if change.created == nil, file == change.previous?.plist {
        if try agent.presence() == .absent && change.priorLoaded {
          // Bootout succeeded, but withdrawal never completed. Recreate
          // the prior registration using a new bootstrap generation.
          guard let prior = change.prior, let proof = change.previous, proof.bootstrapped,
            proof.app == change.app, proof.generation == prior.generation,
            proof.domain == agent.domain, proof.label == Agent.label,
            try digest(agent.contents(prior, proof.app)) == file.hash
          else { throw registrationConflict }
          try withdraw(file)
        } else {
          try access.state(write: true) { try access.removeState(journal) }
          return
        }
      } else {
        throw registrationConflict
      }
    }
    if let intended = change.intended, intended.enabled {
      let name = ".\(intended.generation).partial"
      let path = agent.directory.appending(path: name).path
      var info = stat()
      if lstat(path, &info) == 0 {
        guard let created = change.created else {
          throw Fault(
            "Cannot prove ownership of \(path). Preserve it outside LaunchAgents before retrying.")
        }
        let folder = try Folder(agent.directory, privateRoot: false)
        try folder.remove(name, created.id, hash: created.hash)
      } else if errno != ENOENT {
        throw Fault("Cannot inspect \(path). Check permissions before retrying.")
      }
    }
    guard try agent.presence() == .absent else { throw signOut }
    change.intended = change.prior
    if change.intended?.enabled == true { change.intended?.prepareBootstrap() }
    change.created = nil
    try save(change)
    try apply(&change)
  }
}

extension Access {
  func removeState(_ name: String) throws {
    let folder = try Folder(root)
    if let file = try folder.inspect(name) { try folder.remove(name, FileID(file)) }
  }
}
