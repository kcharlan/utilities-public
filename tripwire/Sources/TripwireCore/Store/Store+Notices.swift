import Foundation

public struct NoticeHead: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable { case change, failure, recovery, auth }
  public let pageID: Int64
  public let kind: Kind
  public let episode: String
  public let revision: Int
  public var accepted = false
  public var channel: String { kind == .auth ? "auth" : kind == .change ? "change" : "failure" }
  public var queue: String { "\(channel)-\(pageID)" }
  // Immutable inputs keep the exact system identifier stable across restarts.
  public var id: String { "\(queue)-\(kind.rawValue)-\(episode)-\(revision)" }
}

extension AuthEpisode {
  public func head(for pageID: Int64) -> NoticeHead {
    NoticeHead(pageID: pageID, kind: .auth, episode: id.uuidString, revision: 0, accepted: accepted)
  }
}

extension Store {
  public func noticeHeads() throws -> [NoticeHead] {
    let auth = try query("SELECT page_id FROM observations") { Int64($0.int(0)) }
      .compactMap { try noticeHead($0, channel: "auth") }
    return try auth + query("SELECT payload FROM delivery") { try StoreJSON.decode(NoticeHead.self, from: $0.text(0)) }
  }
  public func noticeHead(_ pageID: Int64, channel: String) throws -> NoticeHead? {
    if channel == "auth" {
      guard let episode = try observation(pageID).auth?.episode else { return nil }
      return episode.head(for: pageID)
    }
    return try query("SELECT payload FROM delivery WHERE page_id=? AND channel=?", [.int(pageID), .text(channel)]) {
      try StoreJSON.decode(NoticeHead.self, from: $0.text(0))
    }.first
  }
  func discardNotice(_ id: Int64, channel: String) throws {
    try run("DELETE FROM delivery WHERE page_id=? AND channel=?", [.int(id), .text(channel)])
  }
  private func saveNotice(_ head: NoticeHead) throws {
    try run("INSERT OR REPLACE INTO delivery(page_id,channel,payload) VALUES(?,?,?)",
      [.int(head.pageID), .text(head.channel), .text(try StoreJSON.encode(head))])
  }
  public func acceptNotice(_ head: NoticeHead) throws {
    try transaction {
      guard !head.accepted, try noticeHead(head.pageID, channel: head.channel) == head else { return }
      if head.kind == .auth {
        var state = try observation(head.pageID)
        state.auth?.episode?.accepted = true
        try saveObservation(head.pageID, state)
        return
      }
      var accepted = head
      accepted.accepted = true
      try saveNotice(accepted)
    }
  }
  func recordNotices(_ decision: CheckDecision, before: PageRecord, after: PageRecord) throws {
    if let card = after.openChange, before.openChange?.episode != card.episode {
      try saveNotice(NoticeHead(pageID: after.id, kind: .change, episode: card.episode, revision: card.revision))
    }
    if before.failureEpisodeID != after.failureEpisodeID {
      try discardNotice(after.id, channel: "failure")
    }
    if decision.postFailureAlert, let episode = after.failureEpisodeID {
      try saveNotice(NoticeHead(pageID: after.id, kind: .failure, episode: episode.uuidString, revision: after.revision))
    } else if decision.postRecoveryNotice, let episode = before.failureEpisodeID {
      try saveNotice(NoticeHead(pageID: after.id, kind: .recovery, episode: episode.uuidString, revision: after.revision))
    }
  }
}
