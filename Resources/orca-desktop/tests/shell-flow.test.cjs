'use strict';

// Exercise pairing and quitting against Electron and runtime stand-ins.
const assert = require('node:assert/strict');
const childProcess = require('node:child_process');
const fs = require('node:fs');
const http = require('node:http');
const net = require('node:net');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');

const attach = require('../app/attach.cjs');

const appFiles = path.join(__dirname, '..', 'app');
const harness = path.join(__dirname, 'shell-harness.cjs');
const fakeOrca = path.join(__dirname, 'fake-orca.cjs');

function freePort() {
  return new Promise((resolve, reject) => {
    const server = net.createServer();
    server.listen(0, '127.0.0.1', () => { const { port } = server.address(); server.close(() => resolve(port)); });
    server.on('error', reject);
  });
}

// A copy of the app files, a HOME and a fake orca.
async function setup(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'orca-shell-'));
  const app = path.join(dir, 'app');
  fs.mkdirSync(app);
  for (const name of fs.readdirSync(appFiles)) fs.copyFileSync(path.join(appFiles, name), path.join(app, name));
  fs.copyFileSync(path.join(__dirname, '../../_shared/hap-app/quit-confirmation.cjs'), path.join(app, 'quit-confirmation.cjs'));
  const home = path.join(dir, 'home');
  fs.mkdirSync(home, { recursive: true });
  fs.copyFileSync(path.join(__dirname, '../../_shared/web-shell/tray.cjs'), path.join(app, 'tray.cjs'));
  const bin = path.join(dir, 'orca');
  fs.writeFileSync(bin, `#!/bin/sh\nexec "${process.execPath}" "${fakeOrca}" "$@"\n`, { mode: 0o755 });
  const port = await freePort();
  fs.writeFileSync(path.join(app, 'config.json'), JSON.stringify({ port, orca: bin, host: { home, path: process.env.PATH } }));
  const children = [];
  const servers = [];
  t.after(() => {
    for (const child of children) child.kill('SIGTERM'); // the harness stops the runtime it started
    for (const server of servers) server.close();
    fs.rmSync(dir, { recursive: true, force: true });
  });
  const stateFile = path.join(home, '.cache/orca-desktop/attach.json');
  return {
    dir, app, home, port, stateFile,
    setState: (state) => { fs.mkdirSync(path.dirname(stateFile), { recursive: true }); fs.writeFileSync(stateFile, JSON.stringify(state)); },
    // A runtime started manually on the configured port.
    terminalRuntime: async () => {
      const server = http.createServer((request, response) => {
        response.statusCode = request.url.startsWith('/web-index.html') ? 200 : 404;
        response.end('');
      });
      await new Promise((resolve) => server.listen(port, '127.0.0.1', resolve));
      servers.push(server);
    },
    start: (env = {}) => {
      const child = childProcess.spawn(process.execPath, [harness, app], {
        env: { PATH: process.env.PATH, HOME: home, TMPDIR: dir, ...env }, stdio: ['pipe', 'pipe', 'pipe'],
      });
      children.push(child);
      const events = [];
      let buffer = '';
      child.stdout.on('data', (chunk) => {
        buffer += chunk;
        let at;
        while ((at = buffer.indexOf('\n')) >= 0) {
          const line = buffer.slice(0, at);
          buffer = buffer.slice(at + 1);
          if (line.startsWith('@@EVENT@@')) events.push(JSON.parse(line.slice('@@EVENT@@'.length)));
        }
      });
      const exited = new Promise((resolve) => child.on('exit', resolve));
      return { child, events, exited, send: (line) => child.stdin.write(line + '\n') };
    },
  };
}

