const fs = require('node:fs');
const path = require('node:path');
const {isDeepStrictEqual} = require('node:util');
const {readData} = require('../../scripts/timeline-analysis.cjs');
const {readEmbeddedLevels} = require('../../scripts/timeline-levels.cjs');
const html = fs.readFileSync(path.join(__dirname, '..', '..', 'ai-model-timeline.html'), 'utf8');
function extractInlineScript(page = html) {
  const scripts = [...page.matchAll(/<script(?:\s[^>]*)?>([\s\S]*?)<\/script>/gi)];
  const app = scripts.find(match => /(?:^|\n)const DATA = \[/.test(match[1]));
  if (!app) throw new Error('Application script missing');
  return app[1];
}
function extractCoreScript(page = html) {
  const match = page.match(/<script\s+id="timeline-core"\s*>([\s\S]*?)<\/script>/i);
  if (!match) throw new Error('TimelineCore script missing');
  return match[1];
}
function loadCore() { const win = {}; new Function('window',extractCoreScript())(win); return win.TimelineCore; }
function rawRows() { return readData(html); }
function joinedRows() { return loadCore().attachLevels(rawRows(), readEmbeddedLevels(html).entries); }
function timelineUpdates() {
  const docs = path.join(__dirname, '..', '..', 'docs');
  const names = fs.readdirSync(docs).filter(name => /^ai_model_timeline_update_sources_\d{4}_\d{2}_\d{2}\.json$/.test(name)).sort();
  const manifests = names.map(name => JSON.parse(fs.readFileSync(path.join(docs, name), 'utf8')));
  function current(row, i) {
    let value = row;
    for (const manifest of manifests.slice(i + 1)) {
      for (const change of (manifest.corrections ?? [])) {
        if (isDeepStrictEqual(change.before, value)) value = change.after;
      }
    }
    return value;
  }
  return {names, manifests, current};
}
module.exports = {html, extractInlineScript, extractCoreScript, loadCore, rawRows, joinedRows, timelineUpdates, levels:readEmbeddedLevels(html)};
