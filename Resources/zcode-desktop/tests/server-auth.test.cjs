'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const auth = require('../app/server-auth.cjs');

function fakeFs(contents) {
  return { readFileSync(file) {
    if (!(file in contents)) throw new Error('ENOENT');
    return contents[file];
  } };
}

test('tokenFile uses an explicit override or the host HOME', () => {
  assert.equal(auth.tokenFile({ home: '/host' }, {}), path.join('/host', '.zcode', 'v2', 'desktop-token'));
  assert.equal(auth.tokenFile({ home: '/host' }, { ZCODE_DESKTOP_TOKEN_FILE: '/tmp/token' }), '/tmp/token');
});

test('readToken rejects missing and malformed tokens', () => {
  const file = '/host/.zcode/v2/desktop-token';
  const token = 'a'.repeat(64);
  assert.equal(auth.readToken(fakeFs({}), file), '');
  assert.equal(auth.readToken(fakeFs({ [file]: 'short\n' }), file), '');
  assert.equal(auth.readToken(fakeFs({ [file]: token + '\n' }), file), token);
});

test('infoHeaders and authedUrl carry a usable token', () => {
  const token = 'a'.repeat(64);
  assert.deepEqual(auth.infoHeaders(token), { Authorization: `Bearer ${token}` });
  assert.deepEqual(auth.infoHeaders(''), {});
  assert.equal(auth.authedUrl('http://127.0.0.1:1234', token), `http://127.0.0.1:1234/?token=${token}`);
  assert.equal(auth.authedUrl('http://127.0.0.1:1234', ''), 'http://127.0.0.1:1234/');
});

test('acceptServerInfo requires authRequired true', () => {
  assert.equal(auth.acceptServerInfo(200, '{"authRequired":true}'), true);
  assert.equal(auth.acceptServerInfo(200, '{"authRequired":false}'), false);
  assert.equal(auth.acceptServerInfo(200, '{}'), false);
  assert.equal(auth.acceptServerInfo(200, 'not json'), false);
  assert.equal(auth.acceptServerInfo(503, '{"authRequired":true}'), false);
});
