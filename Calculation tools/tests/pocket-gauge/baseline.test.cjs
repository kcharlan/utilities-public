const { test } = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { createHash } = require("node:crypto");
const html = readFileSync(require("./page-path.cjs"), "utf8");
function digest(start, end) {
  const offset = html.indexOf(start);
  const stop = end ? html.indexOf(end, offset) : html.length;
  assert.ok(offset >= 0 && stop > offset);
  return createHash("sha256").update(html.slice(offset, stop)).digest("hex");
}

test("Embedded library, measurement profiles and asset licenses match Astra 6.3", () => {
  assert.equal(digest("<script>(()=>{/**", "var au=["), "5c990b80a6a9c8b2ef1d6aaa9311599a61f70ac7b4595b002b4691054f62ebdf");
  assert.equal(digest("const lightProfiles = {", "\n};"), "4499247355fdf0b6fe1ddb0318cf016324f8bdd0f92ac5bec81f8503c4131d57");
  assert.equal(digest("<!--\nHand asset license"), "4bd865fbed03576655d03bd147fc1609bb8c03c018dfe84b3eab99c4ef680d9b");
});
