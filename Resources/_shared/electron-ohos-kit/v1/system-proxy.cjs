'use strict';

const fs = require('node:fs');

const snapshotPath = '/data/storage/el2/base/haps/electron/files/electron-system-proxy.json';
const proxyKeys = ['HTTP_PROXY', 'http_proxy', 'HTTPS_PROXY', 'https_proxy'];

function readSystemProxy() {
  try {
    const proxy = JSON.parse(fs.readFileSync(snapshotPath, 'utf8'));
    if (proxy.host === '' && proxy.port === 0) return { url: '', exclusions: [] };
    if (!proxy.host || !Number.isInteger(proxy.port) || proxy.port < 1 || proxy.port > 65535) return null;
    const host = proxy.host.includes(':') && !proxy.host.startsWith('[') ? `[${proxy.host}]` : proxy.host;
    const url = new URL(`http://${host}:${proxy.port}`);
    if (url.host !== `${host}:${proxy.port}` && url.host !== host) return null;
    if (url.pathname !== '/' || url.search || url.hash || url.username || url.password) return null;
    url.username = proxy.username || '';
    url.password = proxy.password || '';
    return { url: url.href, exclusions: Array.isArray(proxy.exclusionList) ? proxy.exclusionList : [] };
  } catch {
    return null;
  }
}

function applySystemProxy(env, fallbackUrl = '') {
  if (proxyKeys.some((key) => env[key])) return env;
  const snapshot = readSystemProxy();
  const url = snapshot?.url ?? fallbackUrl;
  if (!url) return env;
  const result = { ...env };
  for (const key of proxyKeys) result[key] = url;
  const noProxy = env.NO_PROXY || env.no_proxy;
  result.NO_PROXY = result.no_proxy = [...new Set([
    'localhost', '127.0.0.1', '::1', ...(snapshot?.exclusions || []), ...(noProxy || '').split(',').filter(Boolean),
  ])].join(',');
  return result;
}

module.exports = { applySystemProxy };
