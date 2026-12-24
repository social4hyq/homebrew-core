#!/usr/bin/env node
'use strict';

// Prepare the Antigravity language server from a local official Hub archive.
// This is used both by the HAP importer (Electron's Node) and by the
// antigravity-desktop-import host command. All helper binaries and the glibc
// runtime are copied from the HAP/host tools directory into the user's data
// directory, so the imported engine never points back into Homebrew.
const fs = process.versions.electron ? require('original-fs') : require('node:fs');
const fsp = fs.promises;
const path = require('node:path');
const os = require('node:os');
const crypto = require('node:crypto');
const { spawn, spawnSync } = require('node:child_process');
const { createGunzip } = require('node:zlib');

const MAX_ARCHIVE_BYTES = 2 * 1024 ** 3;
const LANGUAGE_SERVER = 'Antigravity-arm64/resources/bin/language_server';
const APP_ASAR = 'Antigravity-arm64/resources/app.asar';
const APP_UPDATE = 'Antigravity-arm64/resources/app-update.yml';
const APP_UNPACKED = 'Antigravity-arm64/resources/app.asar.unpacked/';
const COMPAT_SO = 'libagy_compat.so';
const GLIBC_FILES = [
  'ld-linux-aarch64.so.1', 'libc.so.6', 'libm.so.6', 'libpthread.so.0',
  'libdl.so.2', 'librt.so.1', 'libresolv.so.2', 'libnss_files.so.2', 'libnss_dns.so.2',
];

// OpenHarmony's HAP sandbox seccomp policy kills newer syscalls with SIGSYS
// instead of returning ENOSYS. Antigravity 2.42.0 reaches clone3 (435),
// close_range (436), fchmodat2 (452) and rseq (293) while serving the UI.
// Patch the pinned binaries to take their existing fallback paths.
const RUNTIME_PATCHES = {
  engine: [
    { name: 'clone3 clone fallback', offset: 0x6934b54, before: '400100b4', after: '0a000014' },
    { name: 'close_range fallback', offset: 0xa983a0c, before: '010000d4', after: 'a0048092' },
    { name: 'close_range fallback', offset: 0xa987320, before: '010000d4', after: 'a0048092' },
    { name: 'close_range fallback', offset: 0xa98738c, before: '010000d4', after: 'a0048092' },
    { name: 'close_range fallback', offset: 0xa9873e4, before: '010000d4', after: 'a0048092' },
    { name: 'fchmodat2 fchmodat fallback', offset: 0x693a99c, before: '803880d2', after: 'a00680d2' },
  ],
  libc: [
    { name: 'rseq ENOSYS', offset: 0x82d54, before: '010000d4', after: 'a0048092' },
    { name: 'close_range ENOSYS', offset: 0xd4448, before: '010000d4', after: 'a0048092' },
    { name: 'close_range ENOSYS', offset: 0xd9708, before: '010000d4', after: 'a0048092' },
    { name: 'fchmodat2 ENOSYS', offset: 0xd9db0, before: '010000d4', after: 'a0048092' },
    { name: 'clone3 ENOSYS', offset: 0xe8e64, before: '010000d4', after: 'a0048092' },
    { name: 'clone3 ENOSYS', offset: 0xeaa48, before: '010000d4', after: 'a0048092' },
    { name: 'clone3 ENOSYS', offset: 0xeaa88, before: '010000d4', after: 'a0048092' },
    { name: 'clone3 ENOSYS', offset: 0xeaac8, before: '010000d4', after: 'a0048092' },
    { name: 'clone3 ENOSYS', offset: 0xeab08, before: '010000d4', after: 'a0048092' },
    { name: 'clone3 ENOSYS', offset: 0xeacc8, before: '010000d4', after: 'a0048092' },
    { name: 'clone3 ENOSYS', offset: 0xead08, before: '010000d4', after: 'a0048092' },
    { name: 'clone3 ENOSYS', offset: 0xead88, before: '010000d4', after: 'a0048092' },
    { name: 'clone3 ENOSYS', offset: 0xeaf08, before: '010000d4', after: 'a0048092' },
  ],
  loader: [
    { name: 'rseq ENOSYS', offset: 0x10908, before: '010000d4', after: 'a0048092' },
  ],
};

function progress(report, pct, stage) {
  if (typeof report === 'function') report(pct, stage);
}

