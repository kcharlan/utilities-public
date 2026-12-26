import Foundation
import Testing
@testable import TripwireCore

private func sampleRule(_ changes: [String: Any] = [:]) throws -> LinkRule {
  let rule: [String: Any] = ["version": 1, "scope": ["main", "feed"], "rows": "article",
    "role": "timestamp", "origin": "https://fixture.invalid", "path": ["A%2Fb", "", ""],
    "index": 1, "kind": "digits", "ignoreQuery": false]
  return try JSONDecoder().decode(LinkRule.self, from: JSONSerialization.data(withJSONObject:
    rule.merging(changes) { _, value in value }))
}

@Test func linkIdentityIsSerializedAndCaseSensitive() throws {
  let rule = try sampleRule()
  let key = "https://fixture.invalid/A%2Fb/00000000000000000000000000000001/"
  #expect(rule.matches(key))
  #expect(try JSONDecoder().decode(LinkRule.self, from: JSONEncoder().encode(rule)) == rule)
  for wrong in ["http://fixture.invalid/A%2Fb/1/", "https://fixture.invalid:443/A%2Fb/1/",
                "https://fixture.invalid/A/b/1/", "https://fixture.invalid/a%2Fb/1/",
                "https://fixture.invalid/A%2Fb/1", "https://fixture.invalid/A%2Fb/１/",
                "https://fixture.invalid/A%2Fb//", key + "#x", key + "?"] {
    #expect(!rule.matches(wrong))
  }
  let slug = try sampleRule(["kind": "slug", "ignoreQuery": true])
  #expect(slug.matches("https://fixture.invalid/A%2Fb/a-Z_1/"))
  #expect(!slug.matches(key + "?x"))
  #expect(!slug.matches("https://fixture.invalid/A%2Fb/%2F/"))
  let literal = try sampleRule(["path": ["K", ""]])
  #expect(!literal.matches("https://fixture.invalid/K/1"))
  #expect(!RegionRules.Signature.roles.contains("feed"))
}

@Test func postLinksKeepTheAccountAndVaryOnlyTheNumericID() throws {
  let fields: [String: Any] = ["rows": "statusLinks", "role": "first",
    "path": ["sample_account", "status", ""], "index": 2]
  let rule = try sampleRule(fields)
  #expect(rule.summary.contains("post links"))
  #expect(rule.matches("https://fixture.invalid/sample_account/status/9999999999999999999"))
  #expect(!rule.matches("https://fixture.invalid/another/status/123"))
  #expect(!rule.matches("https://fixture.invalid/sample_account/status/123/photo/1"))
  for invalid: [String: Any] in [["role": "timestamp"], ["kind": "slug"],
    ["path": ["", "status", "123"], "index": 0], ["path": ["sample", "post", ""]],
    ["path": ["sample", "status", "", "photo"]], ["path": ["%20", "status", ""]]] {
    #expect(throws: DecodingError.self) { try sampleRule(fields.merging(invalid) { _, new in new }) }
  }
}

@Test func linkRuleRejectsMalformedDefinitions() throws {
  for changes: [String: Any] in [["version": 2], ["scope": []], ["scope": ["feed"]],
    ["scope": ["body", "article"]], ["scope": ["main", "body"]], ["index": -1], ["index": 5],
    ["index": 0], ["kind": "any"], ["path": ["a/b", ""]], ["path": ["%2E.", ""]],
    ["path": ["[foo]", ""]], ["path": ["a|b", ""]], ["path": ["100%", ""]],
    ["origin": "https://user@fixture.invalid"], ["origin": "https://fixture.invalid:443"],
    ["origin": "https://fixture.invalid/x"], ["origin": "https://FIXTURE.invalid"],
    ["origin": "javascript:bad"], ["origin": "http://127.1"], ["origin": "https://fixture.invalid:65536"],
    ["container": ["selector": "a", "global": false, "frames": []]]] {
    #expect(throws: DecodingError.self) { try sampleRule(changes) }
  }
}
