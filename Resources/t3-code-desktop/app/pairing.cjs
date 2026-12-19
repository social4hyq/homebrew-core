'use strict';

function parsePairingUrl(input) {
  if (typeof input !== 'string' || input.trim() === '') return null;

  let url;
  try {
    url = new URL(input.trim());
  } catch {
    return null;
  }

  const host = url.hostname.toLowerCase().replace(/^\[(.*)\]$/, '$1');
  if (url.protocol !== 'http:' || !['127.0.0.1', '::1', 'localhost'].includes(host)) return null;
  if (!url.port || url.username || url.password || url.pathname !== '/pair' || url.search) return null;

  const fragment = new URLSearchParams(url.hash.slice(1));
  if (Array.from(fragment).length !== 1 || !fragment.has('token')) return null;
  const token = fragment.get('token');
  if (!token || token.length > 512) return null;

  return url.origin + '/pair#token=' + encodeURIComponent(token);
}

const pairing = { parsePairingUrl };
if (typeof module === 'object' && module.exports) module.exports = pairing;
if (typeof globalThis === 'object') globalThis.T3CodePairing = pairing;

if (typeof document === 'object') {
  if (new URLSearchParams(window.location.search).get('mode') === 'embedded') {
    document.getElementById('title').textContent = '启动内置 T3 Code';
    document.getElementById('intro').textContent = '桌面端使用随应用打包的 T3 运行时，数据保存在应用沙箱内。';
    document.getElementById('steps').firstElementChild.textContent = '首次启动需要几秒初始化本地服务。';
  }
  const form = document.getElementById('connect-form');
  const input = document.getElementById('pairing-url');
  const message = document.getElementById('message');

  form.addEventListener('submit', (event) => {
    event.preventDefault();
    const target = parsePairingUrl(input.value);
    if (!target) {
      message.dataset.error = 'true';
      message.textContent = 'URL 无效。请粘贴 t3 serve 输出的本机 Pairing URL。';
      return;
    }

    message.dataset.error = 'false';
    message.textContent = '正在连接本机服务…';
    window.location.replace(target);
  });
}
