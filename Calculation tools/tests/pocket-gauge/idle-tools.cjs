// Runs in a checked page each time it loads, before the page's own scripts. waitIdle is the app's pocketGaugeIdle with
// a limit, for tests and for code a test runs in the page: past the limit it fails and names the unfinished work. The
// limit bounds a hang; it is not a wait.
function installWaitIdle(limit) {
  window.waitIdle = (width, height, within = limit) => new Promise((done, fail) => {
    const finished = pocketGaugeIdle(width, height);
    const timer = setTimeout(() => {
      const unfinished = pocketGaugeIdle.unfinished().join(", ");
      const missing = width === undefined ? "nothing when the limit passed (no animation frames, or work that kept restarting)" :
        "a resize to " + width + "×" + height + " (the window is " + innerWidth + "×" + innerHeight + ")";
      fail(new Error("The app was not idle after " + within / 1000 + " s. Unfinished: " + (unfinished || missing)));
    }, within);
    finished.then(() => { clearTimeout(timer); done(); });
  });
}

// Waits until the app says it has finished what it started (pocketGaugeIdle in pocket-gauge.html). With a size, also until
// the app has received the resize to that size.
async function idle(page, {width, height} = {}, limit) {
  await page.evaluate(([width, height, limit]) => waitIdle(width, height, limit), [width, height, limit]);
}

module.exports = { installWaitIdle, idle };
