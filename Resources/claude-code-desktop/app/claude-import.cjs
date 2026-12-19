'use strict';

// In-app importers for Hybrora CC. They run inside Electron's Node process and
// use only files shipped in the HAP (libs/arm64-v8a) plus JavaScript
// dependencies in app/node_modules, so importing never invokes Homebrew.
const fs = process.versions.electron ? require('original-fs') : require('node:fs');
const fsp = fs.promises;
const path = require('node:path');
const crypto = require('node:crypto');
const { spawn } = require('node:child_process');
const { Transform } = require('node:stream');
const { pipeline } = require('node:stream/promises');
const { createGunzip } = require('node:zlib');
const tar = require('tar-stream');
process.env.LZMA_NATIVE_DISABLE = '1';
const { createXZDecoder } = require('xz-compat');
const { patchVendorAsar, readAppPackage } = require('./claude-asar-patch.cjs');

const MAX_DEB_BYTES = 1024 ** 3;
const MAX_CLI_BYTES = 512 * 1024 ** 2;
const VENDOR = 'usr/lib/claude-desktop/resources/';
const ASSETS = new Set(['app.asar', 'ion-dist.asar', 'icon.png', 'TrayIconLinux.png', 'TrayIconLinux-Dark.png']);
const EM_AARCH64 = 183;

function progress(report, pct, stage) {
  if (typeof report === 'function') report(pct, stage);
}

