'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');

const cloud = require('../app/cloud-auth.cjs');
const client = require('../app/cloud-auth-client.cjs');
const chrome = require('../app/window-chrome.cjs');

test('preload and main share cloud IPC channel names', () => {
  assert.equal(chrome.CLOUD_IPC_CHANNEL, cloud.CLOUD_IPC_CHANNEL);
  assert.equal(chrome.CLOUD_EVENT_CHANNEL, cloud.CLOUD_EVENT_CHANNEL);
});

test('mapServerAuthToProfileAuth maps account states to web profile auth states', () => {
  const signedIn = cloud.mapServerAuthToProfileAuth({
    state: 'signed-in', userId: 'u1', email: 'a@example.com', displayName: 'Alex',
    orgId: 'org1', orgName: 'Team', organizations: [{ orgId: 'org1', name: 'Team' }],
    storage: { kind: 'host-key', warning: 'w' },
  }, 'local-default', null);
  assert.equal(signedIn.configured, true);
  assert.equal(signedIn.state, 'connected');
  assert.equal(signedIn.persistence, 'encrypted');
  assert.equal(signedIn.cloud.userId, 'u1');
  assert.equal(signedIn.cloud.activeOrgId, 'org1');
  assert.equal(signedIn.organizations.length, 1);

  const signedOut = cloud.mapServerAuthToProfileAuth({ state: 'signed-out', storage: { kind: 'host-key', warning: 'w' } }, 'local-default', signedIn);
  assert.equal(signedOut.configured, true);
  assert.equal(signedOut.state, 'local');
  assert.equal(signedOut.cloud, undefined);

  const unconfigured = cloud.mapServerAuthToProfileAuth({ state: 'unconfigured', storage: { kind: 'refused', reason: 'x' } }, 'local-default', null);
  assert.equal(unconfigured.configured, false);
  assert.equal(unconfigured.state, 'unconfigured');

  const reconnect = cloud.mapServerAuthToProfileAuth({ state: 'reconnect-required', reason: 'revoked' }, 'local-default', null);
  assert.equal(reconnect.state, 'reconnect-required');
  assert.equal(reconnect.credentialError, 'revoked');
});

test('relay status line collector parses split lines, ANSI and dedupes via service', async () => {
  const events = [];
  const service = cloud.createCloudAuthService({
    callRpc: async () => ({}), openExternal: async () => {}, emit: (e) => events.push(e),
  });
  const collect = cloud.createRelayStatusLineCollector((status) => service.setRelayStatus(status));
  collect('[orcad] starting\n[orcad] rel');
  collect('ay registered\n');
  collect('\u001b[32m[orcad] relay connecting\u001b[0m\n');
  assert.deepEqual(await service.handle('getRelayStatus', null), events[1].detail);
  assert.deepEqual(events.map((e) => e.detail.status), ['registered', 'connecting']);
  assert.equal((await service.handle('getRelayStatus', null)).status, 'connecting');
});

test('connectCurrent runs approve-in-browser flow, opens link once and returns connected auth', async () => {
  const opened = [];
  const events = [];
  let waitCalls = 0;
  const service = cloud.createCloudAuthService({
    openExternal: async (url) => { opened.push(url); },
    emit: (e) => events.push(e),
    callRpc: async (method, params) => {
      if (method === 'orcaAccount.status') {
        return waitCalls >= 2
          ? { state: 'signed-in', userId: 'u2', email: 'me@example.com', orgId: 'o1', storage: { kind: 'host-key', warning: 'w' } }
          : { state: 'signed-out', storage: { kind: 'host-key', warning: 'w' } };
      }
      if (method === 'orcaAccount.signIn.start') {
        assert.deepEqual(params, { switchAccount: false, approveInBrowser: true });
        return { flowId: 'flow1', phase: 'starting', revision: 1 };
      }
      if (method === 'orcaAccount.signIn.wait') {
        assert.equal(params.flowId, 'flow1');
        waitCalls += 1;
        if (waitCalls === 1) {
          return {
            flowId: 'flow1', phase: 'waiting', revision: 2,
            prompt: { kind: 'approve-in-browser', verificationUrl: 'https://login.onorca.dev/approve/abc', userCode: 'CODE-1' },
          };
        }
        return {
          flowId: 'flow1', phase: 'signedIn', revision: 3,
          account: { state: 'signed-in', userId: 'u2', email: 'me@example.com' },
        };
      }
      throw new Error('unexpected rpc ' + method);
    },
  });

  const result = await service.handle('connectCurrent', null);
  assert.equal(result.status, 'connected');
  assert.equal(result.auth.state, 'connected');
  assert.equal(result.profiles[0].kind, 'cloud-linked');
  assert.deepEqual(opened, ['https://login.onorca.dev/approve/abc']);
  assert.equal(await service.handle('signInProgress', null), null);
  const progressStates = events.filter((e) => e.kind === 'progress').map((e) => e.progress && e.progress.link);
  assert.deepEqual(progressStates, [null, 'https://login.onorca.dev/approve/abc', null]);
  assert.ok(events.some((e) => e.kind === 'auth'));
});

