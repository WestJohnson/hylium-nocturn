'use strict';
// Hylium v1: publish one agent's status for collect.py. No dependencies, network or output.
//
//   const { watch } = require('./hylium.cjs');
//   await watch('Indexer', async agent => {
//     agent.update({ task: 'Indexing', tokens: 0 });
//   }, { project: 'Search', id: 'run-1' });
//
// The result or error of the callback passes through untouched. Publishing problems are silent.
const { createHash } = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const PULSE_MS = 60_000; // collect.py calls a working agent stale after ten minutes
const COOL_MS = 1_000; // update() may be called in a hot loop
const STALE_TEMP_MS = 10_000;
const MAX_FILES = 256; // Limit Node slots independently of editor sessions.
const STATUSES = new Set(['working', 'blocked', 'error', 'finished', 'idle']);
const LABELS = ['task', 'project', 'model'];
// Keep in step with UNSAFE and label() in collect.py.
const UNSAFE = new RegExp(
  'password|passwd|secret|api[ _-]?key|token|bearer|auth|cookie|credential|private[ _-]?key|' +
  'sk-|gh[pousr]_|github_pat_|akia|xox[baprs]-|[a-z0-9_-]{32}|[a-z0-9]{24}|' +
  '(?:^| )--|^(?:sudo|sh|bash|zsh|env|curl|wget|ssh|scp|git|rm|cat|echo|ls|cd|' +
  'python[0-9.]*|pip[0-9.]*|node|npm|docker|kubectl|chmod|export|make|go|cargo)(?: |$)', 'i');

function quiet(action) {
  try { return action(); } catch { return undefined; }
}

function label(value) {
  if (typeof value !== 'string' || !/^[A-Za-z0-9][A-Za-z0-9 ._-]{0,63}$/.test(value)) return null;
  if (UNSAFE.test(value) || value.includes('..') || /[ .]$/.test(value)) return null;
  const users = [path.basename(os.homedir()), process.env.USER, process.env.LOGNAME, 'root']
    .filter(Boolean).map(name => name.toLowerCase());
  return value.toLowerCase().split(' ').some(word => users.includes(word)) ? null : value;
}

function filename(name, id) {
  let key = ['label', name];
  if (id != null) {
    if (!(typeof id === 'string' && id) && !Number.isSafeInteger(id)) throw new TypeError('id');
    key = ['id', String(id)];
  }
  return `node-${createHash('sha256').update(JSON.stringify(key)).digest('hex').slice(0, 32)}.json`;
}

// Rejects links in every component, as collect.py does. Creates only what is missing below home.
function directory() {
  const home = os.homedir();
  if (!path.isAbsolute(home)) throw new Error('home');
  let current = path.parse(home).root;
  for (const part of path.relative(current, home).split(path.sep).filter(Boolean)) {
    current = path.join(current, part);
    if (!fs.lstatSync(current).isDirectory()) throw new Error('directory');
  }
  for (const part of ['.local', 'state', 'hylium', 'agents']) {
    current = path.join(current, part);
    try { fs.mkdirSync(current, { mode: 0o700 }); } catch (error) {
      if (error.code !== 'EEXIST') throw error;
    }
    const info = fs.lstatSync(current);
    if (!info.isDirectory() || info.uid !== process.getuid()) throw new Error('directory');
    if ((part === 'hylium' || part === 'agents') && info.mode & 0o022) throw new Error('mode');
  }
  return current;
}

function replace(file, row) {
  const folder = directory();
  const target = path.join(folder, file);
  const existing = fs.lstatSync(target, { throwIfNoEntry: false });
  if (existing ? !existing.isFile() : fs.readdirSync(folder).filter(x => /^node-[0-9a-f]{32}\.json$/.test(x)).length >= MAX_FILES) return;

  // One temp name per agent, so crashes cannot accumulate files. It never ends in .json.
  const temp = path.join(folder, `.${file}.tmp`);
  const left = fs.lstatSync(temp, { throwIfNoEntry: false });
  if (left && Math.abs(Date.now() - left.mtimeMs) > STALE_TEMP_MS) fs.unlinkSync(temp);
  const { O_CREAT, O_EXCL, O_WRONLY, O_NOFOLLOW } = fs.constants;
  const fd = fs.openSync(temp, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600);
  try {
    try { fs.writeFileSync(fd, JSON.stringify(row)); } finally { fs.closeSync(fd); }
    fs.renameSync(temp, target);
  } catch (error) {
    quiet(() => fs.unlinkSync(temp));
    throw error;
  }
}

function apply(row, fields) {
  for (const key of LABELS) {
    const value = fields[key];
    if (value !== undefined) row[key] = label(value);
  }
  const { status, tokens } = fields;
  if (tokens !== undefined) row.tokens = Number.isSafeInteger(tokens) && tokens >= 0 ? tokens : null;
  if (STATUSES.has(status)) row.status = status;
}

/**
 * Run callback(agent) and publish its status until it settles.
 * options: id (needed for concurrent runs sharing a name), task, project, model, tokens, status.
 */
async function watch(name, callback, options) {
  const now = () => Math.floor(Date.now() / 1000);
  const row = { source: 'node', name: quiet(() => label(name)) ?? 'Node.js', status: 'working',
                updated: now(), started: now(), task: null, project: null, model: null, tokens: null };
  let file, pulse, cooling, dirty = false, open = true;

  const write = () => quiet(() => {
    if (!file) return;
    row.updated = now();
    replace(file, row);
  });
  const flush = () => {
    dirty = false;
    write();
    cooling = setTimeout(() => {
      cooling = undefined;
      if (dirty) flush();
    }, COOL_MS);
    cooling.unref();
  };
  const update = fields => {
    if (!open) return;
    quiet(() => apply(row, fields));
    if (cooling) dirty = true;
    else quiet(flush);
  };
  const close = status => {
    open = false;
    clearInterval(pulse);
    clearTimeout(cooling);
    row.status = status;
    write();
  };

  quiet(() => { if (options) apply(row, options); });
  quiet(() => { file = filename(row.name, options?.id); });
  write();
  pulse = setInterval(write, PULSE_MS);
  pulse.unref();

  let result;
  try {
    result = await callback(Object.freeze({ update }));
  } catch (error) {
    close('error');
    throw error;
  }
  // A callback that ends blocked, idle or in error said so deliberately.
  close(row.status === 'working' ? 'finished' : row.status);
  return result;
}

module.exports = { watch };