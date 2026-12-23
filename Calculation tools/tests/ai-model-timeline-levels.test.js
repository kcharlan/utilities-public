const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const levels = require('../scripts/timeline-levels.cjs');
const {readData} = require('../scripts/timeline-analysis.cjs');
const html = fs.readFileSync(path.join(__dirname, '..', 'ai-model-timeline.html'), 'utf8');

test('supplied levels validate and embedding is safe and idempotent', () => {
  const doc = levels.readLevelsFile();
  assert.equal(new Set(doc.headlinePolicy.originalRoster).size, 21);
  assert.deepEqual(levels.validateLevels(readData(html), doc), []);
  assert.deepEqual(levels.readEmbeddedLevels(html), doc);
  const embedded = levels.embedLevels(html, doc);
  assert.deepEqual(levels.readEmbeddedLevels(embedded), doc);
  assert.equal(levels.embedLevels(embedded, doc), embedded);
  const dangerous = {...doc, extra: "</script> const DATA = $& $$ $' $`"};
  assert.deepEqual(levels.readEmbeddedLevels(levels.embedLevels(html, dangerous)), dangerous);
  assert.deepEqual(readData(levels.embedLevels(html, dangerous)), readData(html));
  const {extractInlineScript} = require('./helpers/timeline-page');
  assert.match(extractInlineScript(levels.embedLevels(html, dangerous)), /(?:^|\n)const DATA = \[/);
  const tight = embedded.replace('</script>\n<script id="timeline-core">', '</script><script id="timeline-core">');
  assert.deepEqual(levels.readEmbeddedLevels(levels.embedLevels(tight,dangerous)), dangerous);
});

test('automatic Headline needs qualifying observations 30 days apart, with an immediate top-five exception', () => {
  const row = {lab:'Lab', model:'Example', date:'2026-01-01'};
  const first = {date:row.date, model:row.model, measure:'intelligenceRank', value:25, source:'https://example.org/rank'};
  const second = {date:'2026-01-30', measure:'textRequestPercent', value:1, source:'https://example.org/usage'};
  const entry = {...row, level:1, field:'general', reason:'Roster lab, top general model'};
  const doc = {checked:'2026-02-01', fields:['general'], fieldLabels:{general:'General'}, roster:['Lab'],
    headlinePolicy:{originalRoster:[], checks:{Lab:[first, second]}}, entries:[entry]};
  const errors = () => levels.validateLevels([row], doc);
  assert.match(errors().join(' '), /established lab/);
  entry.reason = 'Ranked in the top five on the intelligence index';
  assert.match(errors().join(' '), /missing top-five evidence/);
  entry.evidence = 'Fifth on January 12.';
  assert.deepEqual(errors(), []);
  delete entry.evidence;
  entry.reason = 'Roster lab, top general model';
  second.date = '2026-01-31';
  assert.deepEqual(errors(), []);
  second.value = 0.99;
  assert.match(errors().join(' '), /invalid qualifying check.*established lab/);
  second.value = 1;
  first.value = 26;
  assert.match(errors().join(' '), /invalid qualifying check.*established lab/);
});

test('validator rejects malformed fields, dates, entries, and fold relationships', () => {
  const rows = [{model:'A',lab:'Lab',date:'2024-01-01'}, {model:'B',lab:'Lab',date:'2024-01-02'}];
  const base = {checked:'2024-02-29', fields:['general'], fieldLabels:{general:'General'}, roster:['Lab'], entries:[
    {...rows[0],level:1,field:'general',reason:'Main'},
    {...rows[1],level:3,field:'general',reason:'Stage',kind:'stage',label:'API',of:{model:'A',date:'2024-01-01'}}
  ]};
  assert.deepEqual(levels.validateLevels(rows,base), []);
  const invalid = [
    d=>d.checked='2023-02-29', d=>d.fields=[], d=>d.fields=['a,b'], d=>d.fields=[['general']], d=>d.fields=['g\ud800'],
    d=>d.fieldLabels.extra='Extra', d=>d.fieldLabels.general=' ', d=>d.roster.push('Lab'), d=>d.roster=['Unknown'],
    d=>d.entries.pop(), d=>d.entries.push({...d.entries[0]}), d=>d.entries[0].model='Missing',
    d=>d.entries[0].level=0, d=>d.entries[0].field='missing', d=>d.entries[0].reason=' ', d=>d.entries[0].evidence='',
    d=>d.roster=[], d=>d.entries[1].of=null, d=>d.entries[1].kind='bad', d=>d.entries[1].label='',
    d=>d.entries[1].of.model='Missing', d=>d.entries[1].field='other', d=>d.entries[0].kind='stage',
    d=>d.entries[1].date='2023-12-31'
  ];
  for (const mutate of invalid) {
    const doc = structuredClone(base); mutate(doc);
    assert.ok(levels.validateLevels(rows,doc).length, `accepted ${mutate}`);
  }
  const variant = structuredClone(base);
  variant.entries[1].kind = 'variant';
  variant.entries[1].date = '2023-12-31';
  const earlierRows = [rows[0], {...rows[1],date:'2023-12-31'}];
  assert.deepEqual(levels.validateLevels(earlierRows,variant), []);
});

test('Notable main entries from labs outside the roster must record evidence', () => {
  const rows = [{model:'A',lab:'Lab',date:'2024-01-01'}, {model:'B',lab:'Other',date:'2024-01-02'}];
  const base = {checked:'2024-02-29', fields:['general'], fieldLabels:{general:'General'}, roster:['Lab'], entries:[
    {...rows[0],level:2,field:'general',reason:'Roster lab, mid model in the main line'},
    {...rows[1],level:2,field:'general',reason:'Independent evidence',evidence:'Ranked on a board.'}
  ], labs:{Other:{about:'Synthetic lab founded in 2024.',source:'https://example.com/about'}}};
  assert.deepEqual(levels.validateLevels(rows,base), []);
  const missing = structuredClone(base);
  delete missing.entries[1].evidence;
  missing.entries[1].reason = 'First public model of a new kind';
  assert.match(levels.validateLevels(rows,missing).join('\n'), /Other \/ B .*Notable entry outside the roster needs evidence/);
  const curated = structuredClone(missing);
  curated.entries[1].reason = 'Curated history';
  assert.deepEqual(levels.validateLevels(rows,curated), []);
  const record = structuredClone(missing);
  record.entries[1].level = 3;
  assert.deepEqual(levels.validateLevels(rows,record), []);
});

test('lab descriptions and plain reasons validate against the data', () => {
  const rows = [{model:'A',lab:'Lab',date:'2024-01-01'}, {model:'B',lab:'Other',date:'2024-01-02'}];
  const base = {checked:'2024-02-29', fields:['general'], fieldLabels:{general:'General'}, roster:['Lab'], entries:[
    {...rows[0],level:1,field:'general',reason:'Roster lab, top general model'},
    {...rows[1],level:2,field:'general',reason:'Independent evidence',evidence:'Ranked on a board.'}
  ], labs:{Other:{about:'Synthetic lab founded in 2024.',source:'https://example.com/about'}},
  reasonText:{'Roster lab, top general model':"A major lab's new top general model.", 'Independent evidence':''}};
  assert.deepEqual(levels.validateLevels(rows,base), []);
  const invalid = [
    d=>d.labs=[], d=>d.labs.Missing={about:'Unknown lab.',source:'https://example.com'},
    d=>d.labs.Other.about=' ', d=>d.labs.Other.about='No closing period',
    d=>d.labs.Other.about='A'.repeat(130)+'.', d=>d.labs.Other.source='http://example.com',
    d=>d.labs.Other.source='https://', d=>d.labs.Other.extra='x', d=>delete d.labs.Other,
    d=>d.reasonText=[], d=>d.reasonText['Unused reason']='Text.', d=>d.reasonText['Independent evidence']=null
  ];
  for (const mutate of invalid) {
    const doc = structuredClone(base); mutate(doc);
    assert.ok(levels.validateLevels(rows,doc).length, `accepted ${mutate}`);
  }
  const roster = structuredClone(base);
  roster.roster.push('Other'); delete roster.labs.Other;
  assert.deepEqual(levels.validateLevels(rows,roster), [], 'roster labs need no description');
  const record = structuredClone(base);
  record.entries[1].level = 3; delete record.labs.Other;
  assert.deepEqual(levels.validateLevels(rows,record), [], 'record-only labs need no description from the validator');
});

test('embedded levels reader diagnoses missing, duplicate and malformed blocks', () => {
  assert.throws(() => levels.readEmbeddedLevels(''), /found 0/);
  const block = '<script id="timeline-levels" type="application/json">{}</script>';
  assert.throws(() => levels.readEmbeddedLevels(block + block), /found 2/);
  assert.throws(() => levels.readEmbeddedLevels(block.replace('{}', '{')), /Malformed/);
});

test('validator rejects incomplete structures and enforces fold ordering', () => {
  const rows = [{model:'A',lab:'Lab',date:'2024-01-02'}, {model:'B',lab:'Lab',date:'2024-01-01'}];
  const doc = {checked:'2024-01-01',fields:['general'],fieldLabels:{general:'General'},roster:['Lab'],entries:[
    {...rows[0],level:1,field:'general',reason:'Main'},
    {...rows[1],level:3,field:'general',reason:'Fold',kind:'variant',label:'Fast',of:{model:'A',date:'2024-01-02'}}
  ]};
  assert.deepEqual(levels.validateLevels(rows,doc), []);
  for (const mutate of [d=>d.entries=null, d=>d.fields=null, d=>d.roster=null, d=>d.fieldLabels=null,
    d=>d.fields.push('general'), d=>d.entries[0]=null, d=>d.entries[0].level=1.5,
    d=>d.entries[1].level=2, d=>d.entries[1].kind='stage', d=>delete d.entries[1].of.date,
    d=>d.entries[0].of={model:'B',date:'2024-01-01'}]) {
    const candidate = structuredClone(doc); mutate(candidate);
    assert.ok(levels.validateLevels(rows,candidate).length, `accepted ${mutate}`);
  }
  assert.ok(levels.validateLevels(rows,null).length);
});

test('malformed identities produce indexed diagnostics without coercion', () => {
  const doc = {checked:'2024-01-01',fields:['general'],fieldLabels:{general:'General'},roster:[],entries:[{model:{toString:null},lab:'Lab',date:'2024-01-01',level:3,field:'general',reason:'test'}]};
  assert.match(levels.validateLevels([],doc).join('\n'), /entry 0.*model/i);
});

test('embedded reader recognizes attribute order and rejects duplicate or wrong-type IDs', () => {
  const block = '<script type="application/json" id="timeline-levels">{}</script>';
  assert.deepEqual(levels.readEmbeddedLevels(block), {});
  assert.deepEqual(levels.readEmbeddedLevels('<script type=application/json id=timeline-levels>{}</script>'), {});
  assert.throws(() => levels.embedLevels('<script id=timeline-levels>',{}), /missing closing/);
  assert.throws(() => levels.readEmbeddedLevels(block + '<script id="timeline-levels" type="application/json">{}</script>'), /2|duplicate/i);
  assert.throws(() => levels.readEmbeddedLevels('<script id="timeline-levels" type="text/javascript">{}</script>'), /type/i);
  const embedded = levels.embedLevels(block + '<script id="timeline-core"></script>', {value:'test'});
  assert.deepEqual(levels.readEmbeddedLevels(embedded), {value:'test'});
  assert.equal((embedded.match(/id="timeline-levels"/g) || []).length, 1);
});

test('embedding rejects ambiguous unclosed levels and ignores IDs inside quoted attributes', () => {
  const broken = '<script id="timeline-levels" type="application/json">{}\n<script id="timeline-core">core()</script>';
  assert.throws(() => levels.embedLevels(broken,{}), /malformed|closing/i);
  const innocent = `<script data-example=' id="timeline-levels" ' type="application/json">{}</script><script id="timeline-core">core()</script>`;
  const result = levels.embedLevels(innocent,{valid:true});
  assert.ok(result.includes(innocent.slice(0,innocent.indexOf('<script id="timeline-core">'))));
  assert.deepEqual(levels.readEmbeddedLevels(result), {valid:true});
});

test('script opening tags respect greater-than signs inside quoted attributes', () => {
  const reordered = '<script data-caption="A > B" id="timeline-levels" type="application/json">{}</script><script id="timeline-core">core()</script>';
  assert.deepEqual(levels.readEmbeddedLevels(reordered), {});
  const replaced = levels.embedLevels(reordered,{valid:true});
  assert.equal((replaced.match(/id="timeline-levels"/g) || []).length,1);
  assert.deepEqual(levels.readEmbeddedLevels(replaced), {valid:true});
  const decoy = `<script data-caption=' id="timeline-levels" > text ' type="application/json">{}</script><script id="timeline-core">core()</script>`;
  const embedded = levels.embedLevels(decoy,{valid:true});
  assert.ok(embedded.startsWith(decoy.slice(0,decoy.indexOf('<script id="timeline-core">'))));
  assert.deepEqual(levels.readEmbeddedLevels(embedded), {valid:true});
});
