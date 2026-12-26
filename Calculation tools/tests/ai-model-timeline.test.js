const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const {isDeepStrictEqual} = require('node:util');
const os = require('node:os');
const {execFileSync} = require('node:child_process');
const test = require('node:test');

const htmlPath = path.join(__dirname, '..', 'ai-model-timeline.html');
const html = fs.readFileSync(htmlPath, 'utf8');

const {extractInlineScript, extractCoreScript, loadCore, rawRows:extractData, timelineUpdates} = require('./helpers/timeline-page.js');

const data = extractData();
const levels = require('../docs/ai_model_timeline_levels.json');
const rowKey = row => JSON.stringify([row.model,row.lab,row.date]);
const eligibleKeys = new Set(levels.entries.filter(row => row.level <= 2 && !row.of).map(rowKey));
const eligible = data.filter(row => eligibleKeys.has(rowKey(row)));

test('December 26 review distinguishes publication, upload and model lineage', () => {
  const row = name => data.find(r => r.model === name);
  const entry = name => levels.entries.find(r => r.model === name);
  assert.match(row('Loyal Puli 30B').note, /Muse Glimmer 30B/);
  assert.match(row('Loyal Puli 1.5 30B').note, /to Muse Glimmer 1\.5 30B/);
  assert.equal(row('Ling-3.3-flash').date, '2026-12-25');
  const draft = entry('Ling-3.3-flash-dspark');
  assert.equal(draft.date, '2026-12-24');
  assert.equal(draft.kind, 'variant');
  assert.deepEqual(draft.of, {model:'Ling-3.3-flash', date:'2026-12-25'});
  assert.equal(entry('Step 5 Preview').level, 1);
  assert.equal(entry('Step 5').level, 2);
  assert.doesNotMatch(entry('Step 5').reason, /pending sustained qualification/);
});

test('December 23 Record review accounts for each decision and links promotions to the manifest', () => {
  const review = require('../docs/ai_model_timeline_record_review_2026_12_23.json');
  const manifest = require('../docs/ai_model_timeline_update_sources_2026_12_23.json');
  const changes = new Set(manifest.levelChanges.filter(c => c.from === 3 && c.to === 2).map(rowKey));
  const keys = new Set(data.map(rowKey));
  assert.equal(review.entries.length, 306);
  assert.equal(new Set(review.entries.map(rowKey)).size, 306);
  const counts = {};
  for (const row of review.entries) {
    assert.ok(keys.has(rowKey(row)), row.model);
    counts[row.outcome] = (counts[row.outcome] || 0) + 1;
    if (row.outcome === 'promote') {
      assert.ok(changes.has(rowKey(row)), row.model);
      assert.ok(new Set(row.sources).size >= (row.test === 'coverage' ? 2 : 1), row.model);
    } else assert.ok(row.detail, row.model);
  }
  assert.deepEqual(counts, {promote:54, hold:248, snapshot:2, variant:2});
});

test('November 17 update records Astra and Sol as separate OpenAI releases', () => {
  const releases = data.filter(row => row.lab === 'OpenAI' && row.date === '2026-11-17' && ['flagship', 'mid'].includes(row.tier));
  assert.deepEqual(releases.map(({model, tier}) => [model, tier]).sort(), [
    ['GPT-6.2 Astra', 'flagship'],
    ['GPT-6.2 Sol', 'mid'],
  ]);
  for (const release of releases) {
    assert.match(release.note, /ChatGPT Work and Codex for eligible paid users.*OpenAI API.*Ultrafast/);
  }
});

test('November 16 update distinguishes hosted launches from public weights', () => {
  const row = model => data.find(item => item.model === model);
  const qwen = row('Qwen4-Max');
  assert.equal(qwen?.date, '2026-11-16');
  assert.equal(qwen?.tier, 'flagship');
  assert.match(qwen.note, /QwenCloud API.*smaller open-weight Qwen4 models are planned/);
  assert.equal(row('Qwen4-Max-Preview')?.date, '2026-11-11');
  const hy = row('Hy4 flash');
  assert.equal(hy?.date, '2026-11-16');
  assert.equal(hy?.tier, 'mid');
  assert.match(hy.note, /TokenHub.*public weights are planned/);
  const avatar = row('LongCat-Video-Avatar 1.6');
  assert.equal(avatar?.date, '2026-11-15');
  assert.equal(avatar?.tier, 'specialty');
  assert.match(avatar.note, /Open-weight audio-driven avatar/);
  const agnes = row('Agnes 2.5 Pro Theta');
  assert.equal(agnes?.date, '2026-11-15');
  assert.equal(agnes?.tier, 'open-weights');
  assert.match(agnes.note, /Public BF16 weights/);
  const haru = row('Haru-4B');
  assert.equal(haru?.date, '2026-11-13');
  assert.match(haru.note, /base model rather than a finished assistant/);
  const ling = row('Ling-3.2-flash');
  assert.equal(ling?.date, '2026-11-05');
  assert.match(ling.note, /November 13.*weights were not established/);
  const classifier = row('CSAM Image Classifier');
  assert.equal(classifier?.date, '2026-11-16');
  assert.equal(classifier?.tier, 'specialty');
  assert.match(classifier.note, /approved organizations.*human review/);
});

test('November 13 update records release milestones and access distinctions', () => {
  const row = model => data.find(item => item.model === model);
  assert.equal(row('HeyGen Decision 1')?.date, '2026-11-13');
  assert.match(row('HeyGen Decision 1').note, /Turbo companion remains a preview/);
  assert.equal(row('Gemini 4 Hydrogen')?.date, '2026-11-12');
  assert.match(row('Edge0-145B / Edge0-120B').note, /Community Model License/);
  assert.equal(row('Bielik-One family')?.date, '2026-11-12');
  assert.match(row('Scribe v3 Medical (announcement)').note, /does not establish.*general availability/);
  assert.match(row('GR00T 2 / Turbo (research announcement)').note, /announcement rather than a downloadable-weight release/);
  assert.equal(row('LongCat-2.5 (open weights)')?.date, '2026-11-09');
  assert.match(row('Praxis-1 (open weights)').note, /fine.tun/);
});

test('November 12 update preserves hosted dates and distinguishes previews from public weights', () => {
  const update = require('../docs/ai_model_timeline_update_sources_2026_11_12.json');
  assert.equal(update.additions.length, 9);
  assert.equal(update.preservedHistoricalRows, 601);
  const row = model => data.find(item => item.model === model);
  assert.equal(row('Qwen4-Max-Preview')?.date, '2026-11-11');
  assert.equal(row('Qwen4-Max-Preview')?.lab, 'Alibaba (Qwen)');
  assert.match(row('Qwen4-Max-Preview').note, /Token Plan access only.*retired/);
  assert.equal(row('Gemini Decision 1')?.date, '2026-11-11');
  assert.equal(row('PAN 2')?.lab, 'MBZUAI (IFM)');
  assert.equal(row('BotPsy-0.8B')?.tier, 'open-weights');
  const flash = row('ERNIE 5.5 Flash Preview (hosted release)');
  assert.equal(flash?.date, '2026-11-10');
  assert.match(flash.note, /November 10 UTC OpenRouter listing.*announcement is November 11/);
  assert.match(flash.note, /weights are promised later/);
  assert.equal(row('ERNIE-Light-DT-1.0 (hosted release)')?.date, '2026-11-10');
  assert.match(row('ERNIE-Wizshot-ME (documented API availability)').note, /exact first public launch date was not established/);
  assert.match(row('Bielik-11B-v3.1 DFlash').note, /not a standalone language model/);
  assert.ok(!data.some(item => /Qwen4-(27B|Flash|Plus)/.test(item.model)));
});

test('Kimi hosted launches and the open-weight release appear in separate monthly reports', () => {
  const kimi = data.filter(row => row.lab === 'Moonshot' && row.date === '2026-10-23');
  assert.deepEqual(kimi.map(row => row.model).sort(), ['Kimi K3.1 Pro', 'Kimi K3.1 Pro Highspeed']);
  for (const row of kimi) {
    assert.equal(row.tier, 'flagship');
    assert.match(row.note, /weights.*November 4/);
    assert.match(row.note, /kimi-k3\.1-pro/);
  }
  const core = loadCore();
  const bounds = {earliest:'2024-01-10', latest:data.reduce((max, row) => row.date > max ? row.date : max, '')};
  const range = core.resolveRange({kind:'month', ym:'2026-10'}, bounds);
  const report = core.formatReportText(core.groupByMonth(kimi, 'desc', () => 0),
    {range, tiers:new Set(allTiers), allTiers, terms:['kimi k3.1']});
  assert.match(report, /Oct 23, 2026 · Moonshot · Kimi K3\.1 Pro · Record · flagship/);
  assert.match(report, /Oct 23, 2026 · Moonshot · Kimi K3\.1 Pro Highspeed · Record · flagship/);
  const november = core.resolveRange({kind:'month', ym:'2026-11'}, bounds);
  const weights = data.filter(row => row.lab === 'Moonshot' && row.date >= november.start && row.date <= november.end);
  const novemberReport = core.formatReportText(core.groupByMonth(weights, 'desc', () => 0),
    {range:november, tiers:new Set(allTiers), allTiers, terms:['kimi k3.1']});
  assert.match(novemberReport, /Nov 4, 2026 · Moonshot · Kimi K3\.1 Pro \(open weights\) · Record · open-weights/);
});

