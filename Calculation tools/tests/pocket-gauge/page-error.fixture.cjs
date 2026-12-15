// Run by tests/idle.test.cjs in a process of its own: one passing test on a page that throws an uncaught error.
const {test, before, after} = require("node:test");
const {chromium} = require("@playwright/test");
const {checkedPage} = require("./browser-page.cjs");

let browser;
before(async () => { browser = await chromium.launch({channel: "chrome"}); });
after(async () => browser?.close());
test("a page throws after its test has finished looking", async t => {
  const page = await checkedPage(browser);
  t.after(() => page.close());
  await page.setContent("<script>throw new Error('fixture page error')</script>");
});
