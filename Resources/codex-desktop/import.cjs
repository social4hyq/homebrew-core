// The importer operates on ASAR bytes. Electron's patched fs opens .asar
// paths as virtual directories, including while the archive is being written.
const fs = process.versions.electron ? require('original-fs') : require('node:fs');
const fsp = fs.promises;
const path = require('node:path');
const { createHash } = require('node:crypto');
const { Transform } = require('node:stream');
const { pipeline } = require('node:stream/promises');
const tar = require('tar-stream');
process.env.LZMA_NATIVE_DISABLE = '1';
const { createXZDecoder } = require('xz-compat');

const resources = 'usr/lib/chatgpt/resources/';
const required = ['app/vendor.asar', 'app/webview.asar', 'icon-chatgpt.png', 'owl-electron-app.json', 'owl-app.ini',
  'owl-shell-runtime.json'];

function prepareRendererArchive(directory) {
  const destination = path.join(directory, 'app/webview.asar');
  if (!fs.existsSync(destination)) {
    const previous = path.join(directory, 'webview.asar');
    try {
      fs.renameSync(previous, destination);
    } catch (error) {
      if (error.code !== 'ENOENT' || !fs.existsSync(destination)) throw error;
    }
  }
}

async function readAt(file, length, offset) {
  const buffer = Buffer.alloc(length);
  if ((await file.read(buffer, 0, length, offset)).bytesRead !== length) {
    throw new Error('安装包不完整。');
  }
  return buffer;
}

async function dataMember(file) {
  const { size } = await file.stat();
  if ((await readAt(file, 8, 0)).toString() !== '!<arch>\n') throw new Error('无法识别 Debian 安装包。');
  let offset = 8;
  while (offset + 60 <= size) {
    const header = await readAt(file, 60, offset);
    const lengthText = header.toString('ascii', 48, 58).trim();
    const length = Number(lengthText);
    const start = offset + 60;
    if (!/^\d+$/.test(lengthText) || header.toString('ascii', 58) !== '`\n' || start + length > size) {
      throw new Error('Debian 安装包的目录无效。');
    }
    if (header.toString('ascii', 0, 16).trim().replace(/\/$/, '') === 'data.tar.xz' && length > 0) {
      return { start, end: start + length - 1 };
    }
    offset = start + length + length % 2;
  }
  throw new Error('安装包缺少 data.tar.xz。');
}