async function until(check, what) {
  for (let i = 0; i < 150; i += 1) {
    const value = check();
    if (value) return value;
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  assert.fail('timed out waiting for ' + what);
}

const isLink = (event) => event.type === 'load' && event.url.includes('#pairing=');
const loads = (run) => run.events.filter((event) => event.type === 'load').map((event) => event.url);

test('switching from a terminal runtime to the shell\'s own drops the saved server too', async (t) => {
  const ctx = await setup(t);
  ctx.setState({ lastPairedRuntimeId: 'runtime-terminal-1', lastTriedRuntimeId: null, pairedHostId: 'installation:terminal-host' });
  const run = ctx.start();
  await until(() => run.events.some(isLink), 'the link');
  assert.deepEqual(run.events.map((event) => event.type).filter((type) => type === 'load' || type === 'js'), ['load', 'js', 'load']);
});

test('the shell\'s own runtime on the same host keeps the saved server, and records the pairing', async (t) => {
  const ctx = await setup(t);
  ctx.setState({ lastPairedRuntimeId: 'runtime-terminal-1', lastTriedRuntimeId: null, pairedHostId: 'installation:own-host' });
  const run = ctx.start();
  await until(() => run.events.some(isLink), 'the link');
  assert.equal(run.events.some((event) => event.type === 'js'), false);
  fs.mkdirSync(path.dirname(ctx.stateFile), { recursive: true });
  // Its connection is logged; the shell records that the client now talks to its own runtime.
  const log = path.join(ctx.home, '.cache/orca-desktop/serve.log');
  fs.appendFileSync(log, `${new Date(Date.now() + 5000).toISOString()} [runtime-rpc] client connected device=d1 scope=runtime\n`);
  await until(() => attach.readState(ctx.stateFile).pairedHostId === 'installation:own-host', 'the own pairing');
  run.send('end');
  await run.exited;
});

test('quitting without terminals in the shell\'s own runtime exits at once', async (t) => {
  const ctx = await setup(t);
  const run = ctx.start({ FAKE_TERMINALS: '0' });
  await until(() => run.events.some(isLink), 'the pairing link');
  run.send('quit');
  await run.exited;
  assert.equal(run.events.some((event) => event.type === 'dialog'), false);
  assert.deepEqual(run.events.find((event) => event.type === 'exit'), { type: 'exit', code: 0 });
});

test('quitting asks first when the shell\'s own runtime holds terminals; cancel keeps everything', async (t) => {
  const ctx = await setup(t);
  const run = ctx.start({ FAKE_TERMINALS: '2', DIALOG_RESPONSE: '0' });
  await until(() => run.events.some(isLink), 'the pairing link');
  run.send('quit');
  const dialog = await until(() => run.events.find((event) => event.type === 'dialog'), 'the question');
  assert.equal(dialog.options.message, '有 2 个任务正在运行');
  assert.deepEqual(dialog.options.buttons, ['取消', '仍然退出']);
  await new Promise((resolve) => setTimeout(resolve, 400));
  assert.equal(run.events.some((event) => event.type === 'exit'), false);
  run.send('end');
  await run.exited;
});

test('closing the window with the tray disabled also checks for running terminals', async (t) => {
  const ctx = await setup(t);
  const run = ctx.start({ ORCA_DESKTOP_NO_TRAY: '1', FAKE_TERMINALS: '2', DIALOG_RESPONSE: '1' });
  await until(() => run.events.some(isLink), 'the pairing link');
  run.send('close');
  const dialog = await until(() => run.events.find(event => event.type === 'dialog'), 'the question');
  assert.equal(dialog.options.message, '有 2 个任务正在运行');
  assert.equal(await run.exited, 0);
});

test('confirming the question quits and ends the runtime', async (t) => {
  const ctx = await setup(t);
  const run = ctx.start({ FAKE_TERMINALS: '3', DIALOG_RESPONSE: '1' });
  await until(() => run.events.some(isLink), 'the pairing link');
  run.send('quit');
  await run.exited;
  assert.ok(run.events.some((event) => event.type === 'dialog'));
  assert.ok(run.events.some((event) => event.type === 'exit'));
});

test('a second click while the question is open quits anyway', async (t) => {
  const ctx = await setup(t);
  const run = ctx.start({ FAKE_TERMINALS: '1', DIALOG_HOLD: '1' });
  await until(() => run.events.some(isLink), 'the pairing link');
  run.send('quit');
  await until(() => run.events.some((event) => event.type === 'dialog'), 'the question');
  run.send('quit');
  await run.exited;
  assert.ok(run.events.some((event) => event.type === 'exit'));
});

test('a CLI that does not answer does not block quitting', async (t) => {
  const ctx = await setup(t);
  const run = ctx.start({ FAKE_TERMINALS: 'fail' });
  await until(() => run.events.some(isLink), 'the pairing link');
  run.send('quit');
  await run.exited;
  assert.equal(run.events.some((event) => event.type === 'dialog'), false);
  assert.ok(run.events.some((event) => event.type === 'exit'));
});

test('quitting never asks about, or stops, a runtime a terminal started', async (t) => {
  const ctx = await setup(t);
  await ctx.terminalRuntime();
  const run = ctx.start({ FAKE_TERMINALS: '5' });
  await until(() => loads(run).includes(`http://127.0.0.1:${ctx.port}/web-index.html`), 'the plain client');
  run.send('quit');
  await run.exited;
  assert.equal(run.events.some((event) => event.type === 'dialog'), false);
  assert.equal((await fetch(`http://127.0.0.1:${ctx.port}/web-index.html`)).status, 200);
});

test('first launch starts its own runtime, clears saved server and opens pairing link', async (t) => {
  const ctx = await setup(t);
  const run = ctx.start();
  await until(() => run.events.some(isLink), 'the pairing link');
  assert.deepEqual(run.events.filter(event => ['load', 'js'].includes(event.type)).map(event => event.type), ['load', 'js', 'load']);
  assert.match(run.events.find(event => event.type === 'js').code, /orca.web.runtimeEnvironment.v1/);
  run.send('quit');
  await run.exited;
  await assert.rejects(fetch(`http://127.0.0.1:${ctx.port}/web-index.html`));
});

test('embedded mode uses a private profile, an ephemeral port and bundled CLI', async (t) => {
  const ctx = await setup(t);
  const libs = path.join(ctx.dir, 'libs');
  const runtime = path.join(ctx.app, 'orca');
  fs.mkdirSync(libs);
  fs.mkdirSync(path.join(runtime, 'web'), { recursive: true });
  fs.mkdirSync(path.join(runtime, 'out/cli'), { recursive: true });
  fs.copyFileSync(fakeOrca, path.join(runtime, 'orcad-server.js'));
  fs.copyFileSync(fakeOrca, path.join(runtime, 'out/cli/index.js'));
  fs.writeFileSync(path.join(runtime, 'web/web-index.html'), '');
  fs.copyFileSync(path.join(__dirname, '../embedded/native-preload.cjs'), path.join(ctx.app, 'native-preload.cjs'));
  fs.writeFileSync(path.join(libs, 'node.bin'), `#!/bin/sh\nexec "${process.execPath}" "$@"\n`, { mode: 0o755 });
  fs.writeFileSync(path.join(libs, 'rg.bin'), 'stub');
  for (const name of ['git.bin', 'git-remote-http.bin', 'git-submodule.bin', 'git-sh-setup.bin',
    'git-sh-i18n.bin', 'git-sh-i18n--envsubst.bin']) {
    fs.writeFileSync(path.join(libs, name), 'stub');
  }
  fs.mkdirSync(path.join(ctx.app, 'git-templates'));
  const fakeLog = path.join(ctx.dir, 'fake-orca.log');
  const run = ctx.start({
    FAKE_EXEC_PATH: path.join(libs, 'electron'), FAKE_TERMINALS: '2', DIALOG_RESPONSE: '1',
    FAKE_ORCA_LOG: fakeLog,
  });
  const event = await until(() => run.events.find(isLink), 'embedded pairing link');
  const profile = path.join(ctx.dir, 'userData/orca-data/orca-runtime.json');
  assert.equal(JSON.parse(fs.readFileSync(profile)).transports[0].port, Number(new URL(event.url).port));
  assert.equal(fs.readlinkSync(path.join(ctx.dir, 'userData/bin/rg')), path.join(libs, 'rg.bin'));
  for (const name of ['git', 'git-upload-pack', 'git-receive-pack', 'git-upload-archive']) {
    assert.equal(fs.readlinkSync(path.join(ctx.dir, 'userData/bin', name)), path.join(libs, 'git.bin'));
  }
  for (const name of ['git-remote-http', 'git-remote-https', 'git-remote-ftp', 'git-remote-ftps']) {
    assert.equal(fs.readlinkSync(path.join(ctx.dir, 'userData/bin', name)), path.join(libs, 'git-remote-http.bin'));
  }
  for (const name of ['git-submodule', 'git-sh-setup', 'git-sh-i18n', 'git-sh-i18n--envsubst']) {
    assert.equal(fs.readlinkSync(path.join(ctx.dir, 'userData/bin', name)), path.join(libs, `${name}.bin`));
  }
  const runtimeLog = JSON.parse(fs.readFileSync(fakeLog, 'utf8').trim().split('\n').at(-1));
  assert.equal(runtimeLog.gitExecPath, path.join(ctx.dir, 'userData/bin'));
  assert.equal(runtimeLog.gitTemplateDir, path.join(ctx.app, 'git-templates'));
  assert.equal(runtimeLog.path.split(':')[0], libs);
  assert.equal(runtimeLog.path.split(':')[1], path.join(ctx.dir, 'userData/bin'));
  if (fs.existsSync('/storage/Users/currentUser/.gitconfig')) {
    assert.equal(runtimeLog.gitConfigGlobal, '/storage/Users/currentUser/.gitconfig');
  }
  assert.deepEqual(run.events.filter(event => ['tray-menu', 'window'].includes(event.type)).map(event => event.type), ['tray-menu', 'window']);
  run.send('quit');
  await run.exited;
  assert.equal(run.events.find(event => event.type === 'dialog').options.message, '有 2 个任务正在运行');
  await assert.rejects(fetch(new URL('/web-index.html', event.url)));
});
