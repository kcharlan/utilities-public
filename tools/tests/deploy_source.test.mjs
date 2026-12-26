import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import {prepareOrigin, publishFixture} from './pushed-fixture.mjs';

async function fixture(t) {
  const repo = fs.mkdtempSync(path.join(os.tmpdir(), 'published-source-'));
  t.after(() => fs.rmSync(repo, {recursive:true, force:true}));
  prepareOrigin(repo);
  const git = (...args) => execFileSync('git', ['-C', repo, ...args], {encoding:'utf8', stdio:'pipe'}).trim();
  const file = path.join(repo, 'sample/input');
  fs.mkdirSync(path.dirname(file));
  fs.writeFileSync(file, 'synthetic');
  git('add','sample');
  publishFixture(repo);
  const {verifyDeployment} = await import(path.join(repo, 'tools/deployment_files.mjs'));
  const verify = () => verifyDeployment(repo, ['sample'], ['tools/transaction.mjs']);
  return {repo, git, file, verify};
}

test('live main must still match after building even with a stale local tracking ref', async t => {
  const {repo, git, verify} = await fixture(t);
  const previous = git('rev-parse','HEAD');
  fs.writeFileSync(path.join(repo,'notes'), 'synthetic');
  git('add','notes');
  publishFixture(repo);
  const recheck = verify();
  git('--git-dir=.git/synthetic-origin','update-ref','refs/heads/main',previous);
  assert.equal(git('rev-parse','origin/main'),git('rev-parse','HEAD'));
  assert.throws(recheck,/live origin\/main/);
  assert.throws(verify,/live origin\/main/);
});

test('missing, unavailable and branchless origin fail closed without exposing its URL', async t => {
  const {git,verify} = await fixture(t);
  git('--git-dir=.git/synthetic-origin','update-ref','-d','refs/heads/main');
  assert.throws(verify,/Cannot verify live origin\/main/);
  git('remote','set-url','origin','./synthetic-private-remote');
  assert.throws(verify, error => /Cannot verify/.test(error.message) && !error.message.includes('synthetic-private'));
  git('remote','remove','origin');
  assert.throws(verify,/Cannot verify live origin\/main/);
});

test('a matching commit on another branch or detached HEAD is insufficient', async t => {
  const {git, verify} = await fixture(t);
  git('switch','-qc','topic');
  assert.throws(verify,/require main/);
  git('switch','-q','--detach');
  assert.throws(verify,/require main/);
});

test('compare the complete selected index and raw files even when Git status hides edits', async t => {
  const {git,file,verify} = await fixture(t);
  fs.writeFileSync(file+'.new','synthetic addition');
  git('add','sample');
  assert.throws(verify,/missing from committed main/);
  git('rm','--cached','-q','sample/input.new','sample/input');
  assert.throws(verify,/Uncommitted deployment input/);
  git('restore','--staged','sample');
  git('update-index','--assume-unchanged','sample/input');
  fs.chmodSync(file,0o755);
  assert.throws(verify,/Uncommitted deployment input/);
  fs.chmodSync(file,0o644);
  fs.appendFileSync(file,' hidden edit');
  assert.equal(git('diff','--name-only'),'');
  assert.throws(verify,/Uncommitted deployment input/);
});

test('collector migration verifies publication before live work and copies the pinned tree', async t => {
  // The real migration is owner-only, including its dry run.
  const script = fs.readFileSync(new URL('../../docker/llm_collector/migrate.sh', import.meta.url),'utf8');
  assert.match(script,/verify_source\n  fi[\s\S]*before_api_key_hash=/);
  assert.match(script,/source_test\n[\s\S]*verify_source\n[\s\S]*archive "\$revision:docker\/llm_collector"[\s\S]*\n  make_backups/);
  assert.match(script,/"\$COPY_ROOT\/"\n    "\$DEPLOY_DIR\/"/);
  assert.ok(script.includes('git -C "$SOURCE_DIR/../.." --no-replace-objects archive'));
  const {repo,git} = await fixture(t);
  const dir = path.join(repo,'docker');
  fs.mkdirSync(path.join(dir,'llm_collector'),{recursive:true});
  const file = path.join(dir,'llm_collector/migrate.sh');
  fs.writeFileSync(file,'synthetic');
  git('add','docker');
  const run = () => execFileSync(process.execPath,[path.join(repo,'tools/deployment_files.mjs'),
    git('rev-parse','HEAD'),dir,'llm_collector/','llm_collector/migrate.sh'],{stdio:'pipe'});
  assert.throws(run,/missing from committed main/);
  publishFixture(repo);
  run();
  fs.writeFileSync(path.join(dir,'llm_collector/untracked'),'synthetic local only');
  const archive = execFileSync('git',['-C',repo,'--no-replace-objects','archive','HEAD:docker/llm_collector']);
  assert.equal(execFileSync('tar',['-tf','-'],{input:archive,encoding:'utf8'}).trim(),'migrate.sh');
  fs.appendFileSync(file,' edit');
  assert.throws(run,/Uncommitted/);
});

test('restoring clean files after capturing unpublished bytes cannot authorize those bytes', async t => {
  const {repo} = await fixture(t);
  const {verifyDeployment} = await import(path.join(repo, 'tools/deployment_files.mjs'));
  const snapshot = [{name:'sample/input', bytes:Buffer.from('synthetic earlier edit')}];
  assert.throws(() => verifyDeployment(repo, ['sample'], [], {snapshot}), /changed after capture/);
});
