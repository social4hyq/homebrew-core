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
  fs.copyFileSync(path.join(__dirname, '../../_shared/spawn-env/v1/spawn-env.cjs'), path.join(app, 'spawn-env.cjs'));
  fs.copyFileSync(path.join(__dirname, '../../_shared/electron-ohos-kit/v1/system-proxy.cjs'), path.join(app, 'system-proxy.cjs'));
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

test('shell window hides native title bar and loads the window chrome preload', async (t) => {
  const ctx = await setup(t);
  const run = ctx.start();
  const win = await until(() => run.events.find((event) => event.type === 'window'), 'the window');
  assert.equal(win.title, 'Orca');
  assert.equal(win.titleBarStyle, 'hidden');
  assert.equal(path.basename(win.preload || ''), 'window-chrome.cjs');
  assert.ok(fs.existsSync(win.preload));
});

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

test('menu Quit with tray enabled prompts for active agents and exits on confirm', async (t) => {
  const ctx = await setup(t);
  const agents = JSON.stringify([{ state: 'working' }, { state: 'done' }, { state: 'waiting' }]);
  const run = ctx.start({ FAKE_AGENTS: agents, FAKE_TERMINALS: '5', DIALOG_RESPONSE: '1' });
  await until(() => run.events.some(isLink), 'the pairing link');
  run.send('app-quit');
  const dialog = await until(() => run.events.find((event) => event.type === 'dialog'), 'the question');
  assert.equal(dialog.options.message, '有 2 个任务正在运行');
  await run.exited;
  assert.ok(run.events.some((event) => event.type === 'exit' && event.code === 0));
});

test('menu Quit with tray enabled does not prompt when only idle terminals or done agents exist', async (t) => {
  const ctx = await setup(t);
  const agents = JSON.stringify([{ state: 'done' }, { state: 'done' }]);
  const run = ctx.start({ FAKE_AGENTS: agents, FAKE_TERMINALS: '6' });
  await until(() => run.events.some(isLink), 'the pairing link');
  run.send('app-quit');
  await run.exited;
  assert.equal(run.events.some((event) => event.type === 'dialog'), false);
  assert.ok(run.events.some((event) => event.type === 'exit' && event.code === 0));
});

test('tray Quit does not prompt for idle terminals when agents are done', async (t) => {
  const ctx = await setup(t);
  const run = ctx.start({ FAKE_AGENTS: JSON.stringify([{ state: 'done' }]), FAKE_TERMINALS: '4' });
  await until(() => run.events.some(isLink), 'the pairing link');
  run.send('quit');
  await run.exited;
  assert.equal(run.events.some((event) => event.type === 'dialog'), false);
});