function readCString(buffer, offset, length) {
  let end = offset;
  const limit = Math.min(offset + length, buffer.length);
  while (end < limit && buffer[end] !== 0) end += 1;
  return buffer.subarray(offset, end).toString('utf8');
}

function parseOctal(buffer, offset, length) {
  const text = readCString(buffer, offset, length).trim();
  return text ? Number.parseInt(text, 8) : 0;
}

function parsePax(data) {
  const result = {};
  let position = 0;
  while (position < data.length) {
    const space = data.indexOf(0x20, position);
    if (space < 0) break;
    const length = Number.parseInt(data.subarray(position, space).toString('ascii'), 10);
    if (!Number.isSafeInteger(length) || length <= 0 || position + length > data.length) break;
    const record = data.subarray(space + 1, position + length - 1).toString('utf8');
    const equals = record.indexOf('=');
    if (equals > 0) result[record.slice(0, equals)] = record.slice(equals + 1);
    position += length;
  }
  return result;
}

function extractAsarFile(asar, filename) {
  if (asar.length < 16) return null;
  const headerLength = asar.readUInt32LE(12);
  if (!headerLength || 16 + headerLength > asar.length) return null;
  const header = JSON.parse(asar.subarray(16, 16 + headerLength).toString('utf8'));
  const dataOffset = 8 + asar.readUInt32LE(4);
  const entry = header?.files?.[filename];
  if (!entry || typeof entry.offset !== 'string' || typeof entry.size !== 'number') return null;
  const start = dataOffset + Number(entry.offset);
  const end = start + Number(entry.size);
  if (start < 0 || end > asar.length) return null;
  return asar.subarray(start, end);
}

