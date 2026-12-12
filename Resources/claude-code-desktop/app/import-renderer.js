'use strict';

const isZh = /^zh\b/i.test(navigator.language || '');
const T = isZh ? {
  appTag: '安装引导',
  disclaimer: '独立第三方兼容工具，不是 Claude Desktop 官方产品，未获得 Anthropic 赞助或背书。',
  desktopTitle: '1. 导入桌面组件',
  cliTitle: '2. 导入 Claude Code CLI（Linux ARM64）',
  pending: '待导入',
  running: '导入中',
  done: '已就绪',
  failed: '导入失败',
  choose: '选择安装包',
  chooseCli: '选择 CLI 文件',
  download: '官方下载',
  retry: '退出并重试',
  restart: '重启应用',
  restarting: '正在重启...',
  readyTitle: '全部导入完成，请重启应用',
  readyDesc: '桌面组件与 Claude Code CLI 已准备就绪，点击右侧按钮重新打开 Claude。',
  desktopAlready: '桌面组件已导入。',
  desktopDone: '桌面组件导入完成。',
  cliAlready: 'Linux ARM64 CLI 已就绪。',
  cliDone: 'CLI 导入完成。',
  working: '正在导入...',
  importDoneStage: '导入完成',
  cliDoneStage: 'CLI 导入完成',
} : {
  appTag: 'Setup Guide',
  disclaimer: 'Independent third-party compatibility tool. Not an official Claude Desktop product, nor sponsored or endorsed by Anthropic.',
  desktopTitle: '1. Import Desktop Component',
  cliTitle: '2. Import Claude Code CLI (Linux ARM64)',
  pending: 'Pending',
  running: 'Importing',
  done: 'Ready',
  failed: 'Failed',
  choose: 'Select Package',
  chooseCli: 'Select CLI File',
  download: 'Official Download',
  retry: 'Quit and Retry',
  restart: 'Restart App',
  restarting: 'Restarting...',
  readyTitle: 'All components imported. Please restart',
  readyDesc: 'Desktop component and Claude Code CLI are ready. Click Restart App to launch Claude.',
  desktopAlready: 'Desktop component is already imported.',
  desktopDone: 'Desktop component imported successfully.',
  cliAlready: 'Linux ARM64 CLI is ready.',
  cliDone: 'CLI imported successfully.',
  working: 'Importing...',
  importDoneStage: 'Import complete',
  cliDoneStage: 'CLI import complete',
};

const choose = document.querySelector('#choose');
const download = document.querySelector('#download');
const chooseCli = document.querySelector('#choose-cli');
const downloadCli = document.querySelector('#download-cli');
const retry = document.querySelector('#retry');
const restart = document.querySelector('#restart');
const readyBanner = document.querySelector('#ready-banner');

const progressBox = document.querySelector('#progress-box');
const bar = document.querySelector('#bar');
const stage = document.querySelector('#stage');
const pctEl = document.querySelector('#pct');
const status = document.querySelector('#status');
const desktopBadge = document.querySelector('#desktop-badge');

const cliProgressBox = document.querySelector('#cli-progress-box');
const cliBar = document.querySelector('#cli-bar');
const cliStage = document.querySelector('#cli-stage');
const cliPctEl = document.querySelector('#cli-pct');
const cliStatus = document.querySelector('#cli-status');
const cliBadge = document.querySelector('#cli-badge');

const api = window.vendorImport;

let desktopReady = false;
let cliReady = false;

function applyI18n(version = '') {
  document.documentElement.lang = isZh ? 'zh-CN' : 'en';
  document.querySelector('#app-tag').textContent = T.appTag;
  document.querySelector('#disclaimer').textContent = T.disclaimer;
  document.querySelector('#desktop-title').textContent = T.desktopTitle;
  document.querySelector('#cli-title').textContent = T.cliTitle;
  choose.textContent = T.choose;
  download.textContent = T.download;
  chooseCli.textContent = T.chooseCli;
  downloadCli.textContent = T.download;
  retry.textContent = T.retry;
  restart.textContent = T.restart;
  document.querySelector('#ready-title').textContent = T.readyTitle;
  document.querySelector('#ready-desc').textContent = T.readyDesc;
  if (!isZh) {
    document.querySelector('#desktop-desc').innerHTML = 'Select the official Linux ARM64 package <strong id="version"></strong>. Hybrora CC verifies and adapts it locally without redistributing the installer.';
    document.querySelector('#cli-desc').innerHTML = 'Click "Official Download" to fetch the official npm tarball <code>@anthropic-ai/claude-code-linux-arm64-musl</code> (<code>.tgz</code>), then select it to sign and adapt it locally.';
  }
  if (version) document.querySelector('#version').textContent = version;
  if (desktopBadge.dataset.state === 'pending') desktopBadge.textContent = T.pending;
  if (cliBadge.dataset.state === 'pending') cliBadge.textContent = T.pending;
}

