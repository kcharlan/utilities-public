public enum Copy {
  public static let refusalExplanation =
    "If the site keeps refusing Tripwire, this watch may never alert. Try Open in Tripwire's browser, or watch another page on the same site."
  public static func failureSentence(kind: FailureKind, detail: String) -> String {
    switch kind {
    case .network: detail
    case .timeout: "timed out"
    case .unstable: "the page loaded differently twice in a row"
    case .redirected: "the page sent Tripwire to \(detail); it may need sign-in"
    case .http: "the site answered HTTP \(detail)"
    }
  }
}
extension Copy {
  public static func failureDetail(for page: PageRecord) -> String? {
    guard page.consecutiveFailures > 0, let kind = page.failureKind else { return nil }
    let sentence = failureSentence(kind: kind, detail: page.failureDetail ?? "")
    return "Couldn't check \(page.consecutiveFailures) times in a row (\(sentence))."
      + (page.failureAcknowledged ? " Acknowledged." : "")
  }
  public static func statusSentence(for page: PageRecord, relativeTime: String) -> String {
    switch page.status {
    case .paused: return "Paused"
    case .changed: return "Changed \(relativeTime)"
    case .couldntCheck: return failureDetail(for: page) ?? "Couldn't check"
    case .starting: return "First check pending"
    case .refused:
      let status = page.baseline?.status ?? 0
      let note = "The baseline is an HTTP \(status) refusal."
      // A refusal page with text is watched like any other text.
      if let baseline = page.baseline, !baseline.textLines.isEmpty {
        if page.mode == .any {
          return "\(note) Tripwire can alert if its text changes or the page starts loading."
        }
        return "\(note) \(phraseSentence(page, baseline, relativeTime))"
      }
      let explanation =
        page.mode == .any
        ? "Tripwire can alert if the page starts loading."
        : "Tripwire is waiting for readable text."
      return "\(note) \(explanation)"
    case .watching:
      guard page.mode != .any, let baseline = page.baseline else {
        return "No change. Checked \(relativeTime)"
      }
      return phraseSentence(page, baseline, relativeTime)
    }
  }
  static func phraseSentence(_ page: PageRecord, _ baseline: Capture, _ relativeTime: String)
    -> String
  {
    let phrase = page.phrase ?? ""
    let contains = Comparison.contains(baseline, phrase: phrase)
    if page.mode == .textDisappears {
      return (contains ? "Still says “\(phrase)”" : "“\(phrase)” isn't on the page")
        + ". Checked \(relativeTime)"
    }
    return (contains ? "Already says “\(phrase)”" : "Doesn't say “\(phrase)” yet")
      + ". Checked \(relativeTime)"
  }
}
