'use strict';

// Build-time helper: stages unified window chrome into an Electron app directory.
// Usage: node stage-unified-chrome.cjs <appDir> <jsonConfig>
// jsonConfig: { appName, originalMain?, hideSelectors?, cssRules?, barHeight?, patches? }
// patches: [{ file: glob-ish relative path or exact rel path, find: string, replace: string, count?: number }]

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawnSync } = require('node:child_process');

function checkSyntax(code, ext) {
  const tmp = path.join(fs.mkdtempSync(path.join(require('node:os').tmpdir(), 'uc-check-')), `check${ext}`);
  fs.writeFileSync(tmp, code);
  const r = spawnSync(process.execPath, ['--check', tmp], { encoding: 'utf8' });
  fs.rmSync(path.dirname(tmp), { recursive: true, force: true });
  if (r.status !== 0) {
    throw new Error(`staged JS syntax check failed: ${String(r.stderr || '').slice(0, 500)}`);
  }
}

function walkFiles(dir, out = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.name === 'node_modules' || entry.name === '.git') continue;
    const p = path.join(dir, entry.name);
    if (entry.isDirectory()) walkFiles(p, out);
    else out.push(p);
  }
  return out;
}

function expandFileTarget(appDir, target) {
  const exact = path.resolve(appDir, target);
  if (fs.existsSync(exact) && fs.statSync(exact).isFile()) return [exact];
  // Support simple wildcard patterns (*.js or **/*.js) relative to appDir.
  const escaped = target.split('/').map((part) => {
    if (part === '**') return '.*';
    return part.replace(/[.+^${}()|[\]\\]/g, '\\$&').replace(/\*/g, '[^/]*');
  }).join('/');
  const re = new RegExp(`^${escaped}$`);
  return walkFiles(appDir).filter((p) => re.test(path.relative(appDir, p).replace(/\\/g, '/')));
}

function applyPatches(appDir, patches) {
  for (const p of patches || []) {
    const files = expandFileTarget(appDir, p.file);
    let total = 0;
    for (const f of files) {
      let text = fs.readFileSync(f, 'utf8');
      const occurrences = text.split(p.find).length - 1;
      if (occurrences === 0) continue;
      text = text.split(p.find).join(p.replace);
      checkSyntax(text, f.endsWith('.cjs') ? '.cjs' : '.mjs');
      fs.writeFileSync(f, text);
      total += occurrences;
    }
    if (p.count !== undefined && p.count !== 'any' && total !== p.count) {
      throw new Error(`stage-unified-chrome patch anchor count mismatch on ${p.file}: expected ${p.count}, applied ${total} for ${JSON.stringify(p.find.slice(0, 80))}`);
    }
    if (p.count === undefined && total === 0) {
      throw new Error(`stage-unified-chrome patch found no match on ${p.file}: ${JSON.stringify(p.find.slice(0, 80))}`);
    }
  }
}

function stage(appDir, config) {
  const pkgPath = path.join(appDir, 'package.json');
  const pkg = JSON.parse(fs.readFileSync(pkgPath, 'utf8'));
  const origMain = config.originalMain || pkg.main || 'main.cjs';
  applyPatches(appDir, config.patches);
  const prodPath = path.join(appDir, 'product.json');
  if (fs.existsSync(prodPath)) {
    const prod = JSON.parse(fs.readFileSync(prodPath, 'utf8'));
    if (prod && prod.checksums && typeof prod.checksums === 'object') {
      for (const rel of Object.keys(prod.checksums)) {
        const f = path.join(appDir, 'out', rel);
        if (fs.existsSync(f) && fs.statSync(f).isFile()) {
          prod.checksums[rel] = crypto.createHash('sha256').update(fs.readFileSync(f)).digest('base64').replace(/=+$/, '');
        }
      }
      fs.writeFileSync(prodPath, JSON.stringify(prod, null, 2) + '\n');
    }
  }

  const here = __dirname;
  for (const f of ['unified-chrome.cjs', 'unified-chrome-preload.cjs']) {
    fs.copyFileSync(path.join(here, f), path.join(appDir, f));
  }
  const entrySource = `'use strict';
const path = require('node:path');
const { pathToFileURL } = require('node:url');
require('./unified-chrome.cjs').install(${JSON.stringify({
    appName: config.appName || 'App',
    hideSelectors: config.hideSelectors || [],
    cssRules: config.cssRules || [],
    barHeight: config.barHeight || 32,
  })});
${config.preMain ? String(config.preMain) + '\n' : ''}const __target = path.resolve(__dirname, ${JSON.stringify(origMain)});
(async () => {
  try {
    require(__target);
  } catch (err) {
    if (err && (err.code === 'ERR_REQUIRE_ESM' || err.code === 'ERR_REQUIRE_ASYNC_MODULE' || /ES Module|ESM/.test(String(err && err.message)))) {
      await import(pathToFileURL(__target).href);
    } else {
      throw err;
    }
  }
})().catch((err) => {
  console.error('[unified-chrome] app entry failed: ' + (err && err.stack || err));
  process.exit(1);
});
`;
  checkSyntax(entrySource, '.cjs');
  fs.writeFileSync(path.join(appDir, 'unified-chrome-entry.cjs'), entrySource);
  pkg.main = 'unified-chrome-entry.cjs';
  fs.writeFileSync(pkgPath, JSON.stringify(pkg, null, 2) + '\n');
}

if (require.main === module) {
  const appDir = path.resolve(process.argv[2]);
  const cfg = JSON.parse(process.argv[3] || '{}');
  stage(appDir, cfg);
}

module.exports = { stage };
