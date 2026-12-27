'use strict';

const { spawnSync } = require('node:child_process');
const net = require('node:net');
const { setTimeout: delay } = require('node:timers/promises');

async function readSystemProxy(systemPreferences) {
  const controller = new AbortController();
  const deadline = setTimeout(() => controller.abort(), 2500);
  try {
    while (!controller.signal.aborted) {
      try {
        const pending = systemPreferences.callArkTSFunction('EtsBridge.ReadAntigravityProxy', 'string', []);
        const result = await Promise.race([pending, delay(150, undefined, { signal: controller.signal })]);
        if (result?.value) return JSON.parse(result.value);
      } catch {
        // The ArkTS bridge may not be bound yet.
      }
      if (!controller.signal.aborted) await delay(75, undefined, { signal: controller.signal });
    }
  } catch (error) {
    if (error.name !== 'AbortError') throw error;
  } finally {
    clearTimeout(deadline);
  }
  return null;
}

function proxyEnvironment(proxy) {
  const exclusions = ['localhost', '127.0.0.1', '::1'];
  let url;
  if (typeof proxy === 'string') {
    url = URL.parse(proxy);
  } else if (proxy && typeof proxy.host === 'string' && proxy.host &&
             Number.isInteger(proxy.port) && proxy.port > 0 && proxy.port <= 65535) {
    const bypass = Array.isArray(proxy.exclusionList) ? proxy.exclusionList : [];
    if (bypass.length === 1 && bypass[0] === '*') return {};
    exclusions.push(...bypass.filter(item => typeof item === 'string' && item && item !== '*'));
    const host = proxy.host.includes(':') && !proxy.host.startsWith('[') ? `[${proxy.host}]` : proxy.host;
    url = URL.parse(`http://${host}:${proxy.port}`);
    if (url && !url.username && !url.password && proxy.username && proxy.password) {
      url.username = proxy.username;
      url.password = proxy.password;
    }
  }
  if (!url || !['http:', 'https:'].includes(url.protocol) || url.pathname !== '/' || url.search || url.hash) return {};
  const address = url.href.slice(0, -1);
  const noProxy = [...new Set(exclusions)].join(',');
  return { HTTP_PROXY: address, HTTPS_PROXY: address, http_proxy: address, https_proxy: address,
    NO_PROXY: noProxy, no_proxy: noProxy };
}


function localProxyReachable(port, timeoutMs = 400) {
  return new Promise((resolve) => {
    const socket = net.createConnection({ host: '127.0.0.1', port });
    const finish = (ok) => { socket.destroy(); resolve(ok); };
    socket.setTimeout(timeoutMs, () => finish(false));
    socket.once('connect', () => finish(true));
    socket.once('error', () => finish(false));
  });
}

async function resolveProxyEnvironment({ env = {}, systemProxy = null, probeLocal = localProxyReachable } = {}) {
  const fromSystem = proxyEnvironment(systemProxy);
  if (Object.keys(fromSystem).length) return fromSystem;
  const envProxy = env.HTTPS_PROXY || env.https_proxy || env.HTTP_PROXY || env.http_proxy;
  if (envProxy) {
    const fromEnv = proxyEnvironment(envProxy);
    if (Object.keys(fromEnv).length) return fromEnv;
  }
  try {
    if (await probeLocal(7890)) return proxyEnvironment('http://127.0.0.1:7890');
  } catch (_) { /* ignore local probe errors */ }
  return {};
}


function localProxyReachableSync(port) {
  try {
    const result = spawnSync('/usr/bin/curl', [
      '--noproxy', '*', '-s', '-o', '/dev/null', '--connect-timeout', '1', '--max-time', '1',
      `http://127.0.0.1:${port}/`,
    ], { timeout: 1500, stdio: 'ignore' });
    return result.status === 0;
  } catch (_) {
    return false;
  }
}

function resolveProxyEnvironmentSync({ env = {}, probeLocalSync = localProxyReachableSync } = {}) {
  const envProxy = env.HTTPS_PROXY || env.https_proxy || env.HTTP_PROXY || env.http_proxy;
  if (envProxy) {
    const fromEnv = proxyEnvironment(envProxy);
    if (Object.keys(fromEnv).length) return fromEnv;
  }
  try {
    if (probeLocalSync(7890)) return proxyEnvironment('http://127.0.0.1:7890');
  } catch (_) { /* ignore local probe errors */ }
  return {};
}

module.exports = { readSystemProxy, proxyEnvironment, resolveProxyEnvironment, resolveProxyEnvironmentSync, localProxyReachable };