async function readAt(file, length, offset) {
  const buffer = Buffer.alloc(length);
  const result = await file.read(buffer, 0, length, offset);
  if (result.bytesRead !== length) throw new Error('安装包不完整。');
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

async function copySnapshot(source, snapshot, total, report) {
  const input = await fsp.open(source, 'r');
  let output;
  try {
    const info = await input.stat();
    if (!info.isFile()) throw new Error('请选择本机上的普通 .deb 文件。');
    if (info.size > MAX_DEB_BYTES) throw new Error('安装包超过 1 GB。');
    const size = info.size;
    output = await fsp.open(snapshot, 'wx', 0o600);
    const digest = crypto.createHash('sha256');
    const buffer = Buffer.allocUnsafe(1024 * 1024);
    let copied = 0;
    let last = 0;
    while (copied < size) {
      const { bytesRead } = await input.read(buffer, 0, Math.min(buffer.length, size - copied), copied);
      if (!bytesRead) throw new Error('安装包读取不完整。');
      digest.update(buffer.subarray(0, bytesRead));
      let written = 0;
      while (written < bytesRead) {
        const result = await output.write(buffer, written, bytesRead - written, copied + written);
        if (!result.bytesWritten) throw new Error('无法写入临时安装包。');
        written += result.bytesWritten;
      }
      copied += bytesRead;
      const now = Date.now();
      if (now - last >= 200) {
        last = now;
        progress(report, Math.min(49, Math.floor(copied / size * 49)), '复制安装包');
      }
    }
    await output.close();
    output = null;
    return { size, sha256: digest.digest('hex') };
  } finally {
    await input.close();
    if (output) await output.close();
  }
}

async function extractPayload(file, stage, report) {
  const range = await dataMember(file);
  const total = range.end - range.start + 1;
  let consumed = 0;
  let last = 0;
  const source = file.createReadStream({ ...range, autoClose: false });
  const watched = new Transform({
    transform(chunk, encoding, done) {
      consumed += chunk.length;
      const now = Date.now();
      if (now - last >= 200) {
        last = now;
        progress(report, 50 + Math.min(29, Math.floor(consumed / total * 29)), '校验并解包安装包');
      }
      done(null, chunk);
    },
  });
  const extract = tar.extract();
  const seen = new Set();
  let appAsar = null;
  let failure = null;
  extract.on('entry', (header, entry, next) => {
    (async () => {
      const name = header.name.replace(/^\.\//, '').replace(/\/$/, '');
      const relative = name.startsWith(VENDOR) ? name.slice(VENDOR.length) : '';
      if (!relative || (!ASSETS.has(relative) && !relative.startsWith('app.asar.unpacked/'))) {
        for await (const _ of entry) { /* Drain files outside the resource tree. */ }
        return;
      }
      if (header.type !== 'file') {
        for await (const _ of entry) { /* Ignore non-file entries. */ }
        return;
      }
      const parts = relative.split('/');
      if (relative.includes('\\') || parts.some((part) => !part || part === '.' || part === '..') || seen.has(relative)) {
        throw new Error(`invalid or duplicate vendor member: ${relative}`);
      }
      seen.add(relative);
      if (relative === 'app.asar') {
        const chunks = [];
        let size = 0;
        for await (const chunk of entry) {
          size += chunk.length;
          if (size > MAX_DEB_BYTES) throw new Error('vendor ASAR is too large');
          chunks.push(chunk);
        }
        appAsar = Buffer.concat(chunks);
        return;
      }
      const target = relative.startsWith('app.asar.unpacked/')
        ? `vendor.asar.unpacked/${relative.slice('app.asar.unpacked/'.length)}`
        : relative;
      const destination = path.join(stage, target);
      await fsp.mkdir(path.dirname(destination), { recursive: true, mode: 0o700 });
      await pipeline(entry, fs.createWriteStream(destination, { flags: 'wx', mode: 0o600 }));
      await fsp.chmod(destination, (Number(header.mode) & 0o111) ? 0o700 : 0o600);
    })().then(() => next(), (error) => { failure = error; next(error); });
  });
  try {
    await pipeline(source, watched, createXZDecoder(), extract);
  } finally {
    source.destroy();
  }
  if (failure) throw failure;
  if (!appAsar) throw new Error('incomplete Claude desktop payload');
  for (const name of ASSETS) {
    if (!seen.has(name)) throw new Error('incomplete Claude desktop payload');
  }
  if (![...seen].some((name) => name.startsWith('app.asar.unpacked/'))) {
    throw new Error('missing Claude unpacked resources');
  }
  return appAsar;
}

async function importDesktop(source, output, pin, options = {}) {
  const report = options.onProgress;
  const parent = path.dirname(output);
  await fsp.mkdir(parent, { recursive: true, mode: 0o700 });
  const work = await fsp.mkdtemp(path.join(parent, '.claude-import-'));
  const snapshot = path.join(work, 'source.deb');
  try {
    progress(report, 0, '复制安装包');
    const { size, sha256 } = await copySnapshot(source, snapshot, 0, report);
    if (sha256 !== pin.sha256) throw new Error(`vendor package SHA-256 mismatch for Claude ${pin.version}`);
    progress(report, 50, '校验并解包安装包');
    const file = await fsp.open(snapshot, 'r');
    let appAsar;
    try {
      appAsar = await extractPayload(file, work, report);
    } finally {
      await file.close();
    }
    await fsp.rm(snapshot, { force: true });
    progress(report, 80, '适配桌面组件');
    readAppPackage(appAsar, pin.version);
    const patched = patchVendorAsar(appAsar);
    const vendorPath = path.join(work, 'vendor.asar');
    await fsp.writeFile(vendorPath, patched, { mode: 0o600 });
    await fsp.chmod(vendorPath, 0o600);
    progress(report, 95, '写入组件');
    await fsp.rename(work, output);
    progress(report, 100, '导入完成');
    return { size, output };
  } catch (error) {
    await fsp.rm(work, { recursive: true, force: true });
    throw error;
  }
}

async function extractClaudeFromTarball(source, destination) {
  const extract = tar.extract();
  let found = false;
  let failure = null;
  extract.on('entry', (header, entry, next) => {
    (async () => {
      if (!found && header.type === 'file' && path.basename(header.name) === 'claude') {
        if (Number(header.size) > MAX_CLI_BYTES) throw new Error('CLI 文件超过 512 MB。');
        found = true;
        await pipeline(entry, fs.createWriteStream(destination, { flags: 'wx', mode: 0o600 }));
        return;
      }
      for await (const _ of entry) { /* Drain other members. */ }
    })().then(() => next(), (error) => { failure = error; next(error); });
  });
  await pipeline(fs.createReadStream(source), createGunzip(), extract);
  if (failure) throw failure;
  if (!found) throw new Error('压缩包中未找到 claude 可执行文件');
}

async function isArm64Elf(file) {
  const handle = await fsp.open(file, 'r');
  try {
    const header = Buffer.alloc(20);
    const { bytesRead } = await handle.read(header, 0, 20, 0);
    if (bytesRead < 20 || header[0] !== 0x7f || header[1] !== 0x45 || header[2] !== 0x4c || header[3] !== 0x46) return false;
    if (header[4] !== 2 || header[5] !== 1) return false;
    return header.readUInt16LE(18) === EM_AARCH64;
  } finally {
    await handle.close();
  }
}

function shellQuote(value) {
  return `'${String(value).replace(/'/g, `'\\''`)}'`;
}

function wrapperScript(targetDir) {
  const shim = path.join(targetDir, 'libohos_compat.so');
  const binary = path.join(targetDir, 'claude.bin');
  return '#!/bin/sh\n'
    + 'set -eu\n'
    + 'export CLAUDE_CODE_TMPDIR="${CLAUDE_CODE_TMPDIR:-/data/storage/el2/base/cache}"\n'
    + `compat=${shellQuote(shim)}\n`
    + 'if [ -n "${LD_PRELOAD:-}" ]; then\n'
    + '  export LD_PRELOAD="$compat:$LD_PRELOAD"\n'
    + 'else\n'
    + '  export LD_PRELOAD="$compat"\n'
    + 'fi\n'
    + `exec ${shellQuote(binary)} "$@"\n`;
}

function runTool(command, args, options) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, { ...options, stdio: ['ignore', 'ignore', 'pipe'] });
    let stderr = '';
    child.stderr.on('data', (chunk) => { stderr += String(chunk); });
    child.once('error', reject);
    child.once('close', (code) => {
      if (code === 0) resolve();
      else reject(new Error(stderr.trim().split('\n').pop() || `${path.basename(command)} exited with ${code}`));
    });
  });
}

async function importCli(source, targetDir, options = {}) {
  const report = options.onProgress;
  const toolsDir = options.toolsDir;
  if (typeof toolsDir !== 'string' || !path.isAbsolute(toolsDir)) throw new Error('missing CLI import tools directory');
  const selfsign = path.join(toolsDir, 'selfsign.bin');
  const compat = path.join(toolsDir, 'libohos_compat.so');
  await fsp.access(selfsign, fs.constants.X_OK);
  await fsp.access(compat, fs.constants.R_OK);
  await fsp.mkdir(targetDir, { recursive: true, mode: 0o700 });
  const work = await fsp.mkdtemp(path.join(targetDir, '.claude-cli-'));
  try {
    const binary = path.join(work, 'claude.bin');
    progress(report, 0, '读取 CLI 文件');
    const input = await fsp.open(source, 'r');
    let magic;
    try {
      const info = await input.stat();
      if (!info.isFile() || info.size === 0 || info.size > MAX_CLI_BYTES) {
        throw new Error('请选择有效的 Linux ARM64 Claude Code CLI 文件或安装包');
      }
      const header = Buffer.alloc(4);
      const { bytesRead } = await input.read(header, 0, 4, 0);
      magic = header.subarray(0, bytesRead);
    } finally {
      await input.close();
    }
    if (magic.length >= 2 && magic[0] === 0x1f && magic[1] === 0x8b) {
      progress(report, 30, '解压 CLI 安装包');
      await extractClaudeFromTarball(source, binary);
    } else {
      progress(report, 30, '读取 CLI 文件');
      await fsp.copyFile(source, binary);
      await fsp.chmod(binary, 0o600);
    }
    if (!await isArm64Elf(binary)) {
      throw new Error('所选文件不是 Linux ARM64 (aarch64) ELF 可执行程序');
    }
    progress(report, 65, '签名 CLI 可执行文件');
    await runTool(selfsign, [binary], { cwd: work });
    await fsp.chmod(binary, 0o700);
    await fsp.copyFile(compat, path.join(targetDir, 'libohos_compat.so'));
    await fsp.chmod(path.join(targetDir, 'libohos_compat.so'), 0o755);
    const stagedWrapper = path.join(work, 'claude');
    await fsp.writeFile(stagedWrapper, wrapperScript(targetDir), { encoding: 'utf8', mode: 0o700 });
    await fsp.chmod(stagedWrapper, 0o700);
    progress(report, 90, '写入 CLI 启动器');
    await fsp.rename(binary, path.join(targetDir, 'claude.bin'));
    await fsp.rename(stagedWrapper, path.join(targetDir, 'claude'));
    progress(report, 100, 'CLI 导入完成');
    return path.join(targetDir, 'claude');
  } finally {
    await fsp.rm(work, { recursive: true, force: true });
  }
}

async function ensureCompatShim(targetDir, toolsDir) {
  if (typeof targetDir !== 'string' || !path.isAbsolute(targetDir)) return false;
  const wrapper = path.join(targetDir, 'claude');
  const binary = path.join(targetDir, 'claude.bin');
  const compat = path.join(toolsDir, 'libohos_compat.so');
  if (!fs.existsSync(wrapper) || !fs.existsSync(binary) || !fs.existsSync(compat)) return false;
  let text = '';
  try { text = fs.readFileSync(wrapper, 'utf8'); } catch { return false; }
  const needsRewrite = /\.harmonybrew|\/opt\/harmonybrew|ohos-compat-shim/.test(text);
  const localCompat = path.join(targetDir, 'libohos_compat.so');
  let changed = false;
  if (!fs.existsSync(localCompat) || fs.statSync(localCompat).size !== fs.statSync(compat).size) {
    fs.copyFileSync(compat, localCompat);
    fs.chmodSync(localCompat, 0o755);
    changed = true;
  }
  if (needsRewrite) {
    fs.writeFileSync(wrapper, wrapperScript(targetDir), { encoding: 'utf8', mode: 0o700 });
    fs.chmodSync(wrapper, 0o700);
    changed = true;
  }
  return changed;
}

module.exports = { importDesktop, importCli, ensureCompatShim, wrapperScript };
