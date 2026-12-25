import Foundation
import TripwireCore

struct RegionProof: Equatable {
  struct ReviewedLinks: Equatable {
    let examples: Set<String>
    let preview, production: [String]
  }
  let reviewed: ReviewedLinks?
  struct Access: Equatable {
    let id: Int64
    let baseline, retained: String?
    let learned: AccountControl?
    let possible: Bool
    let episode: UUID?
    let cookies: Set<CookieIdentity>?
  }
  let owner: UUID
  let generation: Int
  let url: URL
  let mode: WatchMode
  let phrase: String?
  let options: WatchOptions
  let access: Access?

  init(owner: UUID, generation: Int, draft: PageRecord, saved: PageRecord?, store: Store,
       reviewed: ReviewedLinks? = nil) {
    self.reviewed = reviewed
    self.owner = owner
    self.generation = generation
    url = draft.url
    mode = draft.mode
    phrase = draft.phrase
    options = draft.options
    if let saved, saved.url == draft.url {
      access = Access(id: saved.id, baseline: saved.baseline?.locationKey(options: saved.options),
        retained: saved.retainedLocation, learned: saved.auth.learned, possible: saved.auth.possible,
        episode: saved.auth.episode?.id, cookies: store.cookieCandidates[saved.id])
    } else { access = nil }
  }
}

@MainActor final class RegionRequest {
  let draft: PageDraft
  let owner: UUID
  let original: PageRecord?
  var savedLinkRule: LinkRule? {
    guard draft.mode == .newLinks, original?.url == PageAddress.validate(draft.address) else { return nil }
    return original?.options.linkRule
  }
  struct Edit {
    let rules: RegionRules
    let proof: RegionProof?
    var message: String?
    var linkRule: LinkRule?
  }
  private var completion: ((Edit?, String?) -> Void)?
  var active: Bool { completion != nil }
  var close: (() -> Void)?
  init(draft: PageDraft, owner: UUID, original: PageRecord?, completion: @escaping (Edit?, String?) -> Void) {
    self.draft = draft
    self.owner = owner
    self.original = original
    self.completion = completion
  }
  func finish(_ edit: Edit? = nil, error: String? = nil) {
    let callback = completion
    completion = nil
    close = nil
    callback?(edit, error)
  }
  func cancel() {
    let close = close
    finish()
    close?()
  }
}
