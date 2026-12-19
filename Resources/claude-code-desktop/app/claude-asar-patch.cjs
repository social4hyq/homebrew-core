'use strict';

// Patch the Claude Desktop ASAR in-process for the in-app importer, so
// importing does not need a Homebrew Python installation.
const crypto = require('node:crypto');
const { patchCodeManagerSource } = require('./claude-code-platform-patch.cjs');

const BUILD_DIR = '.vite/build/';
const CHUNK_MARKER = Buffer.from('getHostPlatform(){');

function parseHeader(archive) {
  if (archive.length < 16) throw new Error('truncated vendor ASAR');
  const marker = archive.readUInt32LE(0);
  const headerSize = archive.readUInt32LE(4);
  const pickleSize = archive.readUInt32LE(8);
  const jsonSize = archive.readUInt32LE(12);
  if (marker !== 4 || headerSize !== pickleSize + 4 || pickleSize < jsonSize + 4) {
    throw new Error('unexpected vendor ASAR header');
  }
  const padding = pickleSize - jsonSize - 4;
  if (padding) {
    const expected = ((4 - ((jsonSize + 5) % 4)) % 4) + 1;
    if (padding !== expected) throw new Error('unexpected vendor ASAR header padding');
    const tail = archive.subarray(16 + jsonSize, 16 + jsonSize + padding);
    if (!tail.every((byte) => byte === 0)) throw new Error('unexpected vendor ASAR header padding');
  }
  const headerBytes = archive.subarray(16, 16 + jsonSize);
  return { headerSize, jsonSize, root: JSON.parse(headerBytes.toString('utf8')) };
}

function findTargetChunk(archive, root, headerSize) {
  const build = root?.files?.['.vite']?.files?.build?.files;
  if (!build) throw new Error('vendor ASAR has no build directory');
  const found = [];
  for (const [name, node] of Object.entries(build)) {
    if (!(name.startsWith('index.chunk-') && name.endsWith('.js')) || !node || typeof node.offset !== 'string') continue;
    const start = 8 + headerSize + Number(node.offset);
    const size = Number(node.size);
    if (!Number.isSafeInteger(start) || !Number.isSafeInteger(size) || start < 0 || size < 0) continue;
    if (archive.indexOf(CHUNK_MARKER, start) !== -1 && archive.indexOf(CHUNK_MARKER, start) < start + size) {
      found.push(BUILD_DIR + name);
    }
  }
  if (found.length !== 1) throw new Error(`expected one Code manager chunk, found ${found.length}`);
  return found[0];
}

function readAppPackage(archive, version) {
  const { headerSize, root } = parseHeader(archive);
  const entry = root?.files?.['package.json'];
  if (!entry || typeof entry.offset !== 'string' || !Number.isSafeInteger(entry.size)) {
    throw new Error('invalid Claude ASAR index');
  }
  const start = 8 + headerSize + Number(entry.offset);
  const size = Number(entry.size);
  if (start < 0 || size < 0 || start + size > archive.length) throw new Error('truncated Claude package.json');
  const data = JSON.parse(archive.subarray(start, start + size).toString('utf8'));
  if (data.version !== version || data.main !== '.vite/build/launcher.js') {
    throw new Error('unexpected Claude version or entry');
  }
  return data;
}

function patchVendorAsar(archive) {
  const { headerSize, root } = parseHeader(archive);
  const targetChunk = findTargetChunk(archive, root, headerSize);
  let target = root;
  for (const part of targetChunk.split('/')) target = target.files[part];
  const size = Number(target.size);
  const start = 8 + headerSize + Number(target.offset);
  if (!Number.isSafeInteger(size) || !Number.isSafeInteger(start) || start < 0 || start + size > archive.length) {
    throw new Error('truncated Code manager chunk');
  }
  const original = archive.subarray(start, start + size);
  const patched = Buffer.from(patchCodeManagerSource(original.toString('utf8')), 'utf8');
  const oldIntegrity = target.integrity;
  if (!oldIntegrity || oldIntegrity.algorithm !== 'SHA256') {
    throw new Error('Code manager chunk has no supported ASAR integrity metadata');
  }
  const blockSize = Number(oldIntegrity.blockSize);
  if (!Number.isSafeInteger(blockSize) || blockSize <= 0) throw new Error('invalid ASAR integrity block size');
  const blocks = [];
  for (let offset = 0; offset < patched.length; offset += blockSize) {
    blocks.push(crypto.createHash('sha256').update(patched.subarray(offset, offset + blockSize)).digest('hex'));
  }
  target.integrity = {
    ...oldIntegrity,
    hash: crypto.createHash('sha256').update(patched).digest('hex'),
    blocks,
  };

  const payload = [];
  let nextOffset = 0;
  let targetSeen = false;
  const pack = (node, prefix) => {
    if (node.files) {
      for (const [name, child] of Object.entries(node.files)) {
        pack(child, prefix ? `${prefix}/${name}` : name);
      }
      return;
    }
    if ('link' in node || node.unpacked || typeof node.offset !== 'string') return;
    const dataSize = Number(node.size);
    const oldStart = 8 + headerSize + Number(node.offset);
    if (!Number.isSafeInteger(dataSize) || !Number.isSafeInteger(oldStart) || oldStart < 0 || oldStart + dataSize > archive.length) {
      throw new Error(`truncated ASAR member: ${prefix}`);
    }
    let data = archive.subarray(oldStart, oldStart + dataSize);
    if (prefix === targetChunk) {
      data = patched;
      targetSeen = true;
    }
    node.offset = String(nextOffset);
    node.size = data.length;
    nextOffset += data.length;
    payload.push(data);
  };
  pack(root, '');
  if (!targetSeen) throw new Error('target Code manager chunk was not packed');

  const newHeader = Buffer.from(JSON.stringify(root), 'utf8');
  const padding = (-(newHeader.length + 5) % 4 + 4) % 4;
  const tail = Buffer.concat([newHeader, Buffer.from([0]), Buffer.alloc(padding)]);
  const headerPickleSize = 4 + tail.length;
  const prefix = Buffer.alloc(16);
  prefix.writeUInt32LE(4, 0);
  prefix.writeUInt32LE(headerPickleSize + 4, 4);
  prefix.writeUInt32LE(headerPickleSize, 8);
  prefix.writeUInt32LE(newHeader.length, 12);
  return Buffer.concat([prefix, tail, ...payload]);
}

module.exports = { patchVendorAsar, readAppPackage };
