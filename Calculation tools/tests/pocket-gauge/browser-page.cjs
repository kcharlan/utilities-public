const { after } = require("node:test");

const failures = [];
const { installWaitIdle, idle } = require("./idle-tools.cjs");
async function checkedPage(owner, options) {
  const page = await owner.newPage(options);
  page.on("pageerror", error => failures.push(error.stack || error.message));
  await page.route(/^https?:/, route => {
    failures.push("Unexpected external request " + route.request().url());
    return route.abort();
  });
  await page.addInitScript(installWaitIdle, 10000);
  return page;
}
// Reported through the exit code, not by throwing: a failing after-hook stops the hooks registered after it. Where a
// test file closes its browser in such a hook, the browser would stay open and the run would hang instead of failing.
after(() => {
  if (!failures.length) return;
  console.error("Uncaught page errors or external requests:\n" + failures.join("\n"));
  process.exitCode = 1;
});
// Collapses the bottom measurements panel when the wide shell is active, then waits for the stage to refit.
async function collapsePanel(page) {
  const open = await page.evaluate(() => matchMedia("(min-width:1024px) and (min-height:700px)").matches &&
    document.getElementById("panel").offsetHeight > document.getElementById("panel-header").offsetHeight + 1);
  if (!open) return;
  await page.focus("#panel-divider");
  await page.keyboard.press("Enter");
  await idle(page);
}
// Resizes the window and waits until the app has finished responding. Tests use this instead of page.setViewportSize.
async function resize(page, width, height) {
  await page.setViewportSize({width, height});
  await idle(page, {width, height});
}
// Changes the emulated media (colour scheme, reduced motion) and waits until the app has finished responding. The app
// hears a colour-scheme switch after emulateMedia has returned and reports nothing for it. The listener added here is
// on a media query made after the app's, so the browser tells the app first: once this listener has been told, the app
// has the new scheme. When the scheme does not change, nothing is told and that wait ends at once. Tests use this
// instead of page.emulateMedia.
async function emulate(page, media) {
  await page.evaluate(() => {
    const scheme = matchMedia("(prefers-color-scheme: dark)");
    window.schemeWas = scheme.matches;
    window.schemeHeard = false;
    scheme.addEventListener("change", () => { window.schemeHeard = true; }, {once: true});
  });
  await page.emulateMedia(media);
  await page.waitForFunction(() => schemeHeard || matchMedia("(prefers-color-scheme: dark)").matches === schemeWas);
  await idle(page);
}
module.exports = { checkedPage, collapsePanel, emulate, idle, resize };
