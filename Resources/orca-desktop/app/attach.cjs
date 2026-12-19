'use strict';
// Pairing identity and bounded runtime log inspection.
const fs = require('node:fs');
const path = require('node:path');

// localStorage key of the web client's saved server (web-runtime-environment).
const SAVED_SERVER_KEY = 'orca.web.runtimeEnvironment.v1';

const TAIL_BYTES = 128 * 1024;

function readRange(file, position, length) {
  let fd;
  try {
    fd = fs.openSync(file, 'r');
    const buffer = Buffer.alloc(length);
    const read = fs.readSync(fd, buffer, 0, length, position);
    return buffer.toString('utf8', 0, read);
  } catch {
    return null;
  } finally {
    if (fd !== undefined) {
      try { fs.closeSync(fd); } catch {}
    }
  }
}

function readTail(file, bytes = TAIL_BYTES) {
  let size;
  try {
    size = fs.statSync(file).size;
  } catch {
    return null;
  }
  const start = Math.max(0, size - bytes);
  return readRange(file, start, size - start);
}

// Timestamp of the last "client connected" line the runtime logged, or null.
// Log lines start with an ISO timestamp, so the values compare as strings.
function lastClientConnectedAt(text) {
  if (typeof text !== 'string') return null;
  let last = null;
  const pattern = /^(\d{4}-\d{2}-\d{2}T[0-9:.]+Z) \[runtime-rpc\] client connected/gm;
  for (let match = pattern.exec(text); match; match = pattern.exec(text)) last = match[1];
  return last;
}

// The pairing payload of a web client link: the fragment (or query) carries
// `pairing=orca://pair?code=<base64url JSON>`, or the code itself.
function pairingPayload(link) {
  let url;
  try {
    url = new URL(link);
  } catch {
    return null;
  }
  const params = new URLSearchParams(url.hash.replace(/^#/, '') || url.search);
  let raw = null;
  for (const key of ['pairing', 'pair', 'code', 'token']) {
    const value = params.get(key);
    if (value && value.trim()) { raw = value.trim(); break; }
  }
  if (!raw) return null;
  try {
    if (raw.toLowerCase().startsWith('orca://')) raw = new URL(raw).searchParams.get('code') || '';
    const json = JSON.parse(Buffer.from(raw.replace(/-/g, '+').replace(/_/g, '/'), 'base64').toString('utf8'));
    return json && typeof json === 'object' ? json : null;
  } catch {
    return null;
  }
}

// Which orca host a link is for: the installation id the runtime keeps in its data
// root (the web client's own "same host" test also goes by the host's keys), else
// its public key, else null when the link cannot be read.
function hostIdOf(link) {
  const payload = pairingPayload(link);
  if (!payload) return null;
  const installation = payload.hostDescriptor && payload.hostDescriptor.installationId;
  if (typeof installation === 'string' && installation) return 'installation:' + installation;
  if (typeof payload.publicKeyB64 === 'string' && payload.publicKeyB64) return 'key:' + payload.publicKeyB64;
  return null;
}

// True when opening `url` would make the web client ask to replace its saved
// server: the url carries a pairing link and the saved server belongs to another
// host (or to one this shell never recorded). Clearing the saved server first
// makes the client save the link's server and connect without asking.
function needsFreshSavedServer({ url, state }) {
  if (!pairingPayload(url)) return false;
  const known = state && state.pairedHostId;
  return !known || known !== hostIdOf(url);
}

function readState(file) {
  try {
    const state = JSON.parse(fs.readFileSync(file, 'utf8'));
    const pick = (value) => (typeof value === 'string' && value.length > 0 ? value : null);
    return {
      pairedHostId: pick(state && state.pairedHostId),
    };
  } catch {
    return { pairedHostId: null };
  }
}

function writeState(file, state) {
  try {
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, JSON.stringify(state) + '\n');
    return true;
  } catch {
    return false;
  }
}

module.exports = {
  SAVED_SERVER_KEY,
  TAIL_BYTES,
  hostIdOf,
  lastClientConnectedAt,
  needsFreshSavedServer,
  readState,
  readTail,
  writeState,
};