applyI18n();

function setBadge(el, state, text) {
  el.dataset.state = state;
  el.textContent = text;
}

function setOutput(el, text, tone = '') {
  el.textContent = text;
  if (tone) el.dataset.tone = tone;
  else delete el.dataset.tone;
}

function syncReadyState() {
  const allReady = desktopReady && cliReady;
  choose.hidden = desktopReady;
  download.hidden = desktopReady;
  chooseCli.hidden = cliReady;
  downloadCli.hidden = cliReady;
  readyBanner.hidden = !allReady;
  restart.hidden = !allReady;
  if (desktopReady) {
    setBadge(desktopBadge, 'done', T.done);
    if (!status.textContent) setOutput(status, T.desktopAlready, 'done');
  }
  if (cliReady) {
    setBadge(cliBadge, 'done', T.done);
    if (!cliStatus.textContent) setOutput(cliStatus, T.cliAlready, 'done');
  }
}

api.onProgress(({ pct, stage: label }) => {
  progressBox.hidden = false;
  bar.hidden = false;
  stage.hidden = false;
  const val = pct === null || pct === undefined ? bar.value : Math.max(0, Math.min(100, Math.round(pct)));
  bar.value = val;
  pctEl.textContent = `${val}%`;
  stage.textContent = label || T.working;
  setBadge(desktopBadge, 'running', T.running);
});

api.onCliProgress(({ pct, stage: label }) => {
  cliProgressBox.hidden = false;
  cliBar.hidden = false;
  cliStage.hidden = false;
  const val = pct === null || pct === undefined ? cliBar.value : Math.max(0, Math.min(100, Math.round(pct)));
  cliBar.value = val;
  cliPctEl.textContent = `${val}%`;
  cliStage.textContent = label || T.working;
  setBadge(cliBadge, 'running', T.running);
});

api.status().then(({ result }) => {
  applyI18n(result.version);
  desktopReady = Boolean(result.desktopImported);
  cliReady = Boolean(result.cliImported);
  retry.hidden = !result.retry;
  syncReadyState();
});

download.onclick = async () => {
  const { error } = await api.download();
  if (error) setOutput(status, error, 'error');
};

downloadCli.onclick = async () => {
  const { error } = await api.downloadCli();
  if (error) setOutput(cliStatus, error, 'error');
};

retry.onclick = () => api.retry();

restart.onclick = () => {
  restart.disabled = true;
  restart.textContent = T.restarting;
  api.restart();
};

choose.onclick = async () => {
  choose.disabled = true;
  chooseCli.disabled = true;
  retry.disabled = true;
  setOutput(status, '');
  try {
    const { result, error } = await api.import();
    if (error) {
      setOutput(status, error, 'error');
      setBadge(desktopBadge, 'error', T.failed);
      progressBox.hidden = true;
      bar.hidden = true;
      stage.hidden = true;
    } else if (result) {
      desktopReady = Boolean(result.desktopImported);
      progressBox.hidden = false;
      bar.hidden = false;
      stage.hidden = false;
      bar.value = 100;
      pctEl.textContent = '100%';
      stage.textContent = T.importDoneStage;
      setOutput(status, T.desktopDone, 'done');
      syncReadyState();
    }
  } finally {
    choose.disabled = false;
    chooseCli.disabled = false;
    retry.disabled = false;
  }
};

chooseCli.onclick = async () => {
  choose.disabled = true;
  chooseCli.disabled = true;
  retry.disabled = true;
  setOutput(cliStatus, '');
  try {
    const { result, error } = await api.importCli();
    if (error) {
      setOutput(cliStatus, error, 'error');
      setBadge(cliBadge, 'error', T.failed);
      cliProgressBox.hidden = true;
      cliBar.hidden = true;
      cliStage.hidden = true;
    } else if (result) {
      cliReady = Boolean(result.cliImported);
      cliProgressBox.hidden = false;
      cliBar.hidden = false;
      cliStage.hidden = false;
      cliBar.value = 100;
      cliPctEl.textContent = '100%';
      cliStage.textContent = T.cliDoneStage;
      setOutput(cliStatus, T.cliDone, 'done');
      syncReadyState();
    }
  } finally {
    choose.disabled = false;
    chooseCli.disabled = false;
    retry.disabled = false;
  }
};
