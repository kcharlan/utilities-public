import Foundation

public struct NoticeHead: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable { case change, failure, recovery }
  public let pageID: Int64
  public let kind: Kind
  public let episode: String
  public let revision: Int
  public var accepted = false
  public var channel: String { kind == .change ? "change" : "failure" }
  public var queue: String { "\(channel)-\(pageID)" }
  // Immutable inputs keep the exact system identifier stable across restarts.
  public var id: String { "\(queue)-\(kind.rawValue)-\(episode)-\(revision)" }
}

extension Store {
  public func noticeHeads() throws -> [NoticeHead] {
    try query("SELECT payload FROM delivery") { try StoreJSON.decode(NoticeHead.self, from: $0.text(0)) }
  }
  public func noticeHead(_ pageID: Int64, channel: String) throws -> NoticeHead? {
    try query("SELECT payload FROM delivery WHERE page_id=? AND channel=?", [.int(pageID), .text(channel)]) {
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