test('whyListed explains each level in plain words', () => {
  const core = loadCore();
  const levels = {fieldLabels:{audio:'Voice and audio', general:'General'},
    reasonText:{'Independent evidence':'', 'Lab outside the roster; no evidence test passed':'Not featured: no ranking, usage, adoption or coverage bar met.'}};
  assert.deepEqual(core.whyListed({level:2, field:'audio', reason:'Independent evidence', evidence:'Arena rank 3.'}, levels),
    {heading:'Notable', field:'Voice and audio', reason:'', evidence:'Arena rank 3.'});
  assert.deepEqual(core.whyListed({level:3, field:'general', reason:'Lab outside the roster; no evidence test passed'}, levels),
    {heading:'Record', field:'General', reason:'Not featured: no ranking, usage, adoption or coverage bar met.', evidence:''});
  assert.equal(core.whyListed({level:3, field:'general', reason:'built on Gemma 4 E4B'}, levels).reason, 'Built on Gemma 4 E4B',
    'an unmapped reason is shown as written, starting with a capital');
  assert.deepEqual(core.whyListed({level:3, field:'general', kind:'stage', label:'open weights', of:{model:'Main', date:'2026-01-01'}, reason:'Later stage: open weights'}, levels),
    {heading:'Stage of Main', field:'General', reason:'Open weights', evidence:''});
  assert.equal(core.whyListed({level:1, field:'other', reason:'x'}, {}).field, 'other', 'missing field labels fall back to the key');
});

test('Meta Wonder models appear in the October 2026 report', () => {
  const core = loadCore();
  const bounds = {earliest:'2024-01-10', latest:data.reduce((max, row) => row.date > max ? row.date : max, '')};
  const meta = data.filter(row => row.lab === 'Meta' && row.date === '2026-10-12');
  assert.deepEqual(meta.map(row => row.model).sort(), ['Muse Wonder', 'Muse Wonder Full']);
  for (const row of meta) {
    assert.equal(row.source, 'https://research.meta.ai/blog/muse-wonder');
    assert.equal(row.tier, 'flagship');
  }
  const range = core.resolveRange({kind:'month', ym:'2026-10'}, bounds);
  const report = core.formatReportText(core.groupByMonth(meta, 'desc', () => 0),
    {range, tiers:new Set(allTiers), allTiers, terms:['meta']});
  assert.match(report, /Oct 12, 2026 · Meta · Muse Wonder Full · Record · flagship/);
  assert.match(report, /Oct 12, 2026 · Meta · Muse Wonder · Record · flagship/);
});

test('October 13 Argon launch is distinct from its restricted preview and cyber variant', () => {
  const argon = data.filter(row => row.model.startsWith('Gemini 4 Argon'));
  assert.equal(argon.length, 3);
  const ga = argon.find(row => row.model === 'Gemini 4 Argon (general availability)');
  assert.equal(ga?.date, '2026-10-13');
  assert.equal(ga?.tier, 'flagship');
  assert.match(ga?.note || '', /Public launch.*gemini-4-argon/);
  assert.match(ga?.note || '', /Separate from the September 30/);
  const cyber = argon.find(row => row.model.includes('Cyber Permissive'));
  assert.equal(cyber?.date, '2026-10-13');
  assert.equal(cyber?.tier, 'specialty');
  assert.match(cyber?.note || '', /separate Fairwind allowlist/);
  assert.equal(argon.find(row => row.model === 'Gemini 4 Argon')?.date, '2026-09-30');
  const core = loadCore();
  const bounds = {earliest:'2024-01-10', latest:'2026-10-13'};
  const range = core.resolveRange(core.presetSpec('month', bounds), bounds);
  const report = core.formatReportText(core.groupByMonth([ga, cyber], 'desc', () => 0),
    {range, tiers:new Set(allTiers), allTiers, terms:['argon']});
  assert.match(report, /Oct 13, 2026 · Google · Gemini 4 Argon \(general availability\) · Record · flagship/);
  assert.match(report, /Oct 13, 2026 · Google · Gemini 4 Argon Cyber Permissive \(allowlisted GA\) · Record · specialty/);
});

