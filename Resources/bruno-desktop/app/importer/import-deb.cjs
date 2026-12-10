'use strict';

const fs = process.versions.electron ? require('original-fs') : require('node:fs');
const path = require('node:path');
const { createHash } = require('node:crypto');
const { Transform } = require('node:stream');
const { pipeline } = require('node:stream/promises');
const tar = require('tar-stream');
process.env.LZMA_NATIVE_DISABLE = '1';
const { createXZDecoder } = require('xz-compat');

const prefix = 'opt/Bruno/resources/';
const unpacked = 'app.asar.unpacked/';

async function dataRange(file) {
  const { size } = await file.stat();
  const magic = Buffer.alloc(8);
  await file.read(magic, 0, 8, 0);
  if (magic.toString() !== '!<arch>\n') throw new Error('无法识别 Debian 安装包。');
  for (let offset = 8; offset + 60 <= size;) {
    const header = Buffer.alloc(60);
    const { bytesRead } = await file.read(header, 0, header.length, offset);
    const lengthText = header.toString('ascii', 48, 58).trim();
    const length = Number(lengthText);
    const start = offset + 60;
    if (bytesRead !== header.length || !/^\d+$/.test(lengthText) || header.toString('ascii', 58) !== '`\n' || start + length > size) {
      throw new Error('Debian 安装包目录无效。');
    }
    if (header.toString('ascii', 0, 16).trim().replace(/\/$/, '') === 'data.tar.xz' && length > 0) {
      return { start, end: start + length - 1 };
    }
    offset = start + length + length % 2;
  }
  throw new Error('安装包缺少 data.tar.xz。');
}

async function importDeb(source, output, pin) {
  const snapshot = path.join(path.dirname(output), 'source.deb');
  const input = await fs.promises.open(source, 'r');
  const digest = createHash('sha256');
  let size = 0;
  try {
    if (!(await input.stat()).isFile()) throw new Error('请选择普通 Debian 安装包文件。');
    await pipeline(input.createReadStream({ autoClose: false }), new Transform({
      transform(chunk, _, done) {
        size += chunk.length;
        if (size > 1024 ** 3) return done(new Error('安装包超过 1 GiB。'));
        digest.update(chunk);
        done(null, chunk);
      },
    }), fs.createWriteStream(snapshot, { flags: 'wx', mode: 0o600 }));
  } finally {
    await input.close();
  }
  if (digest.digest('hex') !== pin.sha256) throw new Error(`Bruno ${pin.version} 安装包的 SHA-256 不匹配。`);

  const archive = await fs.promises.open(snapshot, 'r');
  let asar = false;
  let resources = false;
  try {
    const extract = tar.extract();
    extract.on('entry', (header, stream, next) => {
      (async () => {
        const name = header.name.replace(/^\.\//, '');
        const relative = name.startsWith(prefix) ? name.slice(prefix.length) : '';
        const member = relative.startsWith(unpacked) ? relative.slice(unpacked.length) : '';
        const windowsOnly = /^node_modules\/(?:@lydell\/node-pty-linux-(?:x64|arm64)\/pty\.node|native-reg\/(?:build\/Release\/reg\.node|prebuilds\/win32-[^/]+\/node\.napi\.node))$/;
        if (header.type !== 'file' || (relative !== 'app.asar' && !member) || windowsOnly.test(member)) {
          for await (const _ of stream) { /* Drain skipped archive members. */ }
          return;
        }
        if (member.includes('\\') || (member && member.split('/').some(part => !part || part === '.' || part === '..'))) {
          throw new Error(`无效的 Bruno 资源路径：${member}`);
        }
        const destination = member ? path.join(output, 'vendor.asar.unpacked', member) : path.join(output, 'vendor.asar');
        await fs.promises.mkdir(path.dirname(destination), { recursive: true, mode: 0o700 });
        await pipeline(stream, fs.createWriteStream(destination, { flags: 'wx', mode: header.mode & 0o111 ? 0o700 : 0o600 }));
        if (member) resources = true;
        else asar = true;
      })().then(() => next(), next);
    });
    const range = await dataRange(archive);
    await pipeline(archive.createReadStream({ ...range, autoClose: false }), createXZDecoder(), extract);
  } finally {
    await archive.close();
  }
  if (!asar || !resources) throw new Error('安装包缺少 Bruno 桌面组件。');
}

module.exports = { importDeb };