async function extractResources(file, stage, onProgress) {
  const range = await dataMember(file);
  const source = file.createReadStream({ ...range, autoClose: false });
  const watched = new Transform({ transform(chunk, encoding, done) {
    if (onProgress) onProgress(chunk.length);
    done(null, chunk);
  } });
  const extract = tar.extract();
  const seen = new Set();
  const unpackedPrefix = 'app.asar.unpacked/';
  extract.on('entry', (header, entry, next) => {
    (async () => {
      const name = header.name.replace(/^\.\//, '').replace(/\/$/, '');
      const relative = name.startsWith(resources) ? name.slice(resources.length) : '';
      let target = relative;
      if (name === 'usr/lib/chatgpt/owl-shell-runtime.json') target = 'owl-shell-runtime.json';
      if (relative === 'app.asar') target = 'app/vendor.asar';
      if (relative === 'webview.asar') target = 'app/webview.asar';
      if (relative.startsWith(unpackedPrefix)) target = `app/vendor.asar.unpacked/${relative.slice(unpackedPrefix.length)}`;
      if (!target || header.type === 'directory') {
        for await (const _ of entry) { /* Drain files outside the resource tree. */ }
        return;
      }
      if (target.includes('\\') || target.split('/').some(part => !part || part === '.' || part === '..')) {
        throw new Error(`unsafe resource path: ${target}`);
      }
      if (header.type !== 'file' || seen.has(target)) throw new Error(`unsupported resource entry: ${target}`);
      seen.add(target);
      const destination = path.join(stage, target);
      await fsp.mkdir(path.dirname(destination), { recursive: true, mode: 0o700 });
      await pipeline(entry, fs.createWriteStream(destination, { flags: 'wx', mode: 0o600 }));
    })().then(() => next(), next);
  });
  try {
    await pipeline(source, watched, createXZDecoder(), extract);
  } finally {
    source.destroy();
  }
  if (!required.every(name => seen.has(name)) || ![...seen].some(name => name.startsWith('app/vendor.asar.unpacked/'))) {
    throw new Error('安装包缺少桌面组件所需的资源。');
  }
}

async function checkManifest(directory, version) {
  const file = await fsp.open(path.join(directory, 'app/vendor.asar'), 'r');
  try {
    const header = await readAt(file, 16, 0);
    const dataOffset = header.readUInt32LE(4) + 8;
    const headerLength = header.readUInt32LE(12);
    if (header.readUInt32LE(0) !== 4 || !headerLength || headerLength > 16 * 1024 * 1024 || 16 + headerLength > dataOffset) {
      throw new Error('桌面组件的 ASAR 目录无效。');
    }
    const index = JSON.parse(await readAt(file, headerLength, 16));
    const entry = index.files?.['package.json'];
    if (!validEntry(entry, dataOffset, (await file.stat()).size) || entry.size > 1024 * 1024) {
      throw new Error('桌面组件缺少有效的 package.json。');
    }
    const metadata = JSON.parse(await readAt(file, entry.size, dataOffset + Number(entry.offset)));
    if (metadata.version !== version || metadata.name !== 'openai-codex-electron' || metadata.main !== '.vite/build/early-bootstrap.js') {
      throw new Error('桌面组件的名称、版本或入口与预期不符。');
    }
    const main = metadata.main.split('/').reduce((node, part) => node?.files?.[part], index);
    if (!validEntry(main, dataOffset, (await file.stat()).size)) {
      throw new Error('桌面组件的应用入口缺失或损坏。');
    }
  } finally {
    await file.close();
  }
}

function validEntry(entry, start, size) {
  const offset = Number(entry?.offset);
  return typeof entry?.offset === 'string' && /^\d+$/.test(entry.offset) &&
    Number.isSafeInteger(offset) && Number.isSafeInteger(entry.size) && entry.size > 0 &&
    offset + entry.size <= size - start;
}

async function installedPayload(root, pins) {
  try {
    const { sha256 } = JSON.parse(await fsp.readFile(path.join(root, 'active.json'), 'utf8'));
    const pin = pins.find(candidate => candidate.sha256 === sha256);
    if (!pin) return null;
    const directory = path.join(root, pin.sha256);
    await checkManifest(directory, pin.version);
    return { version: pin.version, directory };
  } catch (error) {
    if (error.code === 'ENOENT') return null;
    throw error;
  }
}

async function importPackage(source, root, pins, onProgress) {
  const report = typeof onProgress === 'function' ? onProgress : () => {};
  let lastReport = 0;
  const throttled = (pct, stage) => {
    const now = Date.now();
    if (pct !== null && pct < 100 && now - lastReport < 200) return;
    lastReport = now;
    report(pct, stage);
  };
  await fsp.mkdir(root, { recursive: true, mode: 0o700 });
  const stage = await fsp.mkdtemp(path.join(root, '.import-'));
  const snapshot = path.join(stage, 'source.deb');
  const payload = path.join(stage, 'payload');
  try {
    await fsp.mkdir(payload, { mode: 0o700 });
    const parent = await fsp.open(source, 'r');
    const digest = createHash('sha256');
    let total = 0;
    try {
      const info = await parent.stat();
      if (!info.isFile()) throw new Error('请选择本机上的普通 .deb 文件。');
      if (info.size > 1024 ** 3) throw new Error('安装包超过 1 GB。');
      total = info.size;
      const hashOutput = new Transform({ transform(chunk, encoding, done) { digest.update(chunk); done(null, chunk); } });
      const copy = fs.createWriteStream(snapshot, { flags: 'wx', mode: 0o600 });
      const stream = parent.createReadStream({ autoClose: false });
      let copied = 0;
      const counted = new Transform({ transform(chunk, encoding, done) {
        copied += chunk.length;
        throttled(Math.min(49, Math.floor(copied / total * 49)), '复制安装包');
        done(null, chunk);
      } });
      await pipeline(stream, counted, hashOutput, copy);
    } finally {
      await parent.close();
    }
    const checksum = digest.digest('hex');
    const pin = pins.find(candidate => candidate.sha256 === checksum);
    if (!pin) throw new Error('SHA-256 校验失败，请选择此版本支持的官方安装包。');
    const directory = path.join(root, pin.sha256);
    const installed = await installedPayload(root, pins);
    if (installed?.directory === directory) return installed;
    const file = await fsp.open(snapshot, 'r');
    let consumed = 0;
    try {
      await extractResources(file, payload, (bytes) => {
        consumed += bytes;
        throttled(50 + Math.min(39, Math.floor(consumed / total * 39)), '解包桌面组件');
      });
    } finally {
      await file.close();
    }
    throttled(90, '校验桌面组件');
    await checkManifest(payload, pin.version);
    throttled(95, '写入组件');
    try {
      await fsp.rename(payload, directory);
    } catch (error) {
      if (!['EEXIST', 'ENOTEMPTY'].includes(error.code)) throw error;
      await checkManifest(directory, pin.version);
    }
    const pointer = path.join(stage, 'active.json');
    await fsp.writeFile(pointer, JSON.stringify({ sha256: pin.sha256 }), { mode: 0o600 });
    await fsp.rename(pointer, path.join(root, 'active.json'));
    throttled(100, '导入完成');
    return { version: pin.version, directory };
  } finally {
    await fsp.rm(stage, { recursive: true, force: true });
  }
}

module.exports = { importPackage, installedPayload, prepareRendererArchive };
