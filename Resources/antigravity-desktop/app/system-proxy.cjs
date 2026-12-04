'use strict';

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

module.exports = { readSystemProxy, proxyEnvironment };
