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
const GLIBC_FILES = [
  'ld-linux-aarch64.so.1', 'libc.so.6', 'libm.so.6', 'libpthread.so.0',
  'libdl.so.2', 'librt.so.1', 'libresolv.so.2', 'libnss_files.so.2', 'libnss_dns.so.2',
];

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

async function extractTarGz(snapshot, wanted, onExtract) {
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
            const target = (type === '0' || type === '\0' || type === '') ? wanted[normalized] : null;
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

function prepareRuntime(root, toolsDir) {
  const runtimeDir = path.join(root, 'glibc');
  fs.mkdirSync(runtimeDir, { recursive: true, mode: 0o700 });
  for (const name of GLIBC_FILES) {
    const source = path.join(toolsDir, name);
    if (!fs.existsSync(source)) {
      if (name === 'ld-linux-aarch64.so.1' || name === 'libc.so.6') {
        throw new Error(`missing embedded glibc runtime file: ${name}`);
      }
      continue;
    }
    const destination = path.join(runtimeDir, name);
    let copy = true;
    try {
      if (fs.statSync(source).size === fs.statSync(destination).size) copy = false;
    } catch {}
    if (copy) {
      fs.copyFileSync(source, destination);
      fs.chmodSync(destination, name === 'ld-linux-aarch64.so.1' ? 0o755 : 0o644);
    }
  }
  return runtimeDir;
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
    const wanted = {
      [LANGUAGE_SERVER]: binary,
      [APP_ASAR]: path.join(work, 'app.asar'),
    };
    const extracted = await extractTarGz(snapshot, wanted);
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
  const printed = spawnSync(patchelf, ['--print-interpreter', engine], { encoding: 'utf8' });
  if (printed.status !== 0) return false;
  if (printed.stdout.trim() === loader) return false;
  if (typeof log === 'function') log('migrating engine interpreter away from Homebrew');
  const staging = `${engine}.migrate-${process.pid}`;
  try {
    fs.copyFileSync(engine, staging);
    try { fs.chmodSync(staging, fs.statSync(engine).mode & 0o777); } catch {}
    const patched = spawnSync(patchelf, ['--set-interpreter', loader, staging], { encoding: 'utf8' });
    if (patched.status !== 0) {
      throw new Error((patched.stderr || patched.stdout || 'patchelf failed').trim());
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

module.exports = { importLocal, prepareRuntime, ensureEngineRuntimeSync, extractAsarFile };
