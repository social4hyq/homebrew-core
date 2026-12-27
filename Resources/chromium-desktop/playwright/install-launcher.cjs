#!/usr/bin/env node
'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');

function option(name) {
  const i = process.argv.indexOf(name);
  return i >= 0 && i + 1 < process.argv.length ? process.argv[i + 1] : null;
}

function findOnPath(command) {
  for (const dir of (process.env.PATH || '').split(path.delimiter)) {
    if (!dir) continue;
    const p = path.join(dir, command);
    try {
      fs.accessSync(p, fs.constants.X_OK);
      if (fs.statSync(p).isFile()) return p;
    } catch {}
  }
  return null;
}

function stableCellarSubpath(rootSubdir) {
  const marker = `${path.sep}Cellar${path.sep}chromium-desktop${path.sep}`;
  const idx = __dirname.indexOf(marker);
  if (idx === -1) return __dirname;
  const prefix = __dirname.slice(0, idx);
  const candidate = path.join(prefix, 'opt', 'chromium-desktop', rootSubdir);
  return fs.existsSync(candidate) ? candidate : __dirname;
}

function stableNodePath() {
  const resolved = fs.realpathSync(process.execPath);
  const m = resolved.match(/^(.*)\/Cellar\/node\/[^/]+\/bin\/node$/);
  if (m) {
    const optNode = path.join(m[1], 'opt', 'node', 'bin', 'node');
    if (fs.existsSync(optNode)) return optNode;
  }
  return process.execPath;
}

function stableFfmpegPath() {
  const explicit = process.env.PW_OHOS_FFMPEG_BIN;
  const found = explicit || findOnPath('ffmpeg');
  if (!found || !fs.existsSync(found)) return null;
  const resolved = fs.realpathSync(found);
  const m = resolved.match(/^(.*)\/Cellar\/ffmpeg\/[^/]+\/bin\/ffmpeg$/);
  if (m) {
    const optFfmpeg = path.join(m[1], 'opt', 'ffmpeg', 'bin', 'ffmpeg');
    if (fs.existsSync(optFfmpeg)) return optFfmpeg;
  }
  return resolved;
}

function findPlaywrightCoreFrom(dir) {
  try {
    const { createRequire } = require('node:module');
    const req = createRequire(path.join(dir, 'package.json'));
    try {
      return path.join(path.dirname(req.resolve('playwright-core/package.json')), 'browsers.json');
    } catch {
      return path.join(path.dirname(req.resolve('playwright-core')), 'browsers.json');
    }
  } catch {
    return null;
  }
}

function pnpmBrowsersJsonIn(nmDir) {
  const store = path.join(nmDir, '.pnpm');
  const out = [];
  let entries = [];
  try { entries = fs.readdirSync(store); } catch { return out; }
  for (const name of entries) {
    if (!name.startsWith('playwright-core@')) continue;
    const bj = path.join(store, name, 'node_modules', 'playwright-core', 'browsers.json');
    if (fs.existsSync(bj)) out.push(bj);
  }
  return out;
}

function findBrowsersJsons() {
  const explicit = option('--browsers-json') || process.env.PW_CORE_BROWSERS_JSON;
  if (explicit) {
    const p = path.resolve(explicit);
    return fs.existsSync(p) ? [p] : [];
  }
  const found = new Set();
  const addDir = (dir) => {
    if (!dir) return;
    const bj = path.join(dir, 'node_modules', 'playwright-core', 'browsers.json');
    if (fs.existsSync(bj)) found.add(bj);
    for (const p of pnpmBrowsersJsonIn(path.join(dir, 'node_modules'))) found.add(p);
  };

  let cur = process.cwd();
  while (true) {
    addDir(cur);
    const parent = path.dirname(cur);
    if (parent === cur) break;
    cur = parent;
  }
  for (const dir of [__dirname, __dirname + path.sep + '..']) {
    const viaRequire = findPlaywrightCoreFrom(dir);
    if (viaRequire && fs.existsSync(viaRequire)) found.add(viaRequire);
  }
  const viaCwdRequire = findPlaywrightCoreFrom(process.cwd());
  if (viaCwdRequire && fs.existsSync(viaCwdRequire)) found.add(viaCwdRequire);

  try {
    const npm = findOnPath('npm') || 'npm';
    const globalRoot = execFileSync(npm, ['root', '-g'], { encoding: 'utf8', timeout: 10000, stdio: ['ignore', 'pipe', 'ignore'] }).trim();
    if (globalRoot) {
      addDir(path.dirname(globalRoot));
      const globalBj = path.join(globalRoot, 'playwright-core', 'browsers.json');
      if (fs.existsSync(globalBj)) found.add(globalBj);
    }
  } catch {}

  return [...found].sort();
}