test('cancelSignIn aborts an in-flight connectCurrent and returns cancelled without error toast state', async () => {
  let resolveWait = null;
  let cancelledRpc = false;
  const service = cloud.createCloudAuthService({
    openExternal: async () => {},
    callRpc: (method) => {
      if (method === 'orcaAccount.status') return Promise.resolve({ state: 'signed-out', storage: { kind: 'host-key', warning: 'w' } });
      if (method === 'orcaAccount.signIn.start') {
        return Promise.resolve({
          flowId: 'flow-cancel', phase: 'waiting', revision: 2,
          prompt: { kind: 'approve-in-browser', verificationUrl: 'https://login.onorca.dev/a' },
        });
      }
      if (method === 'orcaAccount.signIn.wait') return new Promise((resolve) => { resolveWait = resolve; });
      if (method === 'orcaAccount.signIn.cancel') {
        cancelledRpc = true;
        resolveWait({ flowId: 'flow-cancel', phase: 'cancelled', revision: 3 });
        return Promise.resolve({ flowId: 'flow-cancel', phase: 'cancelled', revision: 3 });
      }
      throw new Error('unexpected rpc ' + method);
    },
  });

  const pending = service.handle('connectCurrent', null);
  await new Promise((resolve) => setTimeout(resolve, 20));
  assert.ok(resolveWait);
  await service.handle('cancelSignIn', null);
  const result = await pending;
  assert.equal(cancelledRpc, true);
  assert.equal(result.status, 'cancelled');
  assert.equal(await service.handle('signInProgress', null), null);
});

test('connectCurrent surfaces start failures as structured failed result and enforces method whitelist', async () => {
  const service = cloud.createCloudAuthService({
    openExternal: async () => {},
    callRpc: async (method) => {
      if (method === 'orcaAccount.status') return { state: 'signed-out' };
      if (method === 'orcaAccount.signIn.start') throw new Error("Orca can't save your sign-in on this server: unsealed");
      return {};
    },
  });
  const failed = await service.handle('connectCurrent', null);
  assert.equal(failed.status, 'failed');
  assert.match(failed.error, /can't save your sign-in/);
  assert.equal(await service.handle('signInProgress', null), null);
  await assert.rejects(service.handle('evilMethod', {}), /Unknown cloud-auth method/);

  const account = { state: 'signed-in', userId: 'u9', email: 'x@y.z', storage: { kind: 'host-key', warning: '' } };
  const orgService = cloud.createCloudAuthService({
    openExternal: async () => {},
    callRpc: async (method, params) => {
      if (method === 'orcaAccount.selectOrg') { assert.deepEqual(params, { orgId: 'org9' }); return { ...account, orgId: 'org9' }; }
      if (method === 'orcaAccount.signOut') return { state: 'signed-out' };
      if (method === 'orcaAccount.status') return { state: 'local' };
      return {};
    },
  });
  assert.equal((await orgService.handle('selectOrg', { orgId: ' org9 ' })).status, 'selected');
  await assert.rejects(orgService.handle('selectOrg', { orgId: '' }));
  const out = await orgService.handle('signOutCurrent', null);
  assert.equal(out.status, 'signed-out');
  assert.equal(out.auth.state, 'local');
});

test('installCloudAuthClient wires window.api overrides and event subscriptions idempotently', () => {
  const listeners = [];
  const calls = [];
  const bridge = {
    call: (method, args) => { calls.push([method, args]); return Promise.resolve({ method }); },
    onEvent: (cb) => { listeners.push(cb); return () => {}; },
  };
  const win = {
    api: {
      orcaProfiles: { list: () => 'orig-list', authStatus: () => 'stub' },
      mobile: { getPairingQR: () => 'orig-qr', getRelayStatus: () => 'stub-offline' },
    },
  };
  assert.equal(client.installCloudAuthClient(win, bridge), true);
  assert.equal(win.api.orcaProfiles.list(), 'orig-list');
  assert.equal(win.api.mobile.getPairingQR(), 'orig-qr');

  win.api.orcaProfiles.authStatus();
  win.api.orcaProfiles.connectCurrent();
  win.api.mobile.getRelayStatus();
  assert.deepEqual(calls, [['authStatus', null], ['connectCurrent', null], ['getRelayStatus', null]]);

  let authHits = 0, progressSeen = null, relaySeen = null;
  const unsubAuth = win.api.orcaProfiles.onAuthStatusChanged(() => { authHits += 1; });
  win.api.orcaProfiles.onSignInProgressChanged((p) => { progressSeen = p; });
  win.api.mobile.onRelayStatusChanged((d) => { relaySeen = d; });
  listeners[0]({ kind: 'auth' });
  listeners[0]({ kind: 'progress', progress: { link: 'https://login.onorca.dev/x' } });
  listeners[0]({ kind: 'relay', detail: { status: 'registered' } });
  assert.equal(authHits, 1);
  assert.deepEqual(progressSeen, { link: 'https://login.onorca.dev/x' });
  assert.deepEqual(relaySeen, { status: 'registered' });
  unsubAuth();
  listeners[0]({ kind: 'auth' });
  assert.equal(authHits, 1);

  assert.equal(client.installCloudAuthClient(win, bridge), true);
  assert.equal(listeners.length, 1);

  const sandbox = {
    window: {
      __orcaCloudAuth: bridge,
      api: { orcaProfiles: { list: () => 1 }, mobile: {} },
    },
  };
  vm.createContext(sandbox);
  assert.equal(vm.runInContext(client.cloudAuthClientSource(), sandbox), true);
  assert.equal(sandbox.window.__orcaCloudAuthClientInstalled, true);
  assert.equal(client.installCloudAuthClient({}, bridge), false);
});
