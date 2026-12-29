'use strict';
// Main-world adapter injected with webContents.executeJavaScript on shell page
// loads. Must stay self-contained (no outer references) so toString() round-trips.

function installCloudAuthClient(win, bridge) {
  if (!win || !bridge || typeof bridge.call !== 'function' || typeof bridge.onEvent !== 'function') return false;
  if (win.__orcaCloudAuthClientInstalled) return true;
  if (!win.api || !win.api.orcaProfiles || !win.api.mobile) return false;

  const authListeners = new Set();
  const progressListeners = new Set();
  const relayListeners = new Set();
  const copyOwn = (src) => {
    const out = {};
    for (const key in src) out[key] = src[key];
    return out;
  };

  const profiles = copyOwn(win.api.orcaProfiles);
  profiles.authStatus = () => bridge.call('authStatus', null);
  profiles.connectCurrent = () => bridge.call('connectCurrent', null);
  profiles.cancelSignIn = () => bridge.call('cancelSignIn', null);
  profiles.signInProgress = () => bridge.call('signInProgress', null);
  profiles.refreshAuth = () => bridge.call('refreshAuth', null);
  profiles.signOutCurrent = (args) => bridge.call('signOutCurrent', args || null);
  profiles.selectOrg = (args) => bridge.call('selectOrg', args || null);
  profiles.onAuthStatusChanged = (cb) => {
    if (typeof cb !== 'function') return () => {};
    authListeners.add(cb);
    return () => { authListeners.delete(cb); };
  };
  profiles.onSignInProgressChanged = (cb) => {
    if (typeof cb !== 'function') return () => {};
    progressListeners.add(cb);
    return () => { progressListeners.delete(cb); };
  };

  const mobile = copyOwn(win.api.mobile);
  mobile.getRelayStatus = () => bridge.call('getRelayStatus', null);
  mobile.onRelayStatusChanged = (cb) => {
    if (typeof cb !== 'function') return () => {};
    relayListeners.add(cb);
    return () => { relayListeners.delete(cb); };
  };

  bridge.onEvent((msg) => {
    if (!msg || typeof msg.kind !== 'string') return;
    const notify = (set, arg) => {
      for (const cb of Array.from(set)) {
        try { cb(arg); } catch (e) {}
      }
    };
    if (msg.kind === 'auth') notify(authListeners);
    else if (msg.kind === 'progress') notify(progressListeners, msg.progress || null);
    else if (msg.kind === 'relay') notify(relayListeners, msg.detail || { status: 'offline' });
  });

  win.api.orcaProfiles = profiles;
  win.api.mobile = mobile;
  win.__orcaCloudAuthClientInstalled = true;
  return true;
}

function cloudAuthClientSource() {
  return `(${installCloudAuthClient.toString()})(window, window.__orcaCloudAuth)`;
}

module.exports = { installCloudAuthClient, cloudAuthClientSource };