const requiredReleases = [
  ['Beam (restricted preview)', 'Reflection AI', '2026-10-05', 'flagship'],
  ['EmbeddingGemma 2', 'Google', '2026-10-06', 'specialty'],
  ['Claude Haiku 5.5', 'Anthropic', '2026-10-07', 'small'],
  ['d1-3B / d1-omni-600M', 'Liquid AI', '2026-10-07', 'specialty'],
  ['pplx-embed-v2-late family', 'Perplexity', '2026-10-07', 'specialty'],
  ['Mistral Large 4 (public preview)', 'Mistral', '2026-10-06', 'flagship'],
  ['Gemini Nano Banana 2.1', 'Google', '2026-10-06', 'specialty'],
  ['pplx-decider-v1.1-27b', 'Perplexity', '2026-10-06', 'specialty'],
  ['Qwen-Image-2.1-Pro (API)', 'Alibaba (Qwen)', '2026-10-02', 'specialty'],
  ['Clef / Clef-flash', 'Cloudflare', '2026-10-01', 'specialty'],
  ['MAI-Voice-2.1 / MAI-Voice-2.1-Flash', 'Microsoft', '2026-10-01', 'specialty'],
  ['MAI-Transcribe-2-Streaming', 'Microsoft', '2026-10-01', 'specialty'],
  ['pplx-decider-v1-27b', 'Perplexity', '2026-10-01', 'specialty'],
  ['Strands Decider 2B', 'AWS Strands Labs', '2026-10-01', 'specialty'],
  ['FLUX 3 Image', 'Black Forest Labs', '2026-10-01', 'specialty'],
  ['Griffin-Lite (research preview)', 'Tavus', '2026-10-01', 'specialty'],
  ['Ling 3.1 Flash', 'Ant Group (inclusionAI)', '2026-09-30', 'mid'],
  ['pplx-embed-v2-context-9b-preview', 'Perplexity', '2026-09-30', 'specialty'],
  ['HY Image 3.5 Preview', 'Tencent', '2026-09-22', 'specialty'],
  ['Pareto 26.10 Preview', 'Unbiased', '2026-10-01', 'specialty'],
  ['Gemini 4 Argon', 'Google', '2026-09-30', 'flagship'],
  ['Cohere Embed 5 family', 'Cohere', '2026-09-30', 'specialty'],
  ['HeyGen Video 1', 'HeyGen', '2026-09-30', 'specialty'],
  ['Kling 4.0 (early access)', 'Kuaishou', '2026-09-30', 'specialty'],
  ['Praxis-1 (partner preview)', 'Runway', '2026-09-30', 'specialty'],
  ['GPT-6.1 Sol', 'OpenAI', '2026-09-29', 'mid'],
  ['Claude Sonnet 5.5', 'Anthropic', '2026-09-28', 'mid'],
  ['Eleven v4 / Eleven v4 Turbo', 'ElevenLabs', '2026-09-28', 'specialty'],
  ['Kling 4.0 Flash', 'Kuaishou', '2026-09-28', 'specialty'],
  ['Naive-N0.5-Flash', 'NaiveAI', '2026-09-27', 'open-weights'],
  ['MiMo-V2.6 MOPD family', 'Xiaomi', '2026-09-27', 'open-weights'],
  ['MiniMax-M3.1-Flash-Preview', 'MiniMax', '2026-09-27', 'mid'],
  ['LongCat-2.5-Preview', 'Meituan', '2026-09-25', 'flagship'],
  ['Perceptron Mk1.5', 'Perceptron', '2026-09-25', 'specialty'],
  ['Pixel Canary', 'Undisclosed (stealth)', '2026-09-25', 'specialty'],
  ['Decision Model Preview', 'Alibaba (Qwen)', '2026-09-24', 'specialty'],
  ['Space Bunny Alpha', 'Undisclosed (stealth)', '2026-09-23', 'specialty'],
  ['Aion 3.5 / Aion 3.5 Mini', 'AionLabs', '2026-09-23', 'specialty'],
  ['CLM-v0.1-8B', 'Contrastive-LM', '2026-09-23', 'specialty'],
  ['Qwen-Audio-3.1-Realtime-Plus', 'Alibaba (Qwen)', '2026-09-20', 'specialty'],
  ['HappyOyster 1.0 family', 'Alibaba (Qwen)', '2026-09-18', 'specialty'],
  ['Gemini 3.8 Live with Live Avatar', 'Google', '2026-09-24', 'specialty'],
  ['LFM2.5-VL-3B-DSpark', 'Liquid AI', '2026-09-24', 'specialty'],
  ['VeriLoop E2', 'Tsinghua SIGS Robot Lab', '2026-09-24', 'open-weights'],
  ['Gemini 3.8 Flash TTS family', 'Google', '2026-09-23', 'specialty'],
  ['Qwen3.8-Max-Prime', 'Alibaba (Qwen)', '2026-09-23', 'flagship'],
  ['Ember-1', 'Fireworks AI', '2026-09-23', 'specialty'],
  ['Claude Opus 5.5', 'Anthropic', '2026-09-22', 'flagship'],
  ['GPT-6 Sol', 'OpenAI', '2026-09-22', 'mid'],
  ['GPT-6 Luna', 'OpenAI', '2026-09-22', 'small'],
  ['Solar Mini 4', 'Upstage', '2026-09-22', 'small'],
  ['Grok 4.7', 'xAI', '2026-09-21', 'flagship'],
  ['Qwen3.8-Omni-Flash-Realtime', 'Alibaba (Qwen)', '2026-09-21', 'specialty'],
  ['MiMo-V2.6 family', 'Xiaomi', '2026-09-21', 'open-weights'],
  ['Step 5 Preview', 'StepFun', '2026-09-20', 'flagship'],
  ['Qwen-Image-2.1', 'Alibaba (Qwen)', '2026-09-20', 'open-weights'],
  ['Grok Voice Transcribe 2.0', 'xAI', '2026-09-18', 'specialty'],
  ['K2 Horizon family', 'MBZUAI (IFM)', '2026-09-03', 'open-weights'],
  ['MAI-Transcribe-2', 'Microsoft', '2026-09-03', 'specialty'],
  ['WeatherNext 3', 'Google', '2026-09-03', 'specialty'],
  ['Lyria 3.5', 'Google', '2026-09-04', 'specialty'],
  ['Ling-3.0-flash-Sante', 'Ant Group (inclusionAI)', '2026-09-04', 'specialty'],
  ['Ling-3.0-flash-VL', 'Ant Group (inclusionAI)', '2026-09-04', 'open-weights'],
  ['LLaDA2.2-mini', 'Ant Group (inclusionAI)', '2026-09-05', 'open-weights'],
  ['MiniCPM5-2B', 'OpenBMB', '2026-09-07', 'small'],
  ['Spark X2.5', 'iFLYTEK', '2026-09-07', 'flagship'],
  ['Nex-N2.5 family', 'Nex AGI', '2026-09-08', 'open-weights'],
  ['Mercury 2.5', 'Inception', '2026-09-08', 'mid'],
  ['GPT-Image-2.5 Flare / Sunburst', 'OpenAI', '2026-09-08', 'specialty'],
  ['Suno v6 family', 'Suno', '2026-09-09', 'specialty'],
  ['AuK / AuK-Flash', 'Tencent', '2026-09-09', 'specialty'],
  ['DeepSeek-V4.1-Flash', 'DeepSeek', '2026-09-10', 'open-weights'],
  ['SWE-2', 'Cognition', '2026-09-10', 'specialty'],
  ['YuE2-3B', 'M-A-P', '2026-09-10', 'specialty'],
  ['Kimi K2.8 Preview', 'Moonshot', '2026-09-11', 'mid'],
  ['Atria Dawn Preview', 'Shanghai AI Lab', '2026-09-11', 'open-weights'],
  ['Fugu Max / Fugu Ultra v2', 'Sakana AI', '2026-09-11', 'specialty'],
  ['Agnes-3.0-Flash Preview', 'Agnes AI', '2026-09-11', 'open-weights'],
  ['Gemini 3.8 Live family', 'Google', '2026-09-15', 'specialty'],
  ['Koa', 'Salesforce', '2026-09-15', 'specialty'],
  ['Jev', 'TypeSafe AI', '2026-09-15', 'specialty'],
  ['open-1b', 'Gensyn', '2026-09-15', 'open-weights'],
  ['XGEN-JING / JING-Flash-v1', 'XGEN Labs', '2026-09-16', 'specialty'],
  ['WeVisDoc-2B / 4B', 'Tencent', '2026-09-16', 'specialty'],
  ['Antigravity Agent 09-2026', 'Google', '2026-09-17', 'specialty'],
  ['Ternary Bonsai 2 27B', 'PrismML', '2026-09-17', 'open-weights'],
  ['Pareto 26.9', 'Unbiased', '2026-09-17', 'specialty'],
  ['Xing4.0-29B-A4B', 'China Telecom AI', '2026-09-17', 'open-weights'],
  ['SPARSEUP', 'Linkup Research', '2026-09-17', 'specialty'],
  ['Needle 3', 'Cactus Compute', '2026-09-17', 'small'],
  ['HuatuoGPT-3-9B', 'Freedom Intelligence', '2026-09-17', 'specialty'],
  ['Qwen3.8-LiveTranslate-Flash-Realtime', 'Alibaba (Qwen)', '2026-09-17', 'specialty'],
  ['Qwen3.8-Omni-Flash', 'Alibaba (Qwen)', '2026-09-18', 'specialty'],
  ['Laya', 'Convai Innovations', '2026-09-18', 'small'],
  ['Qwen3.8-Flash (API)', 'Alibaba (Qwen)', '2026-08-26'],
  ['Qwen-MT-Image 2.0', 'Alibaba (Qwen)', '2026-08-28'],
  ['GPT-6 Astra', 'OpenAI', '2026-09-03'],
  ['Qwen3.8-Max-0902', 'Alibaba (Qwen)', '2026-09-02'],
  ['Qwen3.8-Max', 'Alibaba (Qwen)', '2026-08-03'],
  ['Muse Spark 1.2', 'Meta', '2026-08-05'],
  ['Nemotron 3.5 Lightning', 'NVIDIA', '2026-08-11'],
  ['Grok 4.6', 'xAI', '2026-08-12'],
  ['Gemini 3.7 Flash', 'Google', '2026-08-13'],
  ['DeepSeek-V4-Pro (GA)', 'DeepSeek', '2026-08-13'],
  ['GLM-5.3', 'Z.ai (Zhipu)', '2026-08-14'],
  ['Qwen3.8-27B', 'Alibaba (Qwen)', '2026-08-14'],
  ['DeepSeek-V4-Flash-Vision-Exp', 'DeepSeek', '2026-08-21'],
  ['Gemini 3.5 Transcribe', 'Google', '2026-08-26'],
  ['GLM-5.3-Flash', 'Z.ai (Zhipu)', '2026-08-26'],
  ['Qwen3.8-Flash-Next', 'Alibaba (Qwen)', '2026-08-26'],
  ['Gemini Omni 1.1 Flash', 'Google', '2026-08-27'],
  ['Claude Fable 5.1 / Mythos 5.1', 'Anthropic', '2026-09-01'],
  ['Gemini 3.8 Flash', 'Google', '2026-09-02'],
  ['Gemini 3.8 Flash Cyber', 'Google', '2026-09-02'],
  ['Muse Spark 1.3', 'Meta', '2026-09-02'],
  ['Hy-MT2 family', 'Tencent', '2026-05-21'],
];

test('inline application JavaScript parses', () => {
  assert.doesNotThrow(() => new vm.Script(extractInlineScript()));
  assert.doesNotThrow(() => new vm.Script(extractCoreScript()));
});

test('contains every verified release from the October 8 sweep', () => {
  for (const [model, lab, date, tier] of requiredReleases) {
    const row = data.find(candidate => candidate.model === model && candidate.lab === lab && candidate.date === date);
    assert.ok(row, `missing ${model} (${lab}, ${date})`);
    if (tier) assert.equal(row.tier, tier, `${model} has the expected tier`);
  }
});

test('preserves the Qwen3.8-Max preview as a distinct historical event', () => {
  assert.ok(data.some(row => row.model === 'Qwen3.8-Max Preview' && row.date === '2026-07-19'));
  assert.ok(data.some(row => row.model === 'Qwen3.8-Max' && row.date === '2026-08-03'));
});

test('evidence-gates the September 17–18 Qwen additions', () => {
  const omni = data.find(row => row.model === 'Qwen3.8-Omni-Flash');
  assert.equal(omni.source, 'https://docs.qwencloud.com/changelog/models');
  assert.ok(data.some(row => row.model === 'Qwen3.8-LiveTranslate-Flash-Realtime' && row.date === '2026-09-17'));
  const world = data.find(row => row.model === 'HappyOyster 1.0 family' && row.date === '2026-09-18');
  assert.equal(world?.source, 'https://docs.qwencloud.com/changelog/models');
});

test('latest model records distinguish released models from restricted previews', () => {
  const sol = data.find(row => row.model === 'GPT-6.1 Sol');
  assert.equal(sol?.source, 'https://developers.openai.com/api/docs/changelog');
  assert.match(sol?.note || '', /gpt-6\.1-sol/);
  assert.match(data.find(row => row.model === 'Gemini 4 Argon')?.note || '', /Fairwind/);
  assert.match(data.find(row => row.model === 'Gemini 4 Argon')?.note || '', /not yet generally available/);
  assert.match(data.find(row => row.model === 'Praxis-1 (partner preview)')?.note || '', /weights.*not yet public/);
  assert.match(data.find(row => row.model === 'Mistral Large 4 (public preview)')?.note || '', /weights were released October 29/i);
  assert.match(data.find(row => row.model === 'Griffin-Lite (research preview)')?.note || '', /selected.*testers/);
  assert.match(data.find(row => row.model === 'Beam (restricted preview)')?.note || '', /select group.*not yet public/);
  assert.ok(!data.some(row => /GPT-6\.1 Astra|Grok 4\.8|^Beam$|GLM-5\.3 Fast/.test(row.model)));
});

