import assert from 'node:assert/strict';
import test, { before, afterEach } from 'node:test';
import { execFileSync } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const REPO_ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const DIST = join(REPO_ROOT, 'pi-extension', 'dist');
const load = (name) => import(pathToFileURL(join(DIST, name)).href);

before(() => {
  execFileSync(join(REPO_ROOT, 'node_modules', '.bin', 'tsc'), ['-p', 'pi-extension'], {
    cwd: REPO_ROOT,
    stdio: 'pipe',
  });
});

afterEach(() => {
  delete process.env.VIBING_PI_COMPACT_AT;
});

function fakePi() {
  const handlers = {};
  return { handlers, on: (event, handler) => (handlers[event] = handler) };
}

function fakeContext(tokens) {
  const compactions = [];
  return {
    compactions,
    getContextUsage: () => ({ tokens }),
    compact: (options) => compactions.push(options),
  };
}

test('the threshold is read from the environment and ignores anything that is not positive', async () => {
  const { compactThreshold } = await load('auto_compact.js');
  assert.equal(compactThreshold({ VIBING_PI_COMPACT_AT: '300000' }), 300000);
  assert.equal(compactThreshold({ VIBING_PI_COMPACT_AT: '0' }), undefined);
  assert.equal(compactThreshold({ VIBING_PI_COMPACT_AT: '-5' }), undefined);
  assert.equal(compactThreshold({ VIBING_PI_COMPACT_AT: 'lots' }), undefined);
  assert.equal(compactThreshold({}), undefined);
});

test('a context at or past the threshold compacts, and an unknown size never does', async () => {
  const { exceedsThreshold } = await load('auto_compact.js');
  assert.equal(exceedsThreshold(300000, 300000), true);
  assert.equal(exceedsThreshold(299999, 300000), false);
  assert.equal(exceedsThreshold(null, 300000), false);
  assert.equal(exceedsThreshold(undefined, 300000), false);
  assert.equal(exceedsThreshold(500000, undefined), false);
});

test('registers nothing when no threshold was handed over', async () => {
  const { registerAutoCompact } = await load('auto_compact.js');
  const pi = fakePi();
  registerAutoCompact(pi);
  assert.deepEqual(Object.keys(pi.handlers), []);
});

test('compacts once the run ends past the threshold, and only one compaction at a time', async () => {
  process.env.VIBING_PI_COMPACT_AT = '1000';
  const { registerAutoCompact } = await load('auto_compact.js');
  const pi = fakePi();
  registerAutoCompact(pi);

  const ctx = fakeContext(1500);
  pi.handlers.agent_end({}, ctx);
  pi.handlers.agent_end({}, ctx);
  assert.equal(ctx.compactions.length, 1);

  ctx.compactions[0].onComplete({});
  pi.handlers.agent_end({}, ctx);
  assert.equal(ctx.compactions.length, 2);
});

test('a failed compaction releases the guard so the next run can try again', async () => {
  process.env.VIBING_PI_COMPACT_AT = '1000';
  const { registerAutoCompact } = await load('auto_compact.js');
  const pi = fakePi();
  registerAutoCompact(pi);

  const ctx = fakeContext(1500);
  pi.handlers.agent_end({}, ctx);
  ctx.compactions[0].onError(new Error('boom'));
  pi.handlers.agent_end({}, ctx);
  assert.equal(ctx.compactions.length, 2);
});

test('stays quiet below the threshold', async () => {
  process.env.VIBING_PI_COMPACT_AT = '1000';
  const { registerAutoCompact } = await load('auto_compact.js');
  const pi = fakePi();
  registerAutoCompact(pi);

  const ctx = fakeContext(999);
  pi.handlers.agent_end({}, ctx);
  assert.equal(ctx.compactions.length, 0);
});
