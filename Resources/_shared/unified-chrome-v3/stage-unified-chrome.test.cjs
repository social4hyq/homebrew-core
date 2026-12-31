'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');

const { stage } = require('./stage-unified-chrome.cjs');

test('stages entry wrapper, shared files and validated patches', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'uc-stage-test-'));
  try {
    const appDir = path.join(dir, 'app');
    fs.mkdirSync(path.join(appDir, 'out'), { recursive: true });
    fs.writeFileSync(path.join(appDir, 'package.json'), JSON.stringify({ name: 'demo', main: './out/main.js', type: 'module' }));
    fs.writeFileSync(path.join(appDir, 'out/main.js'), 'const opts = { titleBarStyle: "default" };\nexport default opts;\n');
    stage(appDir, {
      appName: 'Demo',
      barHeight: 32,
      hideSelectors: ['.legacy'],
      cssRules: [['.spacer', 'width', '8px']],
      patches: [{ file: 'out/*.js', find: 'titleBarStyle: "default"', replace: 'titleBarStyle: "hidden"', count: 1 }],
    });
    const pkg = JSON.parse(fs.readFileSync(path.join(appDir, 'package.json'), 'utf8'));
    assert.equal(pkg.main, 'unified-chrome-entry.cjs');
    assert.ok(fs.existsSync(path.join(appDir, 'unified-chrome.cjs')));
    assert.ok(fs.existsSync(path.join(appDir, 'unified-chrome-preload.cjs')));
    const main = fs.readFileSync(path.join(appDir, 'out/main.js'), 'utf8');
    assert.ok(main.includes('titleBarStyle: "hidden"'));
    const entry = fs.readFileSync(path.join(appDir, 'unified-chrome-entry.cjs'), 'utf8');
    assert.ok(entry.includes('path.resolve(__dirname, "./out/main.js")'));
    assert.ok(entry.includes('hideSelectors') && entry.includes('.legacy'));
    assert.ok(!entry.includes('extraCss'));
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('rejects patch anchors with unexpected counts', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'uc-stage-test-'));
  try {
    const appDir = path.join(dir, 'app');
    fs.mkdirSync(appDir, { recursive: true });
    fs.writeFileSync(path.join(appDir, 'package.json'), JSON.stringify({ name: 'demo', main: 'main.cjs' }));
    fs.writeFileSync(path.join(appDir, 'main.cjs'), 'const x = 1;\n');
    assert.throws(() => stage(appDir, {
      patches: [{ file: 'main.cjs', find: 'const x = 1;', replace: 'const x = 2;', count: 2 }],
    }), /count mismatch/);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('refreshes product.json checksums after workbench patch', () => {
  const crypto = require('node:crypto');
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'uc-stage-ck-'));
  try {
    const appDir = path.join(dir, 'app');
    fs.mkdirSync(path.join(appDir, 'out/vs/workbench'), { recursive: true });
    fs.writeFileSync(path.join(appDir, 'package.json'), JSON.stringify({ name: 'demo', main: 'main.js' }));
    fs.writeFileSync(path.join(appDir, 'main.js'), 'console.log(1);\n');
    const wbPath = path.join(appDir, 'out/vs/workbench/workbench.js');
    fs.writeFileSync(wbPath, 'console.log("old");\n');
    const sha = (s) => crypto.createHash('sha256').update(s).digest('base64').replace(/=+$/, '');
    fs.writeFileSync(path.join(appDir, 'product.json'), JSON.stringify({ checksums: { 'vs/workbench/workbench.js': sha('console.log("old");\n') } }));
    stage(appDir, {
      appName: 'Demo',
      patches: [{ file: 'out/vs/workbench/workbench.js', find: 'old', replace: 'new', count: 1 }],
    });
    const prod = JSON.parse(fs.readFileSync(path.join(appDir, 'product.json'), 'utf8'));
    const expected = sha(fs.readFileSync(wbPath));
    assert.equal(prod.checksums['vs/workbench/workbench.js'], expected);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
