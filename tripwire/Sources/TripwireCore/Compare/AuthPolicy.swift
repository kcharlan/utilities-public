import Foundation

public enum AccountControl: String, Codable, Sendable { case member, guest, absent }

public struct AuthEvidence: Sendable, Equatable {
  public var form: Bool?
  public var control: AccountControl?
  public var readable = false
  public var missingTarget: Bool

  public init(form: Bool? = nil, control: AccountControl? = nil, missingTarget: Bool = false) {
    self.form = form
    self.control = control
    self.missingTarget = missingTarget
  }
}

extension Capture {
  public var auth: AuthEvidence {
    get { transient.auth }
    set { transient.auth = newValue }
  }
}

public enum AuthReason: String, Codable, Sendable { case unauthorized, form, guest, unverified }

public struct AuthEpisode: Equatable, Codable, Sendable {
  public let id: UUID
  public let initial: AuthReason
  public var latest: AuthReason
  public var accepted = false

  public init(_ reason: AuthReason) {
    id = UUID()
    initial = reason
    latest = reason
  }
}

public struct AuthState: Equatable, Codable, Sendable {
  // A learned control (including absence) implies a verified form-free pair.
  public var learned: AccountControl?
  public var possible = false
  public var episode: AuthEpisode?
  public init() {}
}

public struct CookieIdentity: Hashable, Sendable {
  private let name, host, path: String
  public init?(name: String, domain: String, path: String, secure: Bool, httpOnly: Bool,
               expires: Date?, at now: Date, url: URL) {
    let host = domain.lowercased()
    let normalized = domain.hasPrefix(".") ? String(host.dropFirst()) : String(host)
    let request = url.path(percentEncoded: true)
    let target = request.isEmpty ? "/" : request
    guard secure, httpOnly, url.scheme?.lowercased() == "https",
          url.host()?.lowercased() == normalized, expires.map({ $0 > now }) ?? true,
          path.hasPrefix("/"), target == path || target.hasPrefix(path.hasSuffix("/") ? path : path + "/")
    else { return nil }
    self.name = name
    self.host = normalized
    self.path = path
  }
}

struct AuthAssessment: Equatable, Sendable {
  var blocked: AuthReason?
  var eligible = false
  var possible = false
  var learn: AccountControl?

  static func assess(_ page: PageSnapshot, _ first: LoadResult, _ second: LoadResult?) -> Self {
    let learned = page.auth.learned
    let fallback = Self(blocked: page.auth.episode == nil ? nil : .unverified)
    guard case .loaded(let a) = first, case .loaded(let b) = second,
          a.status > 0, a.status == b.status,
          a.locationKey(options: page.options) == b.locationKey(options: page.options)
    else { return fallback }
    if a.status == 401 { return Self(blocked: .unauthorized) }
    guard (200...299).contains(a.status) else { return fallback }

    let landing = b.locationKey(options: page.options)
    let complete = a.quality == .complete && b.quality == .complete
    let control = complete && a.auth.control == b.auth.control ? a.auth.control : nil
    func qualifies(_ capture: Capture) -> Bool {
      guard capture.auth.form == true else { return false }
      if capture.quality == .complete { return true }
      return capture.quality == .incomplete && capture.auth.missingTarget
    }
    let forms = qualifies(a) && qualifies(b)
    let moved = landing != (page.referenceLocation ?? page.addressKey)
    let lostMember = learned == .member && (control == .absent || control == .guest)
    if forms && (moved || (learned != nil && (page.cookieLoss || lostMember))) {
      return Self(blocked: .form)
    }
    if learned == .member && control == .guest { return Self(blocked: .guest) }
    func readable(_ sample: Capture) -> Bool {
      if page.mode == .newLinks {
        return sample.auth.readable && sample.auth.form == false &&
          page.options.linkRule?.validInventory(sample.linkKeys ?? []) == true
      }
      return !sample.textLines.isEmpty || (page.options.effectiveRegions.scope == .selectedRegions &&
        page.mode == .any && sample.auth.readable && !sample.imageURLs.isEmpty)
    }
    guard let control, let form = a.auth.form, form == b.auth.form,
          page.allows(landing), readable(a), readable(b),
          page.options.requiredText.map({ Comparison.contains(a, phrase: $0) && Comparison.contains(b, phrase: $0) }) ?? true
    else { return fallback }
    if page.auth.episode != nil && (form || control == .guest || (learned == .member && control != .member)) {
      return fallback
    }
    let possible = learned == .member && control == .absent && page.cookieLoss
    return Self(eligible: true, possible: possible, learn: form || possible ? nil : control)
  }
}

extension PageSnapshot {
  var referenceLocation: String? { baseline?.locationKey(options: options) ?? retainedLocation }
  func allows(_ landing: String) -> Bool {
    referenceLocation == nil || referenceLocation == landing || landing == addressKey
  }
}