test('canceling menu Quit keeps the window runtime alive', async (t) => {
  const ctx = await setup(t);
  const run = ctx.start({ FAKE_AGENTS: JSON.stringify([{ state: 'blocked' }]), DIALOG_RESPONSE: '0' });
  await until(() => run.events.some(isLink), 'the pairing link');
  run.send('app-quit');
  await until(() => run.events.some((event) => event.type === 'dialog'), 'the question');
  await new Promise((resolve) => setTimeout(resolve, 400));
  assert.equal(run.events.some((event) => event.type === 'exit'), false);
  run.send('end');
  await run.exited;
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

test('host serve args ask for a wildcard bind so LAN phone pairing is reachable', async (t) => {
  const ctx = await setup(t);
  const fakeLog = path.join(ctx.dir, 'fake-orca.log');
  const run = ctx.start({ FAKE_ORCA_LOG: fakeLog });
  await until(() => run.events.some(isLink), 'the pairing link');
  const childStart = JSON.parse(fs.readFileSync(fakeLog, 'utf8').trim().split('\n')[0]);
  assert.deepEqual(childStart.args, ['serve', '--port', String(ctx.port), '--json', '--bind', '0.0.0.0']);
  run.send('quit');
  await run.exited;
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
  const nodeBinLog = path.join(ctx.dir, 'node-bin.log');
  fs.writeFileSync(path.join(libs, 'node.bin'),
    `#!/bin/sh\nprintf '%s\\n' "$0" >> "${nodeBinLog}"\nexec "${process.execPath}" "$@"\n`, { mode: 0o755 });
  fs.writeFileSync(path.join(libs, 'rg.bin'), 'stub');
  fs.writeFileSync(path.join(libs, 'libpcre2-8.so.0'), 'PCRE2-LIB');
  fs.writeFileSync(path.join(libs, 'pty.node'), 'ADDON-PTY');
  fs.writeFileSync(path.join(libs, 'watcher.node'), 'ADDON-WATCHER');
  const fakeLog = path.join(ctx.dir, 'fake-orca.log');
  const run = ctx.start({ FAKE_EXEC_PATH: path.join(libs, 'electron'), FAKE_TERMINALS: '2', DIALOG_RESPONSE: '1', FAKE_ORCA_LOG: fakeLog });
  const event = await until(() => run.events.find(isLink), 'embedded pairing link');
  const profile = path.join(ctx.dir, 'userData/orca-data/orca-runtime.json');
  assert.equal(JSON.parse(fs.readFileSync(profile)).transports[0].port, Number(new URL(event.url).port));
  const shimDir = path.join(ctx.dir, 'userData/bin');
  const childStart = JSON.parse(fs.readFileSync(fakeLog, 'utf8').trim().split('\n')[0]);
  assert.deepEqual(childStart.args, ['--bind', '0.0.0.0', '--web-client-root', path.join(runtime, 'web'),
    '--port', '0', '--json']);
  const pathDirs = childStart.path.split(':');
  assert.deepEqual(pathDirs.slice(0, 3), [libs, shimDir, pathDirs[2]]);
  const userData = path.join(ctx.dir, 'userData');
  assert.equal(childStart.ldLibraryPath, path.join(userData, 'orca-data', 'runtime') + ':' + libs);
  if (fs.existsSync('/storage/Users/currentUser')) {
    assert.equal(childStart.home, '/storage/Users/currentUser');
    assert.equal(childStart.cwd, '/storage/Users/currentUser');
  } else {
    assert.equal(childStart.home, path.join(userData, 'home'));
    assert.equal(childStart.cwd, path.join(userData, 'home'));
  }
  assert.equal(childStart.tmpdir, path.join(userData, 'tmp'));
  assert.equal(childStart.orcaUserData, path.join(userData, 'orca-data'));
  assert.equal(childStart.nodeOptions, `--require ${path.join(ctx.app, 'native-preload.cjs')}`);
  const stagedRuntime = path.join(childStart.orcaUserData, 'runtime', 'node.bin');
  assert.notEqual(stagedRuntime, path.join(libs, 'node.bin'));
  assert.equal(fs.existsSync(stagedRuntime), true);
  const stagedRuntimeDir = path.dirname(stagedRuntime);
  assert.equal(fs.readFileSync(path.join(stagedRuntimeDir, 'pty.node'), 'utf8'), 'ADDON-PTY');
  assert.equal(fs.readFileSync(path.join(stagedRuntimeDir, 'watcher.node'), 'utf8'), 'ADDON-WATCHER');
  assert.equal(fs.readFileSync(path.join(stagedRuntimeDir, 'rg.bin'), 'utf8'), 'stub');
  assert.equal(fs.readFileSync(path.join(stagedRuntimeDir, 'libpcre2-8.so.0'), 'utf8'), 'PCRE2-LIB');
  assert.equal(fs.readlinkSync(path.join(shimDir, 'rg')), path.join(stagedRuntimeDir, 'rg.bin'));
  assert.equal(childStart.bundleLibDir, stagedRuntimeDir);
  const hostGit = path.join(pathDirs[2], 'git');
  if (fs.existsSync(hostGit)) {
    const gitShim = path.join(shimDir, 'git');
    assert.equal((fs.statSync(gitShim).mode & 0o111) !== 0, true);
    assert.equal(fs.readFileSync(gitShim, 'utf8'), `#!/bin/sh\nunset LD_LIBRARY_PATH\nexec "${hostGit}" "$@"\n`);
    const version = childProcess.execFileSync(gitShim, ['--version'], {
      env: { PATH: childStart.path, LD_LIBRARY_PATH: libs }, encoding: 'utf8',
    });
    assert.match(version, /^git version /);
  }
  assert.deepEqual(run.events.filter(event => ['tray-menu', 'window'].includes(event.type)).map(event => event.type), ['tray-menu', 'window']);
  run.send('quit');
  await run.exited;
  assert.equal(run.events.find(event => event.type === 'dialog').options.message, '有 2 个任务正在运行');
  const nodeBinCalls = fs.readFileSync(nodeBinLog, 'utf8').trim().split('\n');
  assert.ok(nodeBinCalls.length >= 2);
  assert.deepEqual(nodeBinCalls.filter((entry) => entry !== stagedRuntime), []);
  await assert.rejects(fetch(new URL('/web-index.html', event.url)));
});

test('embedded runtime staging survives cold starts and refreshes after upgrade or tampering', async (t) => {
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
  const tagLog = path.join(ctx.dir, 'runtime-tag.log');
  const writeRuntime = (tag) => {
    fs.writeFileSync(path.join(libs, 'node.bin'),
      `#!/bin/sh\necho "${tag}" >> "${tagLog}"\nexec "${process.execPath}" "$@"\n`, { mode: 0o755 });
    fs.writeFileSync(path.join(libs, 'pty.node'), `ADDON-PTY-${tag}`);
    fs.writeFileSync(path.join(libs, 'watcher.node'), `ADDON-WATCHER-${tag}`);
    fs.writeFileSync(path.join(libs, 'rg.bin'), `RG-${tag}`, { mode: 0o755 });
    fs.writeFileSync(path.join(libs, 'libpcre2-8.so.0'), `PCRE2-${tag}`, { mode: 0o755 });
  };
  writeRuntime('v1');
  const start = () => ctx.start({ FAKE_EXEC_PATH: path.join(libs, 'electron'), FAKE_TERMINALS: '2', DIALOG_RESPONSE: '1' });
  const stop = async (run) => { run.send('quit'); await run.exited; };
  const stagedDir = path.join(ctx.dir, 'userData/orca-data/runtime');
  const staged = (name) => path.join(stagedDir, name);

  // First launch stages verified copies and makes the Node runtime executable.
  let run = start();
  await until(() => run.events.some(isLink), 'first embedded pairing link');
  assert.equal(fs.readFileSync(staged('pty.node'), 'utf8'), 'ADDON-PTY-v1');
  assert.equal(fs.readFileSync(staged('watcher.node'), 'utf8'), 'ADDON-WATCHER-v1');
  assert.equal(fs.readFileSync(staged('rg.bin'), 'utf8'), 'RG-v1');
  assert.equal(fs.readFileSync(staged('libpcre2-8.so.0'), 'utf8'), 'PCRE2-v1');
  assert.match(fs.readFileSync(staged('node.bin'), 'utf8'), /echo "v1"/);
  assert.equal(fs.statSync(staged('node.bin')).mode & 0o777, 0o700);
  assert.equal(fs.statSync(staged('rg.bin')).mode & 0o777, 0o755);
  assert.equal(fs.readlinkSync(path.join(ctx.dir, 'userData/bin/rg')), staged('rg.bin'));
  const firstInodes = Object.fromEntries(['node.bin', 'pty.node', 'watcher.node', 'rg.bin', 'libpcre2-8.so.0']
    .map((name) => [name, fs.statSync(staged(name)).ino]));
  await stop(run);

  // A second cold start verifies the existing copies and leaves them in place.
  run = start();
  await until(() => run.events.some(isLink), 'second embedded pairing link');
  for (const name of ['node.bin', 'pty.node', 'watcher.node', 'rg.bin', 'libpcre2-8.so.0']) {
    assert.equal(fs.statSync(staged(name)).ino, firstInodes[name], `cold start reuses ${name}`);
  }
  assert.equal(fs.readFileSync(staged('pty.node'), 'utf8'), 'ADDON-PTY-v1');
  await stop(run);

  // Upgrading the packaged runtime refreshes all staged files; a corrupted
  // staged addon is replaced with the verified package copy as well.
  writeRuntime('v2');
  fs.writeFileSync(staged('pty.node'), 'CORRUPTED');
  run = start();
  await until(() => run.events.some(isLink), 'upgrade embedded pairing link');
  assert.equal(fs.readFileSync(staged('pty.node'), 'utf8'), 'ADDON-PTY-v2');
  assert.equal(fs.readFileSync(staged('watcher.node'), 'utf8'), 'ADDON-WATCHER-v2');
  assert.equal(fs.readFileSync(staged('rg.bin'), 'utf8'), 'RG-v2');
  assert.equal(fs.readFileSync(staged('libpcre2-8.so.0'), 'utf8'), 'PCRE2-v2');
  assert.match(fs.readFileSync(staged('node.bin'), 'utf8'), /echo "v2"/);
  assert.equal(fs.readlinkSync(path.join(ctx.dir, 'userData/bin/rg')), staged('rg.bin'));
  for (const name of ['node.bin', 'pty.node', 'watcher.node', 'rg.bin', 'libpcre2-8.so.0']) {
    assert.notEqual(fs.statSync(staged(name)).ino, firstInodes[name], `upgrade refreshes ${name}`);
  }
  await stop(run);
  const tags = fs.readFileSync(tagLog, 'utf8').trim().split('\n');
  assert.ok(tags.includes('v1'));
  assert.ok(tags.includes('v2'));
  assert.equal(tags.at(-1), 'v2');
});

test('window chrome IPC serves only the shell window and drives edit, view, window, zoom, settings and quit', async (t) => {
  const ctx = await setup(t);
  const run = ctx.start({ DIALOG_RESPONSE: '0', FAKE_AGENTS: JSON.stringify([{ state: 'working' }]) });
  await until(() => run.events.some(isLink), 'the pairing link');

  run.send('ipc-foreign:' + JSON.stringify({ type: 'window', command: 'minimize' }));
  const foreign = await until(() => run.events.find((event) => event.type === 'ipc-result'), 'foreign reply');
  assert.equal(foreign.result, null);
  assert.equal(run.events.some((event) => event.type === 'win-minimize'), false);

  const sendReq = (req) => run.send('ipc:' + JSON.stringify(req));
  for (const command of ['undo', 'redo', 'cut', 'copy', 'paste', 'select-all', 'bad-cmd']) {
    sendReq({ type: 'edit', command });
  }
  for (const command of ['reload', 'force-reload', 'toggle-devtools', 'minimize', 'toggle-maximize', 'toggle-maximize',
                         'toggle-fullscreen', 'toggle-fullscreen', 'about']) {
    sendReq({ type: 'window', command });
  }
  sendReq({ type: 'zoom', direction: 'in' });
  sendReq({ type: 'zoom', direction: 'out' });
  sendReq({ type: 'zoom', direction: 'out' });
  sendReq({ type: 'zoom', direction: 'reset' });
  for (const key of ['showTasksButton', 'showMobileButton', 'uiLanguage']) {
    sendReq({ type: 'toggle-setting', key });
  }
  sendReq({ type: 'key-press', key: 'k', modifiers: ['control', 'meta'] });
  sendReq({ type: 'key-press', key: 'bad-key', modifiers: ['control'] });
  sendReq({ type: 'trusted-click', x: 40, y: 18 });
  sendReq({ type: 'trusted-click', x: -5, y: 18 });
  sendReq({ type: 'state' });

  await until(() => run.events.some((e) => e.type === 'ipc-result' && e.tag === '{"type":"state"}'), 'state reply');
  const stateEvent = run.events.find((e) => e.type === 'ipc-result' && e.tag === '{"type":"state"}');
  assert.deepEqual(stateEvent.result, { maximized: false, zoomLevel: 0 });

  assert.deepEqual(run.events.filter((e) => e.type === 'wc-input').map((e) => e.input.type),
                   ['keyDown', 'keyUp', 'mouseMove', 'mouseDown', 'mouseUp']);
  assert.deepEqual(run.events.find((e) => e.type === 'wc-input').input.modifiers, ['control']);
  assert.deepEqual(run.events.filter((e) => e.type === 'wc-edit').map((e) => e.method),
                   ['undo', 'redo', 'cut', 'copy', 'paste', 'selectAll']);
  assert.ok(run.events.some((e) => e.type === 'wc-reload'));
  assert.ok(run.events.some((e) => e.type === 'wc-reload-ignore'));
  assert.ok(run.events.some((e) => e.type === 'wc-devtools'));
  assert.ok(run.events.some((e) => e.type === 'win-minimize'));
  assert.ok(run.events.some((e) => e.type === 'win-maximize'));
  assert.ok(run.events.some((e) => e.type === 'win-unmaximize'));
  assert.deepEqual(run.events.filter((e) => e.type === 'win-fullscreen').map((e) => e.value), [true, false]);
  assert.ok(run.events.some((e) => e.type === 'dialog' && e.options.title === '关于 Orca'));
  assert.deepEqual(run.events.filter((e) => e.type === 'wc-zoom').map((e) => e.level), [0.5, 0, -0.5, 0]);

  const settingScripts = run.events.filter((e) => e.type === 'js' && e.code.includes('.set({')).map((e) => e.code);
  assert.equal(settingScripts.length, 2);
  assert.ok(settingScripts[0].includes('"showTasksButton"'));
  assert.ok(settingScripts[1].includes('"showMobileButton"'));
  assert.ok(!settingScripts.some((code) => code.includes('uiLanguage')));

  sendReq({ type: 'window', command: 'quit' });
  await until(() => run.events.some((event) => event.type === 'dialog' && event.options.title === '退出 Orca'), 'quit dialog');
  run.send('end');
  await run.exited;
});
