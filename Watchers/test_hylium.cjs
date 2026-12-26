'use strict';
// Synthetic homes only: every test points HOME at its own scratch directory.
const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { afterEach, beforeEach, mock, test } = require('node:test');
const { watch } = require('./hylium.cjs');

const realHome = process.env.HOME;
let home, agents;

beforeEach(() => {
  home = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'hylium-'));
  process.env.HOME = home;
  agents = path.join(home, '.local/state/hylium/agents');
});

afterEach(() => {
  mock.timers.reset();
  process.env.HOME = realHome;
  fs.rmSync(home, { recursive: true, force: true });
});

const files = () => fs.readdirSync(agents);
const read = (file = files()[0]) => JSON.parse(fs.readFileSync(path.join(agents, file), 'utf8'));

test('publishes working then finished and returns the result', async () => {
  const before = Math.floor(Date.now() / 1000);
  const result = await watch('Indexer', async agent => {
    assert.equal(read().status, 'working');
    assert.equal(read().tokens, null);
    agent.update({ tokens: 0, task: 'Indexing' });
    assert.equal(read().task, 'Indexing');
    assert.equal(read().tokens, 0);
    return 42;
  }, { project: 'Search', model: 'local' });
  assert.equal(result, 42);
  const { updated, started, ...rest } = read();
  assert.deepEqual(rest, { source: 'node', name: 'Indexer', status: 'finished', task: 'Indexing',
                           project: 'Search', model: 'local', tokens: 0 });
  assert.ok(Number.isInteger(updated) && before <= started && started <= updated);
});

test('files and directories are owner-only with no temp left behind', async () => {
  await watch('Indexer', () => {});
  assert.equal(files().length, 1);
  assert.match(files()[0], /^node-[0-9a-f]{32}\.json$/);
  assert.equal(fs.statSync(path.join(agents, files()[0])).mode & 0o777, 0o600);
  for (const dir of [agents, path.dirname(agents)]) assert.equal(fs.statSync(dir).mode & 0o777, 0o700);
});

test('rethrows the same error without publishing it', async () => {
  const failure = new Error('hunter2 /private/path');
  await assert.rejects(watch('Indexer', () => { throw failure; }), error => error === failure);
  const raw = fs.readFileSync(path.join(agents, files()[0]), 'utf8');
  assert.equal(JSON.parse(raw).status, 'error');
  assert.doesNotMatch(raw, /hunter2|private/);
});

test('keeps a deliberate final status and ignores later updates', async () => {
  let saved;
  for (const status of ['blocked', 'error', 'idle', 'finished']) {
    await watch('Indexer', agent => { saved = agent; agent.update({ status }); });
    assert.equal(read().status, status);
  }
  saved.update({ status: 'working' });
  assert.equal(read().status, 'finished');
});

test('unsafe labels, unknown fields and bad values never reach disk', async () => {
  const unsafe = ['/etc/hosts', 'sk-abc', 'my password', 'rm things', 'a\nb', 'x'.repeat(65), 'a..b',
                  'dot.', 'a'.repeat(24), path.basename(home), 7, {}];
  for (const value of unsafe) {
    await watch(value, agent => agent.update({ task: value, prompt: 'leak', status: 'leak' }),
                { project: value, model: value, id: 'private-run' });
    const raw = fs.readFileSync(path.join(agents, files()[0]), 'utf8');
    const { updated, started, ...rest } = JSON.parse(raw);
    assert.deepEqual(rest, { source: 'node', name: 'Node.js', status: 'finished', task: null,
                             project: null, model: null, tokens: null });
  }
  assert.equal(files().length, 1);
  assert.doesNotMatch(files()[0], /private/);
  for (const tokens of [-1, 1.5, NaN, Infinity, 2 ** 53, '5', 5n, true, null]) {
    await watch('Indexer', agent => agent.update({ tokens }), { tokens: 9, id: 'private-run' });
    assert.equal(read().tokens, null);
  }
});

test('hostile arguments do not disturb the callback', async () => {
  const trap = new Proxy({}, { get() { throw new Error('trap'); } });
  const run = agent => { agent.update(trap); agent.update(null); agent.update(); return 'ok'; };
  assert.equal(await watch('Indexer', run, trap), 'ok');
  assert.equal(await watch(Symbol('x'), run, { id: {} }), 'ok');
});

test('one file per label, separate files per id', async () => {
  for (let i = 0; i < 3; i++) await watch('Indexer', () => {});
  assert.equal(files().length, 1);
  await Promise.all([1, 2].map(id => watch('Indexer', () => {}, { id })));
  await watch('Indexer', () => {}, { id: 1 });
  assert.equal(files().length, 3);
});