test('tooltip placement uses measured bounds and clamps both viewport axes', () => {
  const script = extractInlineScript();
  assert.match(html, /#tooltip\{[^}]*max-width:min\(340px, calc\(100vw - 16px\)\)/);
  assert.match(script, /tooltip\.node\(\)\.getBoundingClientRect\(\)/);
  assert.match(script, /window\.innerWidth\s*-\s*tipRect\.width/);
  assert.match(script, /window\.innerHeight\s*-\s*tipRect\.height/);
  assert.doesNotMatch(script, /const tw\s*=\s*350/);
});

test('has valid, unique release records and secure source URLs', () => {
  const keys = new Set();
  for (const row of data) {
    assert.match(row.date, /^\d{4}-\d{2}-\d{2}$/);
    assert.ok(!Number.isNaN(Date.parse(`${row.date}T00:00:00Z`)), `${row.model} has a valid date`);
    assert.match(row.source, /^https:\/\//, `${row.model} uses an HTTPS source`);
    assert.ok(['flagship', 'mid', 'small', 'open-weights', 'specialty'].includes(row.tier));
    const key = `${row.model}\u0000${row.lab}\u0000${row.date}`;
    assert.ok(!keys.has(key), `duplicate release row: ${row.model} / ${row.lab} / ${row.date}`);
    keys.add(key);
  }
});

test('static header metadata and initial chart domain cover the dataset', () => {
  const latest = data.reduce((max, row) => row.date > max ? row.date : max, '');
  const labs = new Set(data.map(row => row.lab));
  assert.match(html, new RegExp(`<span data-release-count>${data.length}<\\/span>`));
  assert.match(html, new RegExp(`<span data-lab-count>${labs.size}<\\/span>`));
  const scope = html.match(/<p class="scope-note">[\s\S]*?<\/p>/)?.[0];
  const findings = html.match(/<section class="findings">[\s\S]*?<\/section>/)?.[0];
  for (const section of [scope, findings]) assert.match(section, new RegExp(`<span data-notable-count>${eligible.length}<\\/span>`));
  assert.equal((html.match(/<span data-notable-count>/g) || []).length, 2);
  const latestLabel = new Date(`${latest}T00:00:00Z`).toLocaleDateString('en-US', {timeZone:'UTC', month:'long', day:'numeric', year:'numeric'});
  const titleDate = new Date(`${latest}T00:00:00Z`).toLocaleDateString('en-US', {timeZone:'UTC', month:'short', day:'numeric', year:'numeric'});
  const earliest = data.reduce((min, row) => row.date < min ? row.date : min, latest);
  const firstTitle = new Date(`${earliest}T00:00:00Z`).toLocaleDateString('en-US', {timeZone:'UTC', month:'short', year:'numeric'});
  const firstLabel = new Date(`${earliest}T00:00:00Z`).toLocaleDateString('en-US', {timeZone:'UTC', month:'long', year:'numeric'});
  assert.ok(html.includes(`<title>AI Model Release Timeline — ${firstTitle} to ${titleDate}</title>`), 'static title reflects the latest release before scripts run');
  assert.ok(html.includes(`<span data-earliest-month>${firstLabel}</span>`));
  assert.ok(html.includes(`<span data-latest-date>${latestLabel}</span>`));
  const checked = new Date(`${levels.checked}T00:00:00Z`).toLocaleDateString('en-US', {timeZone:'UTC', month:'long', day:'numeric', year:'numeric'});
  assert.ok(html.includes(`checked <span data-checked>${checked}</span>`));
  assert.ok(html.includes(`Verification checked ${checked}`));
  // Proportional range padding replaces the former fixed ±15-day x0 domain,
  // so assert the core-driven domain instead of its retired literal expression.
  const script = extractInlineScript();
  assert.match(script, /TimelineCore\.domainPaddingDays\(resolved\.start,\s*resolved\.end\)/);
  assert.match(script, /\.domain\(\[d3\.timeDay\.offset\(localDate\(resolved\.start\)/);
  assert.match(script, /d3\.timeDay\.offset\(localDate\(resolved\.end\)/);
});

const fixtureBounds = {earliest:'2024-01-10', latest:'2026-09-24'};
const allTiers = ['flagship', 'mid', 'small', 'open-weights', 'specialty'];

test('wheel zoom is limited to the responsive plotted width', () => {
  const core = loadCore();
  for (const [left, width] of [[150, 1000], [96, 375]]) {
    assert.equal(core.wheelInsidePlot(left - 1, left, width - 20), false);
    assert.equal(core.wheelInsidePlot(left, left, width - 20), true);
    assert.equal(core.wheelInsidePlot(width - 20, left, width - 20), true);
    assert.equal(core.wheelInsidePlot(width - 19, left, width - 20), false);
  }
});

test('TimelineCore uses local dates for brush snaps and UTC calendar arithmetic', () => {
  const core = loadCore();
  assert.equal(core.toISODateLocal(new Date(2026, 8, 22)), '2026-09-22');
  for (const [month, day] of [[2, 8], [10, 1]]) {
    const iso = `2026-${String(month + 1).padStart(2, '0')}-${String(day).padStart(2, '0')}`;
    for (const hour of [0, 10]) assert.equal(core.snapToLocalDay(new Date(2026, month, day, hour, 30)), iso);
    for (const hour of [14, 23]) assert.equal(core.snapToLocalDay(new Date(2026, month, day, hour, 30)), core.addDays(iso, 1));
  }
  assert.equal(core.daysBetweenISO('2026-03-01', '2026-03-31'), 30);
  assert.equal(core.daysInclusive('2026-09-01', '2026-09-01'), 1);
  assert.equal(core.addDays('2024-02-28', 1), '2024-02-29');
  assert.equal(core.addDays('2025-12-31', 1), '2026-01-01');
  assert.equal(core.lastDayOfMonth(2024, 2), 29);
  assert.equal(core.monthKey('2026-09-22'), '2026-09');
  assert.equal(core.fmtShortDate('2026-09-22'), 'Sep 22, 2026');
  assert.equal(core.fmtLongDate('2026-09-22'), 'September 22, 2026');
  assert.equal(core.fmtMonthLabel('2026-09'), 'September 2026');
});

test('TimelineCore resolves presets, steps within bounds and rejects non-overlap', () => {
  const core = loadCore();
  const resolved = kind => core.resolveRange(core.presetSpec(kind, fixtureBounds), fixtureBounds);
  assert.deepEqual([resolved('month').start, resolved('month').end, resolved('month').label], ['2026-09-01', '2026-09-24', 'September 2026']);
  assert.deepEqual([resolved('quarter').start, resolved('quarter').end, resolved('quarter').label], ['2026-07-01', '2026-09-24', 'Q3 2026']);
  assert.deepEqual([resolved('year').start, resolved('year').end, resolved('year').label], ['2026-01-01', '2026-09-24', '2026 YTD']);
  const priorYear = core.resolveRange(core.stepSpec(core.presetSpec('year', fixtureBounds), -1, fixtureBounds), fixtureBounds);
  assert.deepEqual([priorYear.start, priorYear.end, priorYear.label], ['2025-01-01', '2025-12-31', '2025']);
  assert.deepEqual([resolved('last12').start, resolved('last12').end], ['2025-10-01', '2026-09-24']);
  for (const kind of ['month', 'quarter', 'last12']) {
    assert.equal(resolved(kind).canNext, false, `${kind} cannot step beyond the latest data`);
  }
  const earliest = core.resolveRange({kind:'quarter', y:2024, q:1}, fixtureBounds);
  assert.equal(earliest.start, '2024-01-10');
  assert.equal(earliest.canPrev, false);
  const latestMonth = core.presetSpec('month', fixtureBounds);
  assert.equal(core.stepSpec(latestMonth, 1, fixtureBounds), null);
  assert.deepEqual(core.stepSpec(latestMonth, -1, fixtureBounds), {kind:'month', ym:'2026-08'});
  const october = {earliest:'2024-01-10', latest:'2026-10-03'};
  assert.deepEqual([core.resolveRange(core.presetSpec('quarter', october), october).start, core.resolveRange(core.presetSpec('quarter', october), october).end], ['2026-10-01', '2026-10-03']);
  assert.equal(core.periodOverlaps({kind:'quarter', y:2019, q:1}, fixtureBounds), false);
  assert.throws(() => core.resolveRange({kind:'quarter', y:2019, q:1}, fixtureBounds), /does not overlap/);
  assert.deepEqual(core.decodeState('#range=q:2019-1', fixtureBounds, allTiers).range, {kind:'all'});
});

test('TimelineCore validates, swaps and clamps custom ranges', () => {
  const core = loadCore();
  assert.deepEqual(core.normalizeCustom('2026-09-15', '2026-08-01', fixtureBounds), {kind:'custom', start:'2026-08-01', end:'2026-09-15'});
  assert.deepEqual(core.normalizeCustom('2023-01-01', '2030-01-01', fixtureBounds), {kind:'custom', start:'2024-01-10', end:'2026-09-24'});
  assert.deepEqual(core.normalizeCustom('', '2026-01-01', fixtureBounds), {error:'Enter both dates.'});
  assert.deepEqual(core.normalizeCustom('2026-02-30', '2026-03-01', fixtureBounds), {error:'Enter both dates.'});
  assert.deepEqual(core.normalizeCustom('2030-01-01', '2031-01-01', fixtureBounds), {error:'No releases are recorded in that period. Data covers 2024-01-10 – 2026-09-24.'});
});

test('TimelineCore all range follows the real data and uses proportional domain padding', () => {
  const core = loadCore();
  const bounds = {earliest:data.reduce((v,d)=>d.date<v?d.date:v,data[0].date), latest:data.reduce((v,d)=>d.date>v?d.date:v,data[0].date)};
  const all = core.resolveRange({kind:'all'}, bounds);
  assert.deepEqual([all.start, all.end], [bounds.earliest, bounds.latest]);
  assert.equal(core.domainPaddingDays('2026-09-22', '2026-09-22'), 1);
  assert.equal(core.domainPaddingDays(all.start, all.end), Math.max(1, Math.round((core.daysBetweenISO(all.start, all.end) + 1) * .02)));
  assert.ok(core.domainPaddingDays(all.start, all.end) >= 19);
});

test('TimelineCore groups releases with same-day tie order unchanged by date direction', () => {
  const core = loadCore();
  const rows = [
    {date:'2026-09-22',lab:'Zulu',tier:'mid',model:'Z'},
    {date:'2026-09-22',lab:'Alpha',tier:'small',model:'A'},
    {date:'2026-08-01',lab:'Alpha',tier:'flagship',model:'Old'},
  ];
  const rank = lab => ({Alpha:0,Zulu:1})[lab];
  assert.deepEqual(core.groupByMonth(rows, 'desc', rank).map(g => [g.key, g.rows.map(r=>r.model)]), [['2026-09',['A','Z']],['2026-08',['Old']]]);
  assert.deepEqual(core.groupByMonth(rows, 'asc', rank).map(g => [g.key, g.rows.map(r=>r.model)]), [['2026-08',['Old']],['2026-09',['A','Z']]]);
});

test('TimelineCore monthly counts cover every calendar month including empty months', () => {
  const core = loadCore();
  const bounds = {earliest:data.reduce((v,d)=>d.date<v?d.date:v,data[0].date), latest:data.reduce((v,d)=>d.date>v?d.date:v,data[0].date)};
  const months = core.monthlyTierCounts(data, bounds);
  const monthOrdinal = date => {
    const [year, month] = date.split('-').map(Number);
    return year * 12 + month;
  };
  assert.equal(months.reduce((n,m)=>n+m.total,0), data.length);
  assert.equal(months.length, monthOrdinal(bounds.latest) - monthOrdinal(bounds.earliest) + 1);
  assert.equal(months[0].key, bounds.earliest.slice(0, 7));
  assert.equal(months.at(-1).key, bounds.latest.slice(0, 7));
  assert.ok(months.every((month,i) => i===0 || month.start === core.addDays(months[i-1].end,1)));
  const sparse = core.monthlyTierCounts([{date:'2026-01-15',tier:'mid'}], {earliest:'2026-01-01',latest:'2026-03-31'});
  assert.deepEqual(sparse.map(m=>m.total), [1,0,0]);
});

test('TimelineCore formats a two-month report with three releases exactly', () => {
  const core = loadCore();
  const rows = [
    {date:'2026-09-22',lab:'Anthropic',model:'Claude Opus 5.5',tier:'flagship',source:'https://a.example'},
    {date:'2026-09-22',lab:'OpenAI',model:'GPT-6 Sol',tier:'mid',source:'https://b.example'},
    {date:'2026-08-01',lab:'OpenAI',model:'GPT-6 Astra',tier:'flagship',source:'https://c.example'},
  ];
  const groups = core.groupByMonth(rows, 'desc', lab => lab==='Anthropic'?0:1);
  const actual = core.formatReportText(groups, {range:{label:'Custom',start:'2026-08-01',end:'2026-09-22'}, tiers:new Set(allTiers), allTiers, terms:[]});
  assert.equal(actual, 'AI model releases · Custom · Aug 1 – Sep 22, 2026 · 3 releases · 2 labs\n\nSEPTEMBER 2026 (2)\nSep 22, 2026 · Anthropic · Claude Opus 5.5 · Record · flagship · https://a.example\nSep 22, 2026 · OpenAI · GPT-6 Sol · Record · mid · https://b.example\n\nAUGUST 2026 (1)\nAug 1, 2026 · OpenAI · GPT-6 Astra · Record · flagship · https://c.example');
});

test('TimelineCore URL state round-trips each range and defaults invalid parts', () => {
  const core = loadCore();
  const allFields = ['general','coding'];
  const ranges = [
    {kind:'all'}, {kind:'month',ym:'2026-09'}, {kind:'quarter',y:2026,q:3},
    {kind:'year',y:2026}, {kind:'last12',endYm:'2026-09'},
    {kind:'custom',start:'2026-08-01',end:'2026-09-15'},
  ];
  for (const range of ranges) {
    const state = {view:'report',range,sort:'asc',tiers:new Set(['flagship','mid']),terms:['moonshot','anthropic'],show:'notable',fields:new Set(['coding'])};
    const hash = core.encodeState(state, fixtureBounds, allFields);
    assert.deepEqual(core.decodeState(hash, fixtureBounds, allTiers, allFields), state);
    if (range.kind === 'all') assert.match(hash, /^#view=report&sort=/);
    else assert.match(hash, /^#view=report&range=/);
  }
  assert.equal(core.encodeState({view:'timeline',range:{kind:'all'},sort:'desc',tiers:new Set(allTiers),terms:[],fields:new Set(allFields)}, fixtureBounds, allFields), '');
  const noneSelected = {view:'timeline',range:{kind:'all'},sort:'desc',tiers:new Set(),terms:[],show:'notable',fields:new Set(allFields)};
  assert.equal(core.encodeState(noneSelected, fixtureBounds, allFields), '#tiers=');
  assert.deepEqual(core.decodeState('#tiers=', fixtureBounds, allTiers, allFields), noneSelected);
  const invalid = core.decodeState('#range=q:2026-Q9&tiers=bogus&view=x', fixtureBounds, allTiers, allFields);
  assert.deepEqual(invalid, {view:'timeline',range:{kind:'all'},sort:'desc',tiers:new Set(allTiers),terms:[],show:'notable',fields:new Set(allFields)});
  assert.deepEqual(core.decodeState('#tiers=mid,bogus', fixtureBounds, allTiers, allFields).tiers, new Set(allTiers));
  assert.equal(core.decodeState('#show=bad', fixtureBounds, allTiers, allFields).show, 'notable');
  for (const show of ['headline','all']) { const value = {...noneSelected,show}; assert.equal(core.decodeState(core.encodeState(value,fixtureBounds, allFields),fixtureBounds,allTiers,allFields).show,show); }
  assert.equal(core.formatFilters({tiers:new Set(allTiers),allTiers,terms:[],show:'notable'}), '');
  assert.equal(core.formatFilters({tiers:new Set(),allTiers,terms:['example'],show:'headline'}), 'Detail: Headline; Tiers: None; Search: example');
});

test('field URL state and filter text preserve selections', () => {
  const core = loadCore(), allFields = ['language','vision','audio'];
  const defaults = core.decodeState('',fixtureBounds,allTiers,allFields);
  assert.deepEqual(defaults.fields,new Set(allFields));
  const subset = {...defaults,fields:new Set(['vision']),show:'all',terms:['example']};
  const hash = core.encodeState(subset,fixtureBounds,allFields);
  assert.match(hash,/show=all&fields=vision&q=example/);
  assert.deepEqual(core.decodeState(hash,fixtureBounds,allTiers,allFields),subset);
  const none = {...defaults,fields:new Set()};
  assert.equal(core.encodeState(none,fixtureBounds,allFields),'#fields=');
  assert.deepEqual(core.decodeState('#fields=',fixtureBounds,allTiers,allFields).fields,new Set());
  assert.deepEqual(core.decodeState('#fields=vision,bogus',fixtureBounds,allTiers,allFields).fields,new Set(allFields));
  const meta = {tiers:new Set(allTiers),allTiers,terms:[],show:'notable',allFields,fieldLabels:{vision:'Vision'},fields:new Set(['vision'])};
  assert.equal(core.formatFilters(meta),'Fields: Vision');
  assert.equal(core.formatFilters({...meta,fields:new Set()}),'Fields: None');
  assert.equal(core.formatFilters({...meta,fields:new Set(allFields)}),'');
});

const {analyze, render} = require('../scripts/timeline-analysis.cjs');

test('writer preserves replacement tokens in recent model names on repeat writes', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'timeline-writer-'));
  try {
    fs.mkdirSync(path.join(dir, 'scripts'));
    for (const name of ['timeline-analysis.cjs', 'timeline-levels.cjs']) fs.copyFileSync(path.join(__dirname, '..', 'scripts', name), path.join(dir, 'scripts', name));
    const synthetic = {model:'Synthetic $&',lab:'Synthetic lab',date:'2026-01-01',tier:'mid'};
    const doc = {checked:'2026-01-05',fields:['general'],fieldLabels:{general:'General'},roster:[],entries:[{...synthetic,level:2,field:'general',reason:'Synthetic',evidence:'Synthetic evidence'}],labs:{'Synthetic lab':{about:'Synthetic lab for tests.',source:'https://example.com/'}}};
    const fixture = `<section class="findings">old</section>\n<script id="timeline-levels" type="application/json">${JSON.stringify(doc)}</script>\nconst DATA = ${JSON.stringify([synthetic])};\n\nconst TIER_COLOR`;
    const file = path.join(dir, 'ai-model-timeline.html');
    fs.writeFileSync(file, fixture);
    const write = () => execFileSync(process.execPath, [path.join(dir, 'scripts', 'timeline-analysis.cjs'), '--write']);
    write(); const first = fs.readFileSync(file, 'utf8');
    assert.ok(first.includes('Synthetic $& ('));
    write(); assert.equal(fs.readFileSync(file, 'utf8'), first);
  } finally { fs.rmSync(dir, {recursive:true}); }
});

test('volume description anchors the observation period to the newest raw year', () => {
  const rows = [{model:'A',lab:'A',date:'2025-12-31',tier:'mid'}, {model:'B',lab:'B',date:'2026-01-02',tier:'mid'}];
  const stats = analyze(rows, {entries:rows.map((row,i) => ({...row,level:i ? 3 : 2}))});
  assert.match(render(stats), /recorded observation period extends through January 2, 2026/);
  assert.doesNotMatch(render(stats), /final year is partial/);
});

test('analysis counts classified main entries and anchors recent to raw dates', () => {
  const rows = [
    {model:'A', lab:'OpenAI', date:'2026-01-01', tier:'flagship'},
    {model:'B', lab:'Google', date:'2026-01-03', tier:'mid'},
    {model:'C', lab:'Google', date:'2026-01-04', tier:'mid'},
  ];
  const levels = {checked:'2026-01-05', entries:rows.map((row,i) => ({...row, level:i === 2 ? 3 : 1}))};
  const stats = analyze(rows, levels);
  assert.equal(stats.total, 2);
  assert.equal(stats.recorded, 3);
  assert.equal(stats.latest, '2026-01-04');
  assert.deepEqual(stats.recent, [{model:'B',date:'2026-01-03'}]);
  assert.throws(() => analyze([], levels), /empty/i);
});

test('narrative statistics match the expanded dataset', () => {
  const stats = analyze(data, levels);
  assert.equal(stats.total, eligible.length);
  assert.equal(stats.recorded, data.length);
  assert.equal(Object.keys(stats.cadence).length, new Set(eligible.map(row => row.lab)).size);
  for (const counts of [stats.years, stats.months, stats.weekdays]) assert.equal(Object.values(counts).reduce((a,b) => a+b,0), eligible.length);
  assert.ok(html.includes(render(stats)), 'published findings equal reproducible current analysis');
});

test('analysis handles same-day pairs, medians, and missing prior releases', () => {
  const rows = [
    {lab:'Moonshot', date:'2026-01-01', tier:'flagship'},
    {lab:'Anthropic', date:'2026-01-02', tier:'flagship'},
    {lab:'Moonshot', date:'2026-01-02', tier:'mid'},
    {lab:'Moonshot', date:'2026-01-04', tier:'flagship'},
    {lab:'Moonshot', date:'2026-01-04', tier:'specialty'},
  ];
  const stats = analyze(rows);
  assert.equal(stats.sameDay, 1, 'same-lab pairs excluded');
  assert.equal(stats.withinTwo, 4, 'two-day boundary included');
  assert.deepEqual(stats.moonshotLags, [0,2], 'no prior leader excluded, same-day leader included');
  assert.equal(stats.cadence.Moonshot.all, 1);
  assert.equal(stats.cadence.Moonshot.major, 1.5);
  assert.equal(stats.cadence.Anthropic.major, null);
});

test('recent-release summary follows the latest dated rows', () => {
  const latest = data.map(row => row.date).sort().at(-1);
  const latestDay = Date.parse(latest + 'T00:00:00Z');
  const expected = eligible.filter(row => (latestDay - Date.parse(row.date + 'T00:00:00Z')) / 86400000 <= 2)
    .sort((a,b) => b.date.localeCompare(a.date) || a.model.localeCompare(b.model))
    .map(({model,date}) => ({model,date}));
  const stats = analyze(data, levels);
  assert.deepEqual(stats.recent, expected);
  const paragraph = expected.map(row => `${row.model} (${new Date(row.date + 'T00:00:00Z').toLocaleDateString('en-US', {timeZone:'UTC',month:'long',day:'numeric'})})`).join(', ');
  const expectedText = expected.length ? `Recent releases include ${paragraph}.` : 'No Headline or Notable main entries fall in the recent window.';
  assert.ok(render(stats).includes(expectedText));
  const rows = [
    {model:'Outside',lab:'A',date:'2026-01-01',tier:'mid'},
    {model:'Boundary',lab:'B',date:'2026-01-02',tier:'mid'},
    {model:'Inside',lab:'A',date:'2026-01-03',tier:'mid'},
    {model:'Latest',lab:'B',date:'2026-01-04',tier:'mid'},
  ];
  const doc = {checked:'2026-01-05',entries:rows.map((r,i) => ({...r,level:i === 3 ? 3 : 2}))};
  assert.deepEqual(analyze(rows,doc).recent.map(r => r.model), ['Inside','Boundary']);
  doc.entries[1].level = 3; doc.entries[2].level = 3;
  assert.match(render(analyze(rows,doc)), /No Headline or Notable main entries fall in the recent window/);
});

test('classified analysis handles sparse and empty populations', () => {
  const rows = [
    {model:'A',lab:'OpenAI',date:'2026-01-01',tier:'flagship'},
    {model:'B',lab:'Google',date:'2026-01-02',tier:'mid'},
    {model:'C',lab:'OpenAI',date:'2026-01-03',tier:'flagship'},
    {model:'D',lab:'Google',date:'2026-01-04',tier:'mid'},
    {model:'E',lab:'Moonshot',date:'2026-01-04',tier:'specialty'},
  ];
  const doc = {checked:'2026-01-05', entries:rows.map(r => ({...r,level:2}))};
  const stats = analyze(rows,doc);
  assert.equal(stats.sameDay,1);
  assert.equal(stats.withinTwo,6);
  assert.deepEqual(stats.years,{'2026':5});
  assert.deepEqual(stats.months,{'2026-01':5});
  assert.deepEqual(stats.weekdays,{'0':2,'4':1,'5':1,'6':1});
  assert.equal(stats.cadence.OpenAI.all,2);
  assert.deepEqual(stats.googleLags,[1,1]);
  assert.match(render(stats), /<td>Anthropic<\/td><td>Insufficient data/);
  assert.match(render(stats), /Moonshot's 0 major releases[^]*Insufficient data/);
  assert.match(render(analyze([rows[0]], {entries:[doc.entries[0]]})), /median lag is <b>Insufficient data<\/b>/);
  doc.entries.forEach(entry => { entry.level = 3; });
  doc.fields = ['general']; doc.fieldLabels = {general:'General'}; doc.roster = [];
  doc.entries.forEach(entry => { entry.field = 'general'; entry.reason = 'Synthetic record'; });
  assert.deepEqual(require('../scripts/timeline-levels.cjs').validateLevels(rows,doc), []);
  const empty = render(analyze(rows,doc));
  assert.match(empty, /5 recorded events[^]*zero Headline and Notable/);
  assert.doesNotMatch(empty, /NaN|null days/);
});

test('Inkling releases share the same lab lane', () => {
  const original = data.find(row => row.model === 'Inkling');
  const successor = data.find(row => row.model === 'Inkling 2 Small (Tinker release)');
  assert.ok(original && successor);
  assert.equal(successor.lab, original.lab);
});

function checkLevelChanges(manifests, entries) {
  const key = row => JSON.stringify([row.model,row.lab,row.date]);
  const chains = new Map();
  for (const manifest of manifests) {
    for (const correction of manifest.corrections || []) {
      const old = key(correction.before), next = key(correction.after);
      if (old !== next && chains.has(old)) { assert.ok(!chains.has(next), 'correction collides with level chain'); chains.set(next, chains.get(old)); chains.delete(old); }
    }
    const seen = new Set();
    for (const change of manifest.levelChanges || []) {
      const id = key(change);
      assert.ok(!seen.has(id), 'duplicate level change'); seen.add(id);
      assert.ok([1,2,3].includes(change.from) && [1,2,3].includes(change.to) && change.from !== change.to, 'invalid level change');
      assert.ok(typeof change.evidence === 'string' && change.evidence.trim(), 'level change evidence required');
      if (chains.has(id)) assert.equal(change.from, chains.get(id), 'broken level change chain');
      chains.set(id, change.to);
    }
  }
  for (const [id, level] of chains) assert.equal(entries.find(entry => key(entry) === id)?.level, level, 'final level disagrees');
}
test('level changes follow identity corrections and reject broken chains', () => {
  const a = {model:'A',lab:'Lab',date:'2024-01-01'}, b = {...a,model:'B'};
  const manifests = [{levelChanges:[{...a,from:3,to:2,evidence:'Evidence'}]},
    {corrections:[{before:a,after:b}],levelChanges:[{...b,from:2,to:1,evidence:'Evidence'}]}];
  assert.doesNotThrow(() => checkLevelChanges(manifests,[{...b,level:1}]));
  manifests[1].levelChanges[0].from = 3;
  assert.throws(() => checkLevelChanges(manifests,[{...b,level:1}]), /broken level change chain/);
});

// Labs first added by an update run after this date need a description in the levels file.
const LAB_DESCRIPTIONS_REQUIRED_AFTER = '2026-12-06';
function labsMissingDescriptions(baselineRows, manifests, labDocs) {
  const seen = new Set(baselineRows.map(row => row.lab)), missing = [];
  for (const manifest of manifests) {
    const rows = [...(manifest.additions || []), ...(manifest.corrections || []).map(change => change.after)];
    for (const {lab} of rows) {
      if (!seen.has(lab) && manifest.checked > LAB_DESCRIPTIONS_REQUIRED_AFTER && !labDocs[lab]?.about) missing.push(lab);
      seen.add(lab);
    }
  }
  return [...new Set(missing)];
}
test('labs first added after December 6, 2026 have descriptions', () => {
  const {manifests} = timelineUpdates();
  const baseline = require('./fixtures/ai-model-timeline-2026-10-08.json');
  assert.deepEqual(labsMissingDescriptions(baseline, manifests, require('./helpers/timeline-page.js').levels.labs || {}), []);
  const synthetic = [{checked:'2026-12-06', additions:[{lab:'Old lab'}]}, {checked:'2026-12-08', additions:[{lab:'Old lab'}, {lab:'New lab'}, {lab:'Described lab'}]}];
  assert.deepEqual(labsMissingDescriptions([], synthetic, {'Described lab':{about:'Synthetic.'}}), ['New lab']);
});

test('every update manifest is reflected in the embedded data', () => {
  const {names, manifests, current} = timelineUpdates();
  assert.ok(names.length, 'at least one update manifest exists');
  checkLevelChanges(manifests, require('./helpers/timeline-page.js').levels.entries);
  const key = row => [row.model, row.lab, row.date].join('\u0000');
  const present = row => assert.deepEqual(data.find(candidate => key(candidate) === key(row)), row, key(row));
  let snapshot = require('./fixtures/ai-model-timeline-2026-10-08.json');
  for (const row of snapshot) present(current(row, 0));
  const initialAdditions = new Set(manifests[0].additions.map(key));
  for (const row of manifests[0].additions) {
    assert.deepEqual(snapshot.find(candidate => key(candidate) === key(row)), row, key(row));
  }
  assert.equal(snapshot.filter(row => !initialAdditions.has(key(row))).length, manifests[0].preservedHistoricalRows);
  manifests.forEach((manifest, i) => {
    const dateParts = names[i].match(/(\d{4})_(\d{2})_(\d{2})\.json$/);
    assert.equal(manifest.checked, dateParts.slice(1).join('-'), names[i]);
    if (i > 0) {
      for (const change of (manifest.corrections ?? [])) {
        const index = snapshot.findIndex(row => isDeepStrictEqual(row, change.before));
        assert.notEqual(index, -1, `${names[i]}: correction before row exists`);
        snapshot = snapshot.map((row, rowIndex) => rowIndex === index ? change.after : row);
      }
      snapshot = snapshot.concat(manifest.additions);
    }
    assert.equal(snapshot.reduce((latest, row) => row.date > latest ? row.date : latest, ''), manifest.latestRelease, names[i]);
    for (const row of manifest.additions) {
      assert.ok(row.date <= manifest.checked, `${names[i]}: ${row.model} is not a future release`);
      present(current(row, i));
    }
    for (const change of (manifest.corrections ?? [])) present(current(change.after, i));
    if (manifest.baselineManifest) assert.equal(manifest.baselineManifest, names[i - 1]);
    const additions = new Set(manifests.slice(i).flatMap((later, offset) =>
      later.additions.map(row => key(current(row, i + offset)))));
    assert.equal(data.filter(row => !additions.has(key(row))).length, manifest.preservedHistoricalRows, names[i]);
  });
});

test('latest additions retain preview, weight-release, and announcement date distinctions', () => {
  assert.match(data.find(row => row.model === 'Natura-1 (research announcement)')?.note || '', /external user access were not established/);
  assert.match(data.find(row => row.model === 'GLM-Legal (beta announcement)')?.note || '', /access is by application/);
  const get = model => data.find(row => row.model === model);
  for (const [before, after] of [
    ['Beam (restricted preview)', 'Beam (open weights / public API beta)'],
    ['MiniMax-M3.1-Flash-Preview', 'MiniMax-M3.1-Flash (general availability)'],
    ['Pareto 26.10 Preview', 'Pareto 26.10 (stable)'],
    ['Step 5 Preview', 'Step 5 Preview (open weights)'],
  ]) {
    assert.ok(get(before) && get(after), `${before} and its later milestone both remain`);
    assert.ok(get(before).date < get(after).date);
  }
  assert.equal(get('Glimpse (research preview)')?.date, '2026-10-16');
  assert.equal(get('Strands Decider 26B-A4B (Gemma 4)')?.date, '2026-10-09');
  assert.equal(get('Nemotron 3.5 Embed 1B / 8B')?.date, '2026-10-20');
  assert.equal(get('Nemotron 3.5 Rerank 8B')?.date, '2026-10-20');
  assert.equal(get('Nemotron 3.5 Parse')?.date, '2026-10-17');
  assert.equal(get('DeepSeek-V4.1-Flash-1017')?.date, '2026-10-17');
  assert.match(get('Maxwell (controlled early access)')?.note || '', /Access is by request/);
  assert.match(get('Jev 1.14.0 (preview)')?.note || '', /effective switch date is not verified/);
  assert.equal(get('Nemotron 3.5 Bolt E4B 4GB')?.date, '2026-10-23');
  assert.equal(get('Nemotron 3.5 Bolt E4B 4GB')?.tier, 'open-weights');
  assert.equal(get('Hy-Nomas')?.date, '2026-10-23');
  assert.equal(get('Phonon 31m / 40m family (open weights)')?.date, '2026-10-20');
  assert.match(get('Phonon 31m / 40m family (open weights)')?.note || '', /40m variants use CC BY-NC/);
  const fable = get('Claude Fable 5.2 / Mythos 5.2');
  assert.equal(fable?.date, '2026-11-09');
  assert.match(fable.note, /Fable is broadly available.*Mythos has restricted access/);
  assert.match(get('Gemini 4 Carbon (limited preview)')?.note || '', /trusted/);
  const carbonGA = get('Gemini 4 Carbon (general availability)');
  assert.equal(carbonGA?.date, '2026-11-10');
  assert.match(carbonGA.note, /after the October 28 Fairwind rollout/);
});

test('GPT-6.1 Terra appears on its launch date with its official source', () => {
  const terra = data.find(row => row.model === 'GPT-6.1 Terra');
  assert.equal(terra?.date, '2026-10-26');
  assert.equal(terra?.lab, 'OpenAI');
  assert.equal(terra?.source, 'https://openai.com/index/introducing-gpt-6-1-terra/');
});

test('October 28 releases retain their launch and access details', () => {
  const carbon = data.find(row => row.model === 'Gemini 4 Carbon (limited preview)');
  assert.equal(carbon?.date, '2026-10-28');
  assert.match(carbon.note, /trusted|defenders/);
  assert.equal(data.find(row => row.model === 'LFM3 family')?.date, '2026-10-27');
  assert.equal(data.find(row => row.model === 'Genie 4 (research preview)')?.date, '2026-10-27');
  assert.equal(data.find(row => row.model === 'Prism')?.date, '2026-10-28');
});

test('same-day labels stay beside their dots and clear the date axis', () => {
  const source = extractInlineScript();
  assert.equal((source.match(/\.attr\('y', labelY\)/g) || []).length, 2, 'initial render and relayout use the tested label position');
  const start = source.indexOf('const STACK_GAP =');
  const end = source.indexOf('\nfunction renderLanes()', start);
  const rows = data.filter(row => row.lab === 'OpenAI' && row.date === '2026-09-22').map(row => ({...row}));
  const context = {DATA:rows, visible:() => true, yLane:() => 47, laneKey:row => row.lab, x0:() => 100, dotRadius:() => 3.5};
  vm.createContext(context);
  vm.runInContext(source.slice(start, end) + '\nupdateStackOffsets(); globalThis.positions = DATA.map(d => ({model:d.model, dot:yDot(d), y:labelY(d), dx:labelDx(d), anchor:labelAnchor(d)}));', context);
  assert.equal(context.positions.length, 2);
  for (const position of context.positions) {
    assert.ok(position.y - 10 >= 34, `${position.model} clears the date axis`);
    assert.equal(position.y, position.dot + 3, 'stacked label is vertically centered beside its dot');
    assert.ok(Math.abs(position.dx) >= 8, 'label clears the dot radius');
  }
  assert.equal(context.positions[0].anchor, 'end');
  assert.equal(context.positions[1].anchor, 'start');
  // Filtering one sibling out restores the usual single-release label above the dot.
  context.visible = row => row === rows[0];
  vm.runInContext('updateStackOffsets(); globalThis.single = {y:labelY(DATA[0]), dx:labelDx(DATA[0]), anchor:labelAnchor(DATA[0])};', context);
  assert.equal(context.single.y, 38);
  assert.equal(context.single.dx, 0);
  assert.equal(context.single.anchor, 'middle');
  // Different labs sharing a lane on the same day must stack together.
  rows[1].lab = 'Another lab';
  context.visible = () => true;
  context.laneKey = () => 'Others: general';
  vm.runInContext('updateStackOffsets();',context);
  assert.equal(rows[0].stackOffset, -4);
  assert.equal(rows[1].stackOffset, 4);
  // Distinct dates can map to the same clickable pixel in a long range.
  rows[1].date = '2026-09-23';
  rows[0].dt = 100;
  rows[1].dt = 100.25;
  context.x0 = px => px;
  vm.runInContext('updateStackOffsets();',context);
  assert.equal(rows[0].stackOffset, -4);
  assert.equal(rows[1].stackOffset, 4);
  rows[1].dt = 120;
  vm.runInContext('updateStackOffsets();',context);
  assert.equal(rows[0].stackOffset, 0);
  assert.equal(rows[1].stackOffset, 0);
  // A run of close dates can reuse a slot once its earlier dot is clear.
  rows[1].dt = 103;
  rows.push({...rows[0], dt:106, date:'2026-09-24'});
  vm.runInContext('updateStackOffsets();',context);
  assert.deepEqual(rows.map(row => row.stackOffset), [-4, 4, -4]);
});

test('label placement retries colliding boxes and suppresses only labels with no room', () => {
  const {placeLabelBoxes} = loadCore();
  const box = (x,y,width=30,height=10) => ({x,y,width,height});
  const items = [
    {id:'first', candidates:[box(20,40)]},
    {id:'second', candidates:[box(35,40),box(55,40)]},
    {id:'crowded', candidates:[box(25,40),box(58,40)]},
    {id:'edge', candidates:[box(-5,60),box(0,60)]},
    {id:'dot', candidates:[box(90,40),box(90,60)]},
  ];
  const bounds = {left:0,right:150,top:34,bottom:100};
  const result = placeLabelBoxes(items,bounds,[box(95,42,8,8)]);
  assert.equal(result.get('first').x,20);
  assert.equal(result.get('second').x,55);
  assert.equal(result.get('crowded'),null);
  assert.equal(result.get('edge').x,0);
  assert.equal(result.get('dot').y,60);
  const visible = [...result.values()].filter(Boolean);
  for (let i=0;i<visible.length;i++) for (let j=i+1;j<visible.length;j++) {
    const a=visible[i],b=visible[j];
    assert.ok(a.x+a.width+2<=b.x || b.x+b.width+2<=a.x || a.y+a.height+2<=b.y || b.y+b.height+2<=a.y);
  }
  assert.deepEqual([...placeLabelBoxes(items,bounds,[box(95,42,8,8)])], [...result], 'placement is deterministic');
  assert.equal(placeLabelBoxes([{id:'second',candidates:[box(35,40)]}],bounds,[]).get('second').x,35,'a filtered-out label releases its space');
  assert.equal(placeLabelBoxes([{id:'axis',candidates:[box(20,30)]}],bounds,[]).get('axis'),null);
  assert.equal(placeLabelBoxes([{id:'wide',candidates:[box(0,60,151)]}],bounds,[]).get('wide'),null);
});

test('SVG placement integration coalesces redraws and restores labels when zoom creates room', () => {
  const core = loadCore();
  let capturedItems, capturedObstacles;
  const originalPlace = core.placeLabelBoxes;
  core.placeLabelBoxes = (items, bounds, obstacles) => { capturedItems = items; capturedObstacles = obstacles; return originalPlace(items, bounds, obstacles); };
  const rows = [100,130,160].map((px,i) => ({model:`Long label ${i}`,dt:px,lab:'Google',tier:'specialty',stackCount:1,stackOffset:0}));
  const makeNode = (d,attrs) => ({d,attrs:{...attrs},getAttribute(name){return this.attrs[name] ?? null;},setAttribute(name,value){this.attrs[name]=String(value);},
    getBBox(){return {width:80,height:10,y:Number(this.attrs.y)-8};}});
  const dotNodes=rows.map(d=>makeNode(d,{r:'4.5'}));
  const labelNodes=rows.map(d=>makeNode(d,{y:'38'}));
  const selection=nodes=>({each(fn){nodes.forEach(node=>fn.call(node,node.d));}});
  const frames=[];
  let scale=1;
  const context={TimelineCore:core,requestAnimationFrame:fn=>{frames.push(fn);return frames.length;},
    wrap:{node:()=>({hidden:false})},MARGIN:{left:34,right:20,top:34,bottom:10},W:250,curH:110,
    dots:selection(dotNodes),labels:selection(labelNodes),visible:()=>true,x:d=>100+(d-100)*scale,yDot:()=>47,
    labelAnchor:()=> 'middle',labelDx:()=>0,labelY:()=>38,
    d3:{select:node=>({attr(name,value){if(value==null) delete node.attrs[name];else node.setAttribute(name,value);return this;}})}};
  vm.createContext(context);
  const source=extractInlineScript();
  vm.runInContext(source.slice(source.indexOf('let labelPlacementFrame ='),source.indexOf('function redraw(){')),context);
  vm.runInContext('scheduleLabelPlacement(); scheduleLabelPlacement();',context);
  assert.equal(frames.length,1,'multiple zoom events share a single animation frame');
  frames.shift()();
  assert.equal(capturedItems[0].candidates[1].x, 108.5, 'candidate uses the rendered radius');
  const initiallyVisible=labelNodes.filter(node=>node.attrs.display!=='none').length;
  assert.ok(initiallyVisible>0 && initiallyVisible<3,'dense cluster keeps the labels that fit');
  scale=4;
  context.W=470;
  labelNodes.forEach(node=>delete node.attrs.display); // redraw makes eligible labels available again.
  vm.runInContext('scheduleLabelPlacement();',context);
  frames.shift()();
  assert.equal(labelNodes.filter(node=>node.attrs.display!=='none').length,3,'zooming in restores suppressed labels');
  const boxes=labelNodes.map(node=>({x:Number(node.attrs.x),y:Number(node.attrs.y)-8,width:80,height:10}));
  for (const box of boxes) {
    assert.ok(box.x>=36 && box.x+box.width<=448 && box.y>=37 && box.y+box.height<=98);
    for (const d of rows) {
      const cx=context.x(d.dt);
      assert.ok(box.x+box.width+2<=cx-4.5 || box.x>=cx+4.5+2 || box.y+box.height+2<=42.5 || box.y>=51.5+2,'text clears every dot');
    }
  }
  const fold = {model:'Folded release',dt:110,lab:'Google',tier:'specialty',of:{model:'Main'},stackCount:1,stackOffset:0};
  const foldDot = makeNode(fold,{r:'3'}), foldLabel = makeNode(fold,{y:'38',display:'none'});
  dotNodes.push(foldDot); labelNodes.push(foldLabel);
  vm.runInContext('scheduleLabelPlacement();',context);
  frames.shift()();
  assert.ok(!capturedItems.some(item => item.id === fold), 'fold has no standalone label');
  assert.ok(capturedObstacles.some(box => box.x === 137 && box.y === 44 && box.width === 6 && box.height === 6), 'folded dot is a label obstacle');
  assert.ok(extractInlineScript().includes('scheduleLabelPlacement();\n}'),'redraw invokes placement for zoom, filter and resize updates');
});

test('October 30 update records the new releases and Mistral weights milestone', () => {
  const get = model => data.find(row => row.model === model);
  assert.equal(get('Granite Switch 4.1 family')?.date, '2026-10-14');
  assert.equal(get('Nemotron 3.5 Transcribe')?.date, '2026-10-28');
  assert.match(get('Mistral Large 4 (public preview)')?.note || '', /released October 29/);
});

test('readData ignores a DATA declaration prefix in metadata', () => {
  const {readData} = require('../scripts/timeline-analysis.cjs');
  const withMetadata = html.replace('<script id="timeline-core">', '<script type="application/json">{"reason":"const DATA = misleading"}</script>\n<script id="timeline-core">');
  assert.deepEqual(readData(withMetadata), data);
});

test('detail selection inherits stage level and defaults unclassified rows to Record', () => {
  const core = loadCore();
  const rows = [{model:'Base', lab:'Synthetic', date:'2025-01-01'}, {model:'Stage', lab:'Synthetic', date:'2025-02-01'}, {model:'Unknown', lab:'Synthetic', date:'2025-03-01'}];
  core.attachLevels(rows, [{...rows[0], level:1, field:'general', reason:'Main'}, {...rows[1], level:3, field:'general', reason:'Stage', kind:'stage', label:'API', of:{model:'Base', date:'2025-01-01'}}]);
  assert.equal(core.rowShown(rows[1], 'headline'), true);
  assert.equal(core.rowShown(rows[2], 'notable'), false);
  assert.equal(core.levelLabel(rows[2]), 'Record');
});

test('detail predicate respects stored levels for variants and missing parents', () => {
  const core = loadCore();
  const rows = [{model:'Variant',lab:'Synthetic',date:'2024-01-01'}, {model:'Stage',lab:'Synthetic',date:'2024-01-02'}, {model:'Base',lab:'Synthetic',date:'2024-01-03'}, {model:'Orphan',lab:'Synthetic',date:'2024-01-04'}];
  const entries = [
    {...rows[0],level:3,field:'general',reason:'Variant',kind:'variant',label:'Fast',of:{model:'Base',date:'2024-01-03'}},
    {...rows[1],level:3,field:'general',reason:'Stage',kind:'stage',label:'API',of:{model:'Base',date:'2024-01-03'}},
    {...rows[2],level:1,field:'general',reason:'Main'},
    {...rows[3],level:3,field:'general',reason:'Stage',kind:'stage',label:'API',of:{model:'Missing',date:'2024-01-01'}}
  ];
  core.attachLevels(rows,entries);
  assert.equal(core.rowShown(rows[0],'headline'), false);
  assert.equal(core.rowShown(rows[1],'headline'), true);
  assert.equal(core.rowShown(rows[3],'notable'), false);
  assert.equal(core.rowShown(rows[3],'all'), true);
  assert.equal(core.levelLabel(rows[0]), 'variant');
});

test('classification joining preserves raw release properties', () => {
  const core = loadCore();
  const row = {model:'Synthetic',lab:'Lab',date:'2024-01-01',tier:'mid',note:'Original'};
  core.attachLevels([row],[{...row,tier:'small',note:'Overwrite',level:2,field:'general',reason:'Classification'}]);
  assert.equal(row.tier,'mid');
  assert.equal(row.note,'Original');
  assert.equal(row.level,2);
});

test('lane mapping keeps notable labs and follows a folded parent tier', () => {
  const {laneKey} = loadCore();
  const labs = new Set(['Known']);
  for (const tier of ['flagship','mid','small']) assert.equal(laneKey({lab:'Other',tier},labs), 'Others: general');
  assert.equal(laneKey({lab:'Other',tier:'open-weights'},labs), 'Others: open weights');
  assert.equal(laneKey({lab:'Other',tier:'specialty'},labs), 'Others: specialty');
  assert.equal(laneKey({lab:'Known',tier:'small'},labs), 'Known');
  assert.equal(laneKey({lab:'Other',tier:'small',parent:{lab:'Other',tier:'specialty'}},labs), 'Others: specialty');
  assert.equal(laneKey({lab:'Other',tier:'unknown'},labs), 'Others: general');
});
