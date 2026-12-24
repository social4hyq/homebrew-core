'use strict';

const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const fs = require('node:fs');
const net = require('node:net');
const os = require('node:os');
const path = require('node:path');
const { execFile } = require('node:child_process');
const test = require('node:test');

const { CLI_MARKER, createCliRegistration, installCliHost } = require('./cli-host.cjs');

function makeHome(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'obs-cli-host-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}

function makeElectronAndApp(home) {
  const listeners = new Map();
  const handlers = new Map();
  const ipcMain = {
    on(channel, fn) {
      if (!listeners.has(channel)) listeners.set(channel, []);
      listeners.get(channel).push(fn);
      return ipcMain;
    },
    handle(channel, fn) {
      handlers.set(channel, fn);
      return ipcMain;
    },
    emit(channel, ...args) {
      for (const fn of listeners.get(channel) || []) fn(...args);
    },
    invoke(channel, ...args) {
      return handlers.get(channel)(...args);
    },
  };
  class FakeApp extends EventEmitter {
    constructor() {
      super();
      this.readyPromise = new Promise((resolve) => this.once('ready', resolve));
    }
    whenReady() {
      return this.readyPromise;
    }
  }
  const userDataDir = path.join(home, 'userData');
  fs.mkdirSync(userDataDir, { recursive: true });
  return { electron: { ipcMain }, app: new FakeApp(), homeDir: home, userDataDir };
}

function tick() {
  return new Promise((resolve) => setTimeout(resolve, 30));
}

function runProcess(file, args, home) {
  return new Promise((resolve) => {
    execFile(file, args, { encoding: 'utf8', env: { ...process.env, HOME: home } }, (error, stdout, stderr) => {
      resolve({ code: error ? error.code || 1 : 0, stdout, stderr });
    });
  });
}

test('install writes executable polyglot wrapper and uninstall removes only ours', (t) => {
  const home = makeHome(t);
  const reg = createCliRegistration({ homeDir: home });
  const target = reg.install();
  assert.equal(target, path.join(home, '.local', 'bin', 'obsidian'));
  assert.ok(fs.statSync(target).mode & 0o111);
  assert.match(fs.readFileSync(target, 'utf8'), new RegExp(CLI_MARKER));

  fs.writeFileSync(target, 'foreign\n', { mode: 0o755 });
  assert.equal(reg.uninstall(), false);
  assert.equal(fs.readFileSync(target, 'utf8'), 'foreign\n');

  reg.install();
  assert.equal(reg.uninstall(), true);
  assert.equal(fs.existsSync(target), false);
  assert.equal(reg.uninstall(), false);
});

test('generated wrapper talks to bridge for read/write commands via sh and direct exec', async (t) => {
  const home = makeHome(t);
  const cacheDir = path.join(home, '.cache', 'obsidian-desktop');
  fs.mkdirSync(cacheDir, { recursive: true });
  const token = 'test-token-123';
  const received = [];
  const server = net.createServer((socket) => {
    let buf = '';
    socket.on('data', (chunk) => {
      buf += chunk.toString('utf8');
      const firstNl = buf.indexOf('\n');
      const secondNl = buf.indexOf('\n', firstNl + 1);
      if (firstNl === -1 || secondNl === -1) return;
      const gotToken = buf.slice(0, firstNl);
      const header = JSON.parse(buf.slice(firstNl + 1, secondNl));
      received.push({ gotToken, header });
      socket.end(`reply:${header.argv.join('|')}\n`);
    });
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(() => server.close());
  fs.writeFileSync(path.join(cacheDir, 'cli.json'), JSON.stringify({ port: server.address().port, token }));

  const target = createCliRegistration({ homeDir: home }).install();
  const env = { ...process.env, HOME: home };
  const runWithHome = (cmd, args) => new Promise((resolve) => {
    execFile(cmd, args, { encoding: 'utf8', env }, (error, stdout, stderr) => {
      resolve({ code: error ? error.code || 1 : 0, stdout, stderr });
    });
  });

  const viaSh = await runWithHome('/bin/sh', [target, 'append', 'content=hello world', 'file=Note']);
  assert.equal(viaSh.code, 0, viaSh.stderr);
  assert.equal(viaSh.stdout, 'reply:append|content=hello world|file=Note\n');

  const direct = await runWithHome(target, ['vault=My Vault', 'read', 'file=Recipe']);
  assert.equal(direct.code, 0, direct.stderr);
  assert.equal(direct.stdout, 'reply:vault=My Vault|read|file=Recipe\n');
  assert.equal(received.length, 2);
  assert.equal(received[0].gotToken, token);
});

test('wrapper prints friendly error and exits 1 when bridge config missing', async (t) => {
  const home = makeHome(t);
  const target = createCliRegistration({ homeDir: home }).install();
  const r = await runProcess(target, ['read'], home);
  assert.equal(r.code, 1);
  assert.match(r.stderr, /Please make sure Obsidian is running/);
});

test('IPC hooks register on toggle/Register and clean up on toggle-off', async (t) => {
  const home = makeHome(t);
  const { electron, app, userDataDir } = makeElectronAndApp(home);
  installCliHost({ electron, app, homeDir: home, userDataDir, log: () => {} });
  app.emit('ready');
  await tick();

  let upstreamRegisterCalled = false;
  let toggleState = false;
  electron.ipcMain.handle('register-cli', () => { upstreamRegisterCalled = true; return { success: false }; });
  electron.ipcMain.on('cli', (event, value) => {
    if (value === true) toggleState = true;
    if (value === false) toggleState = false;
    event.returnValue = toggleState;
  });
  electron.ipcMain.handle('other', () => 'untouched');

  const target = path.join(home, '.local', 'bin', 'obsidian');
  const registered = await electron.ipcMain.invoke('register-cli');
  assert.equal(registered.success, true);
  assert.match(registered.message, /\.local\/bin/);
  assert.equal(upstreamRegisterCalled, false);
  assert.ok(fs.existsSync(target));
  assert.equal(await electron.ipcMain.invoke('other'), 'untouched');

  electron.ipcMain.emit('cli', {}, false);
  assert.equal(fs.existsSync(target), false);

  const event = {};
  electron.ipcMain.emit('cli', event, true);
  assert.equal(toggleState, true);
  assert.equal(event.returnValue, true);
  assert.ok(fs.existsSync(target));

  const offEvent = {};
  electron.ipcMain.emit('cli', offEvent, false);
  assert.equal(offEvent.returnValue, false);
  assert.equal(fs.existsSync(target), false);
});

test('startup sync restores wrapper when obsidian.json has cli enabled', async (t) => {
  const home = makeHome(t);
  const { electron, app, userDataDir } = makeElectronAndApp(home);
  fs.writeFileSync(path.join(userDataDir, 'obsidian.json'), JSON.stringify({ cli: true }));
  const target = path.join(home, '.local', 'bin', 'obsidian');
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, 'old-version\n');

  installCliHost({ electron, app, homeDir: home, userDataDir, log: () => {} });
  app.emit('ready');
  await tick();
  assert.match(fs.readFileSync(target, 'utf8'), new RegExp(CLI_MARKER));

  fs.writeFileSync(path.join(userDataDir, 'obsidian.json'), '{broken');
  assert.doesNotThrow(() => app.emit('ready'));
});

test('register handler returns success:false instead of throwing when target dir not writable', async (t) => {
  const home = makeHome(t);
  fs.writeFileSync(path.join(home, '.local'), 'not-a-directory');
  const { electron, app, userDataDir } = makeElectronAndApp(home);
  installCliHost({ electron, app, homeDir: home, userDataDir, log: () => {} });
  app.emit('ready');
  await tick();
  electron.ipcMain.handle('register-cli', () => ({ success: true }));
  const result = await electron.ipcMain.invoke('register-cli');
  assert.equal(result.success, false);
  assert.ok(result.message.length > 0);
});