test('stops adding files at the cap but keeps updating existing ones', async () => {
  await watch('Indexer', () => {});
  const mine = files()[0];
  for (let i = files().length; i < 256; i++) fs.writeFileSync(path.join(agents, `node-${String(i).padStart(32, '0')}.json`), '{}');
  assert.equal(await watch('Another', () => 'ok'), 'ok');
  assert.equal(files().length, 256);
  await watch('Indexer', agent => agent.update({ status: 'idle' }));
  assert.equal(read(mine).status, 'idle');
});

test('refuses links, foreign file types and shared directories', async () => {
  await watch('Indexer', () => {});
  const file = path.join(agents, files()[0]);
  const outside = path.join(home, 'outside');
  fs.writeFileSync(outside, 'untouched');
  fs.unlinkSync(file);
  fs.symlinkSync(outside, file);
  assert.equal(await watch('Indexer', () => 'ok'), 'ok');
  assert.ok(fs.lstatSync(file).isSymbolicLink());
  assert.equal(fs.readFileSync(outside, 'utf8'), 'untouched');

  fs.unlinkSync(file);
  fs.chmodSync(agents, 0o770);
  assert.equal(await watch('Indexer', () => 'ok'), 'ok');
  assert.deepEqual(files(), []);

  fs.rmdirSync(agents);
  const elsewhere = path.join(home, 'elsewhere');
  fs.mkdirSync(elsewhere);
  fs.symlinkSync(elsewhere, agents);
  assert.equal(await watch('Indexer', () => 'ok'), 'ok');
  assert.deepEqual(fs.readdirSync(elsewhere), []);
});

test('an unusable home is silent', async () => {
  fs.writeFileSync(path.join(home, '.local'), '');
  assert.equal(await watch('Indexer', () => 'ok'), 'ok');
  process.env.HOME = path.join(home, 'missing');
  assert.equal(await watch('Indexer', () => 'ok'), 'ok');
  assert.ok(!fs.existsSync(process.env.HOME));
});

test('recovers an abandoned temp file', async () => {
  await watch('Indexer', () => {});
  const temp = path.join(agents, `.${files()[0]}.tmp`);
  fs.writeFileSync(temp, 'torn');
  fs.utimesSync(temp, 1, 1);
  await watch('Indexer', agent => agent.update({ status: 'idle' }));
  assert.equal(files().length, 1);
  assert.equal(read().status, 'idle');
});

test('pulses long jobs and coalesces rapid updates', async () => {
  mock.timers.enable({ apis: ['setInterval', 'setTimeout', 'Date'], now: 1_767_225_600_000 });
  const rename = mock.method(fs, 'renameSync');
  try {
    await watch('Indexer', agent => {
      for (let tokens = 0; tokens < 1000; tokens++) agent.update({ tokens });
      assert.equal(rename.mock.callCount(), 2);
      assert.equal(read().tokens, 0);
      mock.timers.tick(1000);
      assert.equal(rename.mock.callCount(), 3);
      assert.equal(read().tokens, 999);
      mock.timers.tick(59_000);
      assert.equal(read().updated, 1_767_225_660);
      assert.equal(read().started, 1_767_225_600);
    });
    const settled = rename.mock.callCount();
    mock.timers.tick(600_000);
    assert.equal(rename.mock.callCount(), settled);
  } finally {
    rename.mock.restore();
  }
});

test('the pulse never holds the process open or prints', () => {
  const script = 'const { watch } = require(process.argv[1]);' +
    'watch("Indexer", agent => { agent.update({ tokens: 1 }); return new Promise(() => {}); });';
  const child = spawnSync(process.execPath, ['-e', script, path.join(__dirname, 'hylium.cjs')],
                          { env: { HOME: home }, encoding: 'utf8', timeout: 10_000 });
  assert.equal(child.status, 0);
  assert.equal(child.stdout + child.stderr, '');
  assert.equal(read().status, 'working');
});

test('collect.py accepts the published row', async () => {
  await watch('Indexer', agent => agent.update({ task: 'Indexing', tokens: 0 }),
              { project: 'Search', model: 'local' });
  const child = spawnSync('python3', ['-I', '-B', '-'], {
    env: { HOME: home, PATH: process.env.PATH }, encoding: 'utf8', timeout: 10_000,
    input: fs.readFileSync(path.join(__dirname, 'collect.py')),
  });
  assert.equal(child.status, 0);
  const report = JSON.parse(child.stdout);
  assert.equal(report.warnings, 0);
  assert.equal(report.agents.length, 1);
  const { id, updated, started, ...rest } = report.agents[0];
  assert.deepEqual(rest, { source: 'node', name: 'Indexer', status: 'finished', model: 'local',
                           project: 'Search', task: 'Indexing', tokens: 0 });
  assert.ok(started <= updated);
});