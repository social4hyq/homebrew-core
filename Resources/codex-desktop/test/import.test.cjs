const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const { createHash } = require('node:crypto');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const { test } = require('node:test');
const tar = require('tar-stream');
const { importPackage, installedPayload, prepareRendererArchive } = require('../import.cjs');

async function fixture(version, extra = {}) {
  const pack = tar.pack();
  const result = Array.fromAsync(pack);
  const prefix = './usr/lib/chatgpt/resources/';
  const manifest = Buffer.from(JSON.stringify({ name: 'openai-codex-electron', version,
    main: '.vite/build/early-bootstrap.js' }));
  const entry = Buffer.from('module.exports = {};');
  const index = Buffer.from(JSON.stringify({ files: {
    'package.json': { offset: '0', size: manifest.length },
    '.vite': { files: { build: { files: { 'early-bootstrap.js': { offset: String(manifest.length), size: entry.length } } } } },
  } }));
  const paddedLength = (index.length + 3) & ~3;
  const header = Buffer.alloc(16 + paddedLength);
  [4, 8 + paddedLength, 4 + paddedLength, index.length].forEach((value, i) => header.writeUInt32LE(value, i * 4));
  index.copy(header, 16);
  const assets = {
    [prefix + 'app.asar']: Buffer.concat([header, manifest, entry]),
    [prefix + 'webview.asar']: 'renderer fixture',
    [prefix + 'app.asar.unpacked/example.node']: 'native fixture',
    [prefix + 'icon-chatgpt.png']: 'icon fixture',
    [prefix + 'owl-electron-app.json']: '{}',
    [prefix + 'owl-app.ini']: '',
    './usr/lib/chatgpt/owl-shell-runtime.json': '{}',
    './usr/bin/unrelated': 'ignored',
    ...extra,
  };
  for (const [name, contents] of Object.entries(assets)) pack.entry({ name }, contents);
  pack.finalize();
  const compressed = execFileSync('xz', ['-c'], { input: Buffer.concat(await result) });
  const memberHeader = Buffer.from('data.tar.xz'.padEnd(48) + String(compressed.length).padEnd(10) + '`\n');
  const deb = Buffer.concat([Buffer.from('!<arch>\n'), memberHeader, compressed, Buffer.alloc(compressed.length % 2)]);
  return { deb, pin: { version, sha256: createHash('sha256').update(deb).digest('hex') } };
}

test('imports an allowlisted package, stages its resources, and preserves it on a failed replacement', async t => {
  const temp = await fs.mkdtemp(path.join(os.tmpdir(), 'codex-import-test-'));
  t.after(() => fs.rm(temp, { recursive: true, force: true }));
  const source = path.join(temp, 'fixture.deb');
  const root = path.join(temp, 'runtime');
  const { deb, pin } = await fixture('1.2.3');
  await fs.writeFile(source, deb);
  assert.equal(await installedPayload(root, [pin]), null);
  const active = await importPackage(source, root, [pin]);
  assert.deepEqual(await installedPayload(root, [pin]), active);
  const renderer = path.join(active.directory, 'app/webview.asar');
  assert.equal(await fs.readFile(renderer, 'utf8'), 'renderer fixture');
  await fs.rename(renderer, path.join(active.directory, 'webview.asar'));
  prepareRendererArchive(active.directory);
  prepareRendererArchive(active.directory);
  assert.equal(await fs.readFile(renderer, 'utf8'), 'renderer fixture');
  assert.equal(await fs.readFile(path.join(active.directory, 'app/vendor.asar.unpacked/example.node'), 'utf8'), 'native fixture');
  assert.equal(await fs.readFile(path.join(active.directory, 'owl-shell-runtime.json'), 'utf8'), '{}');
  await assert.rejects(fs.stat(path.join(active.directory, 'usr/bin/unrelated')), { code: 'ENOENT' });
  await fs.appendFile(source, 'corruption');
  await assert.rejects(importPackage(source, root, [pin]), /SHA-256/);
  const bad = await fixture('1.2.4', { './usr/lib/chatgpt/resources/../escape': 'unsafe' });
  await fs.writeFile(source, bad.deb);
  await assert.rejects(importPackage(source, root, [pin, bad.pin]), /unsafe/);
  assert.deepEqual(await installedPayload(root, [pin]), active);
  assert.deepEqual((await fs.readdir(root)).sort(), [pin.sha256, 'active.json'].sort());
});
