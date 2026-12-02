'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
const { parsePairingUrl } = require('../app/pairing.cjs');

test('accepts the loopback pairing URL printed by t3 serve', () => {
  assert.equal(
    parsePairingUrl('http://127.0.0.1:3773/pair#token=local-token'),
    'http://127.0.0.1:3773/pair#token=local-token',
  );
});

test('accepts localhost and IPv6 loopback URLs', () => {
  assert.equal(parsePairingUrl('http://localhost:3773/pair#token=abc'),
    'http://localhost:3773/pair#token=abc');
  assert.equal(parsePairingUrl('http://[::1]:3773/pair#token=abc'),
    'http://[::1]:3773/pair#token=abc');
});

test('rejects remote hosts, TLS, and credentials', () => {
  assert.equal(parsePairingUrl('http://192.168.1.10:3773/pair#token=abc'), null);
  assert.equal(parsePairingUrl('https://127.0.0.1:3773/pair#token=abc'), null);
  assert.equal(parsePairingUrl('http://user:pass@127.0.0.1:3773/pair#token=abc'), null);
});

test('rejects malformed pairing routes and tokens', () => {
  assert.equal(parsePairingUrl('http://127.0.0.1:3773/#token=abc'), null);
  assert.equal(parsePairingUrl('http://127.0.0.1:3773/pair?token=abc'), null);
  assert.equal(parsePairingUrl('http://127.0.0.1:3773/pair#state=abc'), null);
  assert.equal(parsePairingUrl('http://127.0.0.1:3773/pair#token=abc&extra=1'), null);
  assert.equal(parsePairingUrl('http://127.0.0.1/pair#token=abc'), null);
});
