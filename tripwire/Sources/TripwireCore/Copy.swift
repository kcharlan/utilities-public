public enum Copy {
  public static let browserEffects = "Opening Tripwire’s browser shares sign-in and pauses all checks until the last window closes. The first window clears pending evidence and automatic ignores for every page and schedules active pages immediately, even if you cancel."
  public static func failureSentence(kind: FailureKind, detail: String) -> String {
    switch kind {
    case .network: detail
    case .timeout: "timed out"
    case .unstable: detail.isEmpty ? "the page loaded differently twice in a row" : detail
    case .redirected: "the page sent Tripwire to \(detail); it may need sign-in"
    case .http: "the site answered HTTP \(detail)"
    }
  }
  /// The result of a committed check, as the main window's footer names it.
  public static func checkResult(_ outcome: CheckOutcome) -> String {
    switch outcome {
    case .signInRequired: "sign-in required"
    case .unchanged, .refusalContinues: "no change"
    case .changed, .changeUpdated, .stillChanged: "changed"
    case .pending, .awaitingConfirmation: "looks different, confirming"
    case .failed: "couldn't check"
    case .baselineCaptured, .rebased: "started watching"
    case .reverted: "changed back"
    }
  }
}
extension Copy {
  public static func failureDetail(for page: PageRecord) -> String? {
    guard page.consecutiveFailures > 0, let kind = page.failureKind else { return nil }
    let sentence = failureSentence(kind: kind, detail: page.failureDetail ?? "")
    let count =
      page.consecutiveFailures == 1
      ? "on the last try" : "\(page.consecutiveFailures) times in a row"
    return "Couldn't check \(count) (\(sentence))."
      + (page.failureAcknowledged ? " Acknowledged." : "")
  }
  public static func authWarning(_ page: PageRecord) -> String? {
    if page.auth.episode != nil { return "Sign-in required" }
    return page.auth.possible ? "Possible sign-in required" : nil
  }
  public static func statusSentence(for page: PageRecord, relativeTime: String) -> String {
    if page.auth.episode != nil && !page.paused && page.openChange == nil && page.consecutiveFailures == 0 {
      return "Waiting for access before comparing changes."
    }
    switch page.status {
    case .paused: return "Paused"
    case .changed:
      if let count = page.openChange?.difference.addedLinks?.count {
        return "\(count) new \(count == 1 ? "link" : "links") · \(relativeTime)"
      }
      return "Changed \(relativeTime)"
    case .couldntCheck: return failureDetail(for: page) ?? "Couldn't check"
    case .starting: return "First check pending"
    case .refused:
      if page.mode == .newLinks { return "Couldn’t read the selected links." }
      let status = page.baseline?.status ?? 0
      let reset = "The first normal response starts a new phrase baseline without an alert."
      if page.mode.isPhrase && page.baseline?.textLines.isEmpty == true {
        return "The site answers HTTP \(status) with nothing to read. \(reset)"
      }
      // A refusal page with text is read and watched like any other text.
      guard let baseline = page.baseline, !baseline.textLines.isEmpty else {
        return
          "The site answers HTTP \(status) with nothing to read. Tripwire alerts when that changes; a site that keeps refusing Tripwire will not."
      }
      let note = "The site answers with an error page (HTTP \(status))."
      if page.mode == .any {
        return "\(note) Tripwire reads it and alerts when it changes or the page loads normally."
      }
      return "\(note) \(phraseSentence(page, baseline, relativeTime)). \(reset)"
    case .watching:
      if page.mode == .newLinks {
        return page.pendingLinks.isEmpty ? "No new links. Checked \(relativeTime)" : "Confirming new links."
      }
      guard page.mode.isPhrase, let baseline = page.baseline else {
        return "No change. Checked \(relativeTime)"
      }
      return phraseSentence(page, baseline, relativeTime)
    }
  }
  static func phraseSentence(_ page: PageRecord, _ baseline: Capture, _ relativeTime: String)
    -> String
  {
    let phrase = page.phrase ?? ""
    guard let contains = baseline.match(phrase) else {
      return "Waiting for two matching loads to start tracking the phrase in each document."
    }
    if page.mode == .textDisappears {
      return (contains ? "Still says “\(phrase)”" : "“\(phrase)” isn't on the page")
        + ". Checked \(relativeTime)"
    }
    return (contains ? "Already says “\(phrase)”" : "Doesn't say “\(phrase)” yet")
      + ". Checked \(relativeTime)"
  }
}