async function extractTarGz(snapshot, wanted, onExtract, prefixDir) {
  const source = fs.createReadStream(snapshot);
  const gunzip = createGunzip();
  source.on('error', (error) => gunzip.destroy(error));
  source.pipe(gunzip);
  const extracted = new Set();
  let pending = Buffer.alloc(0);
  let current = null;
  let nextLongName = null;
  let nextPaxPath = null;
  let failure = null;

  const finalize = () => {
    const entry = current;
    current = null;
    if (!entry) return;
    if (entry.metadata) {
      const data = Buffer.concat(entry.chunks);
      if (entry.metadata === 'L') {
        nextLongName = data.toString('utf8').replace(/\0+$/, '');
      } else if (entry.metadata === 'x') {
        const pax = parsePax(data);
        if (pax.path) nextPaxPath = pax.path;
      }
      return;
    }
    if (entry.fd !== null) {
      try { fs.closeSync(entry.fd); } catch {}
      entry.fd = null;
    }
  };

  try {
    for await (const chunk of gunzip) {
      pending = pending.length ? Buffer.concat([pending, chunk]) : chunk;
      for (;;) {
        if (!current) {
          if (pending.length < 512) break;
          const block = pending.subarray(0, 512);
          if (block.every((byte) => byte === 0)) {
            pending = pending.subarray(512);
            continue;
          }
          const rawName = readCString(block, 0, 100);
          const prefix = readCString(block, 345, 155);
          let name = prefix ? `${prefix}/${rawName}` : rawName;
          const size = parseOctal(block, 124, 12);
          const type = String.fromCharCode(block[156] || 48);
          pending = pending.subarray(512);
          if (nextLongName !== null) { name = nextLongName; nextLongName = null; }
          if (nextPaxPath !== null) { name = nextPaxPath; nextPaxPath = null; }
          const normalized = name.replace(/^\.\//, '');
          if (type === 'L' || type === 'x' || type === 'g') {
            current = { metadata: type, size, remaining: size, chunks: [], padding: null };
          } else {
            const isRegularFile = type === '0' || type === '\0' || type === '';
            let target = isRegularFile ? wanted[normalized] : null;
            // GNU tar directory entries may omit the trailing slash. Let file
            // extraction create parent directories as needed.
            if (isRegularFile && !target && prefixDir && normalized.startsWith(prefixDir.tarPrefix)) {
              const relative = normalized.slice(prefixDir.tarPrefix.length);
              const parts = relative.split('/');
              if (relative && !relative.includes('\\') &&
                  !parts.some((part) => !part || part === '.' || part === '..')) {
                target = path.join(prefixDir.outDir, relative);
                fs.mkdirSync(path.dirname(target), { recursive: true, mode: 0o700 });
              }
            }
            if (target && !extracted.has(normalized)) {
              const fd = fs.openSync(target, 'wx', 0o600);
              extracted.add(normalized);
              current = { size, remaining: size, fd, padding: null };
            } else {
              current = { size, remaining: size, fd: null, padding: null };
            }
          }
          if (current.size === 0) {
            if (current.metadata) {
              finalize();
              continue;
            }
            if (current.fd !== null) {
              try { fs.closeSync(current.fd); } catch {}
              current.fd = null;
            }
            finalize();
            continue;
          }
          continue;
        }
        if (current.remaining > 0) {
          if (!pending.length) break;
          const take = Math.min(current.remaining, pending.length);
          const data = pending.subarray(0, take);
          if (current.metadata) current.chunks.push(Buffer.from(data));
          else if (current.fd !== null) fs.writeSync(current.fd, data);
          current.remaining -= take;
          pending = pending.subarray(take);
        }
        if (current.remaining === 0) {
          if (current.padding === null) current.padding = (512 - (current.size % 512)) % 512;
          if (current.padding > 0) {
            if (pending.length < current.padding) break;
            pending = pending.subarray(current.padding);
            current.padding = 0;
          }
          finalize();
        }
      }
    }
    if (current) throw new Error('archive ended in the middle of an entry');
    if (typeof onExtract === 'function') onExtract(extracted);
    return extracted;
  } catch (error) {
    failure = error;
    if (current && current.fd !== null) {
      try { fs.closeSync(current.fd); } catch {}
    }
    throw failure;
  } finally {
    source.destroy();
  }
}

function sourceDigest(toolsDir) {
  const hash = crypto.createHash('sha256');
  for (const name of GLIBC_FILES) {
    const source = path.join(toolsDir, name);
    if (!fs.existsSync(source)) continue;
    hash.update(name);
    hash.update('\0');
    hash.update(fs.readFileSync(source));
  }
  return hash.digest('hex');
}

function prepareRuntime(root, toolsDir) {
  const runtimeDir = path.join(root, 'glibc');
  const marker = path.join(root, '.glibc-source.sha256');
  const digest = sourceDigest(toolsDir);
  let markerOk = false;
  try {
    markerOk = fs.readFileSync(marker, 'utf8').trim() === digest;
  } catch {}
  const required = ['ld-linux-aarch64.so.1', 'libc.so.6'];
  const complete = markerOk && GLIBC_FILES.every((name) => {
    const source = path.join(toolsDir, name);
    return !fs.existsSync(source) || fs.existsSync(path.join(runtimeDir, name));
  });
  if (complete) return runtimeDir;

  for (const name of required) {
    if (!fs.existsSync(path.join(toolsDir, name))) {
      throw new Error(`missing embedded glibc runtime file: ${name}`);
    }
  }
  const staging = `${runtimeDir}.staging-${process.pid}`;
  const previous = `${runtimeDir}.old-${process.pid}`;
  fs.rmSync(staging, { recursive: true, force: true });
  fs.mkdirSync(staging, { recursive: true, mode: 0o700 });
  try {
    for (const name of GLIBC_FILES) {
      const source = path.join(toolsDir, name);
      if (!fs.existsSync(source)) continue;
      const destination = path.join(staging, name);
      fs.copyFileSync(source, destination);
      fs.chmodSync(destination, name === 'ld-linux-aarch64.so.1' ? 0o755 : 0o644);
    }
    let movedPrevious = false;
    try {
      if (fs.existsSync(runtimeDir)) {
        fs.rmSync(previous, { recursive: true, force: true });
        fs.renameSync(runtimeDir, previous);
        movedPrevious = true;
      }
      fs.renameSync(staging, runtimeDir);
    } catch (error) {
      if (movedPrevious && !fs.existsSync(runtimeDir) && fs.existsSync(previous)) {
        try { fs.renameSync(previous, runtimeDir); } catch {}
      }
      throw error;
    }
    try { fs.rmSync(previous, { recursive: true, force: true }); } catch {}
    fs.writeFileSync(marker, digest + '\n', { mode: 0o600 });
  } catch (error) {
    try { fs.rmSync(staging, { recursive: true, force: true }); } catch {}
    throw error;
  }
  return runtimeDir;
}

function patchBytes(buffer, patches, label) {
  let changed = false;
  for (const patch of patches) {
    const current = buffer.subarray(patch.offset, patch.offset + 4);
    const before = Buffer.from(patch.before, 'hex');
    const after = Buffer.from(patch.after, 'hex');
    if (current.equals(after)) continue;
    if (!current.equals(before)) {
      throw new Error(`${label}: unexpected bytes for ${patch.name} at 0x${patch.offset.toString(16)}`);
    }
    after.copy(buffer, patch.offset);
    changed = true;
  }
  return changed;
}

function patchAndSignSync(file, patches, signer, log, label) {
  if (!fs.existsSync(file)) return false;
  const bytes = fs.readFileSync(file);
  const changed = patchBytes(bytes, patches, label);
  if (!changed) return false;
  if (typeof log === 'function') log(`applied ${label} compatibility patches`);
  const mode = fs.statSync(file).mode & 0o777;
  const staging = `${file}.patch-${process.pid}`;
  try {
    fs.writeFileSync(staging, bytes, { mode });
    const signed = spawnSync(signer, ['--force', staging], { encoding: 'utf8' });
    if (signed.status !== 0) {
      throw new Error((signed.stderr || signed.stdout || 'selfsign failed').trim());
    }
    fs.renameSync(staging, file);
  } catch (error) {
    try { fs.rmSync(staging, { force: true }); } catch {}
    throw error;
  }
  return true;
}

function ensureCompatPreloadSync(root, toolsDir, signer, log) {
  const source = path.join(toolsDir, COMPAT_SO);
  if (!fs.existsSync(source)) return false;
  const destination = path.join(root, COMPAT_SO);
  const digest = crypto.createHash('sha256').update(fs.readFileSync(source)).digest('hex');
  const marker = `${destination}.sha256`;
  try {
    if (fs.existsSync(destination) && fs.readFileSync(marker, 'utf8').trim() === digest) return false;
  } catch {}
  const staging = `${destination}.${process.pid}`;
  try {
    fs.copyFileSync(source, staging);
    fs.chmodSync(staging, 0o755);
    const signed = spawnSync(signer, ['--force', staging], { encoding: 'utf8' });
    if (signed.status !== 0) {
      throw new Error((signed.stderr || signed.stdout || 'selfsign failed').trim());
    }
    fs.renameSync(staging, destination);
    fs.writeFileSync(marker, digest + '\n', { mode: 0o600 });
  } catch (error) {
    try { fs.rmSync(staging, { force: true }); } catch {}
    throw error;
  }
  if (typeof log === 'function') log('installed libagy_compat.so preload');
  return true;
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

async function copySnapshot(archive, snapshot, report) {
  const input = await fsp.open(archive, 'r');
  let output;
  try {
    const info = await input.stat();
    if (!info.isFile()) throw new Error('expected a regular archive of at most 2 GiB');
    if (info.size > MAX_ARCHIVE_BYTES) throw new Error('expected a regular archive of at most 2 GiB');
    output = await fsp.open(snapshot, 'wx', 0o600);
    const digest = crypto.createHash('sha256');
    const buffer = Buffer.allocUnsafe(1024 * 1024);
    let copied = 0;
    let last = 0;
    while (copied < info.size) {
      const { bytesRead } = await input.read(buffer, 0, Math.min(buffer.length, info.size - copied), copied);
      if (!bytesRead) throw new Error('archive read was incomplete');
      digest.update(buffer.subarray(0, bytesRead));
      let written = 0;
      while (written < bytesRead) {
        const result = await output.write(buffer, written, bytesRead - written, copied + written);
        if (!result.bytesWritten) throw new Error('cannot write temporary archive');
        written += result.bytesWritten;
      }
      copied += bytesRead;
      const now = Date.now();
      if (now - last >= 200) {
        last = now;
        progress(report, 10 + Math.min(29, Math.floor(copied / info.size * 29)), '复制安装包');
      }
    }
    await output.close();
    output = null;
    return { size: info.size, sha256: digest.digest('hex') };
  } finally {
    await input.close();
    if (output) await output.close();
  }
}

async function importLocal(options) {
  const { archive, home, pinPath, toolsDir } = options;
  const report = options.onProgress;
  const pin = JSON.parse(fs.readFileSync(pinPath, 'utf8'));
  const root = path.join(home, '.local/share/antigravity-desktop');
  fs.mkdirSync(root, { recursive: true, mode: 0o700 });
  const work = fs.mkdtempSync(path.join(root, '.import-'));
  try {
    const binary = path.join(work, 'language-server.bin');
    const snapshot = path.join(work, 'vendor.tar.gz');
    progress(report, 10, '复制安装包');
    const { sha256 } = await copySnapshot(archive, snapshot, report);
    progress(report, 40, '校验 SHA-256');
    if (sha256 !== pin.sha256) throw new Error('official Antigravity archive SHA-256 mismatch');
    progress(report, 65, '提取 language_server');
    const unpackedDir = path.join(work, 'app.asar.unpacked');
    const updatePath = path.join(work, 'app-update.yml');
    const wanted = {
      [LANGUAGE_SERVER]: binary,
      [APP_ASAR]: path.join(work, 'app.asar'),
      [APP_UPDATE]: updatePath,
    };
    const extracted = await extractTarGz(snapshot, wanted, undefined, {
      tarPrefix: APP_UNPACKED,
      outDir: unpackedDir,
    });
    if (!extracted.has(LANGUAGE_SERVER)) throw new Error('expected a regular language_server file');
    if (extracted.has(APP_ASAR)) {
      const asarPath = path.join(work, 'app.asar');
      const bytes = fs.readFileSync(asarPath);
      const icon = extractAsarFile(bytes, 'icon.png');
      if (icon) {
        const iconTmp = path.join(work, 'official-icon.png');
        fs.writeFileSync(iconTmp, icon, { mode: 0o644 });
        fs.chmodSync(iconTmp, 0o644);
        fs.renameSync(iconTmp, path.join(root, `${pin.sha256}.icon.png`));
      }
      fs.chmodSync(asarPath, 0o644);
      fs.renameSync(asarPath, path.join(root, `${pin.sha256}.asar`));
    }
    if (extracted.has(APP_UPDATE)) {
      fs.chmodSync(updatePath, 0o644);
      fs.renameSync(updatePath, path.join(root, 'app-update.yml'));
    }
    if (fs.existsSync(unpackedDir)) {
      fs.rmSync(path.join(root, 'app.asar.unpacked'), { recursive: true, force: true });
      fs.renameSync(unpackedDir, path.join(root, 'app.asar.unpacked'));
    }
    await fsp.rm(snapshot, { force: true });
    progress(report, 85, '适配并签名引擎');
    const runtimeDir = prepareRuntime(root, toolsDir);
    const loader = path.join(runtimeDir, 'ld-linux-aarch64.so.1');
    const patchelf = path.join(toolsDir, 'patchelf.bin');
    const signer = path.join(toolsDir, 'selfsign.bin');
    await fsp.access(patchelf, fs.constants.X_OK);
    await fsp.access(signer, fs.constants.X_OK);
    await runTool(patchelf, ['--set-interpreter', loader, binary], { cwd: work });
    await runTool(signer, [binary], { cwd: work });
    await fsp.chmod(binary, 0o700);
    await fsp.rename(binary, path.join(root, `${pin.sha256}.bin`));
    ensureEngineRuntimeSync({ engine: path.join(root, `${pin.sha256}.bin`), root, toolsDir, log: () => {} });
    progress(report, 100, '导入完成');
    return { root, engine: path.join(root, `${pin.sha256}.bin`) };
  } finally {
    await fsp.rm(work, { recursive: true, force: true });
  }
}

function ensureEngineRuntimeSync({ engine, root, toolsDir, log }) {
  if (!engine || !root || !toolsDir) return false;
  const patchelf = path.join(toolsDir, 'patchelf.bin');
  const signer = path.join(toolsDir, 'selfsign.bin');
  if (!fs.existsSync(engine) || !fs.existsSync(patchelf) || !fs.existsSync(signer)) return false;
  const runtimeDir = prepareRuntime(root, toolsDir);
  const loader = path.join(runtimeDir, 'ld-linux-aarch64.so.1');
  let changed = false;
  changed = patchAndSignSync(path.join(runtimeDir, 'libc.so.6'), RUNTIME_PATCHES.libc, signer, log, 'glibc libc') || changed;
  changed = patchAndSignSync(loader, RUNTIME_PATCHES.loader, signer, log, 'glibc loader') || changed;
  changed = ensureCompatPreloadSync(root, toolsDir, signer, log) || changed;
  const printed = spawnSync(patchelf, ['--print-interpreter', engine], { encoding: 'utf8' });
  const needsInterpreter = printed.status === 0 && printed.stdout.trim() !== loader;
  let needsEnginePatches = false;
  const fd = fs.openSync(engine, 'r');
  try {
    const word = Buffer.alloc(4);
    for (const patch of RUNTIME_PATCHES.engine) {
      fs.readSync(fd, word, 0, 4, patch.offset);
      if (word.equals(Buffer.from(patch.after, 'hex'))) continue;
      if (!word.equals(Buffer.from(patch.before, 'hex'))) {
        throw new Error(`engine: unexpected bytes for ${patch.name} at 0x${patch.offset.toString(16)}`);
      }
      needsEnginePatches = true;
    }
  } finally {
    fs.closeSync(fd);
  }
  if (!needsInterpreter && !needsEnginePatches) return changed;
  if (typeof log === 'function') {
    if (needsInterpreter) log('migrating engine interpreter away from Homebrew');
    if (needsEnginePatches) log('applying engine compatibility patches');
  }
  const staging = `${engine}.migrate-${process.pid}`;
  try {
    fs.copyFileSync(engine, staging);
    try { fs.chmodSync(staging, fs.statSync(engine).mode & 0o777); } catch {}
    if (needsEnginePatches) {
      const bytes = fs.readFileSync(staging);
      patchBytes(bytes, RUNTIME_PATCHES.engine, 'engine');
      fs.writeFileSync(staging, bytes);
    }
    if (needsInterpreter) {
      const patched = spawnSync(patchelf, ['--set-interpreter', loader, staging], { encoding: 'utf8' });
      if (patched.status !== 0) {
        throw new Error((patched.stderr || patched.stdout || 'patchelf failed').trim());
      }
    }
    const signed = spawnSync(signer, ['--force', staging], { encoding: 'utf8' });
    if (signed.status !== 0) {
      throw new Error((signed.stderr || signed.stdout || 'selfsign failed').trim());
    }
    fs.renameSync(staging, engine);
  } catch (error) {
    try { fs.rmSync(staging, { force: true }); } catch {}
    throw error;
  }
  return true;
}

function parseCli(argv) {
  const args = { archive: null, pin: null, toolsDir: null, home: null };
  for (let index = 0; index < argv.length; index += 1) {
    const value = argv[index];
    if (value === '--pin' || value === '--tools-dir' || value === '--home') {
      const next = argv[index + 1];
      if (!next) throw new Error(`missing value for ${value}`);
      if (value === '--pin') args.pin = next;
      else if (value === '--tools-dir') args.toolsDir = next;
      else args.home = next;
      index += 1;
    } else if (value === '--brew-prefix') {
      throw new Error('--brew-prefix is no longer supported; use the embedded runtime');
    } else if (!args.archive) {
      args.archive = value;
    } else {
      throw new Error(`unexpected argument: ${value}`);
    }
  }
  if (!args.archive) throw new Error('usage: import-local.cjs <archive> [--pin FILE] [--tools-dir DIR] [--home DIR]');
  return args;
}

if (require.main === module) {
  try {
    const args = parseCli(process.argv.slice(2));
    const pin = args.pin || [path.join(__dirname, 'vendor.json'), path.join(__dirname, 'engine-pin.json')]
      .find((candidate) => fs.existsSync(candidate));
    if (!pin) throw new Error('missing vendor pin file');
    const toolsDir = args.toolsDir || path.join(__dirname, 'tools');
    const home = args.home || process.env.HOME || os.homedir();
    importLocal({ archive: args.archive, home, pinPath: pin, toolsDir })
      .then(() => {
        process.stdout.write('Import complete. Run ohos-app install antigravity-desktop --start.\n');
      })
      .catch((error) => {
        process.stderr.write(`${error.message}\n`);
        process.exit(1);
      });
  } catch (error) {
    process.stderr.write(`${error.message}\n`);
    process.exit(1);
  }
}

module.exports = { importLocal, prepareRuntime, ensureEngineRuntimeSync, extractAsarFile, extractTarGz };
