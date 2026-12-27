#!/usr/bin/env node
'use strict';

const fs = require('node:fs');
const path = require('node:path');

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

function findBrowsersJson() {
  const explicit = option('--browsers-json');
  if (explicit) return path.resolve(explicit);
  if (process.env.PW_CORE_BROWSERS_JSON) return path.resolve(process.env.PW_CORE_BROWSERS_JSON);
  const candidates = [
    path.join(process.cwd(), 'node_modules', 'playwright-core', 'browsers.json'),
    path.join(process.cwd(), 'node_modules', 'playwright', 'node_modules', 'playwright-core', 'browsers.json'),
  ];
  for (const c of candidates) if (fs.existsSync(c)) return c;
  return null;
}

const browsersJson = findBrowsersJson();
if (!browsersJson || !fs.existsSync(browsersJson)) {
  console.error('playwright-core/browsers.json not found; pass --browsers-json <path> from your Playwright project.');
  process.exit(1);
}

const home = process.env.HOME || '/storage/Users/currentUser';
const registry = process.env.PLAYWRIGHT_BROWSERS_PATH || path.join(home, '.cache', 'ms-playwright');
const browsers = JSON.parse(fs.readFileSync(browsersJson, 'utf8')).browsers;
const revision = (name) => {
  const entry = browsers.find((b) => b.name === name);
  if (!entry) throw new Error(`revision for ${name} missing in ${browsersJson}`);
  return entry.revision;
};

const chromiumRev = revision('chromium');
const shellRev = revision('chromium-headless-shell');
const ffmpegRev = revision('ffmpeg');
const bridgePath = path.join(__dirname, 'pw-pipe-bridge.cjs');
const nodeBin = stableNodePath();

function installStub(target, browserDir) {
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, `#!/bin/sh\nexec "${nodeBin}" "${bridgePath}" "$@"\n`);
  fs.chmodSync(target, 0o755);
  fs.writeFileSync(path.join(browserDir, 'INSTALLATION_COMPLETE'), '');
}

installStub(
  path.join(registry, `chromium-${chromiumRev}`, 'chrome-linux-arm64', 'chrome'),
  path.join(registry, `chromium-${chromiumRev}`),
);
installStub(
  path.join(registry, `chromium_headless_shell-${shellRev}`, 'chrome-headless-shell-linux-arm64', 'chrome-headless-shell'),
  path.join(registry, `chromium_headless_shell-${shellRev}`),
);

const ffmpegBin = stableFfmpegPath();
if (ffmpegBin) {
  const ffDir = path.join(registry, `ffmpeg-${ffmpegRev}`);
  fs.mkdirSync(ffDir, { recursive: true });
  const link = path.join(ffDir, 'ffmpeg-linux');
  try { fs.rmSync(link, { force: true }); } catch {}
  fs.symlinkSync(ffmpegBin, link);
  fs.writeFileSync(path.join(ffDir, 'INSTALLATION_COMPLETE'), '');
}

const shimPath = path.join(__dirname, 'pw-ohos-shim.cjs');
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

console.log(`Playwright launch shims installed into ${registry} (chromium-${chromiumRev}, shell-${shellRev}, ffmpeg-${ffmpegRev})`);
if (ffmpegBin) console.log(`ffmpeg -> ${ffmpegBin}`);
else console.log('Note: ffmpeg not found; video recording will be unavailable until ffmpeg is installed and chromium-pw-setup is re-run.');
console.log(`Environment file written to ${envFile}`);