const browsersJsonList = findBrowsersJsons();
if (browsersJsonList.length === 0) {
  console.error('playwright-core/browsers.json not found (install playwright or @playwright/test, or pass --browsers-json <path>).');
  process.exit(1);
}

const home = process.env.HOME || '/storage/Users/currentUser';
const envBrowsersPath = process.env.PLAYWRIGHT_BROWSERS_PATH;
const registry = (envBrowsersPath && envBrowsersPath !== '0') ? envBrowsersPath : path.join(home, '.cache', 'ms-playwright');

const chromiumRevs = new Set();
const shellRevs = new Set();
const ffmpegRevs = new Set();
for (const bj of browsersJsonList) {
  const data = JSON.parse(fs.readFileSync(bj, 'utf8'));
  for (const b of data.browsers || []) {
    if (b.name === 'chromium') chromiumRevs.add(b.revision);
    else if (b.name === 'chromium-headless-shell') shellRevs.add(b.revision);
    else if (b.name === 'ffmpeg') ffmpegRevs.add(b.revision);
  }
}
if (!chromiumRevs.size || !shellRevs.size) {
  console.error('playwright-core browsers.json did not list chromium/chromium-headless-shell entries.');
  process.exit(1);
}

const stablePlaywrightDir = stableCellarSubpath('share/chromium-desktop/playwright');
const bridgePath = path.join(stablePlaywrightDir, 'pw-pipe-bridge.cjs');
const shimPath = path.join(stablePlaywrightDir, 'pw-ohos-shim.cjs');
const nodeBin = stableNodePath();

function installStub(target, browserDir) {
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, `#!/bin/sh\nexec "${nodeBin}" "${bridgePath}" "$@"\n`);
  fs.chmodSync(target, 0o755);
  fs.writeFileSync(path.join(browserDir, 'INSTALLATION_COMPLETE'), '');
}

for (const rev of chromiumRevs) {
  installStub(path.join(registry, `chromium-${rev}`, 'chrome-linux-arm64', 'chrome'), path.join(registry, `chromium-${rev}`));
}
for (const rev of shellRevs) {
  installStub(path.join(registry, `chromium_headless_shell-${rev}`, 'chrome-headless-shell-linux-arm64', 'chrome-headless-shell'), path.join(registry, `chromium_headless_shell-${rev}`));
}

const ffmpegBin = stableFfmpegPath();
if (ffmpegBin) {
  for (const rev of ffmpegRevs) {
    const ffDir = path.join(registry, `ffmpeg-${rev}`);
    fs.mkdirSync(ffDir, { recursive: true });
    const link = path.join(ffDir, 'ffmpeg-linux');
    try { fs.rmSync(link, { force: true }); } catch {}
    fs.symlinkSync(ffmpegBin, link);
    fs.writeFileSync(path.join(ffDir, 'INSTALLATION_COMPLETE'), '');
  }
}

const configHome = process.env.XDG_CONFIG_HOME || path.join(home, '.config');
const envFile = option('--env-out') || path.join(configHome, 'chromium-desktop', 'pw-env.sh');
fs.mkdirSync(path.dirname(envFile), { recursive: true });
fs.writeFileSync(envFile, [
  '# Source this file to use upstream Playwright with the Chromium HAP from chromium-desktop.',
  `export NODE_OPTIONS="--require ${shimPath}\${NODE_OPTIONS:+ \$NODE_OPTIONS}"`,
  'export PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1',
  `export PW_OHOS_BUNDLE_ID="\${PW_OHOS_BUNDLE_ID:-com.social4hyq.chromium}"`,
  '',
].join('\n'));

console.log(`Playwright launch shims installed into ${registry} (chromium: ${[...chromiumRevs].join(', ')})`);
console.log(`Bridge: ${bridgePath}`);
if (ffmpegBin) console.log(`ffmpeg -> ${ffmpegBin}`);
else console.log('Note: ffmpeg not found; video recording will be unavailable until ffmpeg is installed and chromium-pw-setup is re-run.');
console.log(`Environment file written to ${envFile} (source it for plain "node script.js" runs; chromium-pw already sets NODE_OPTIONS)`);
