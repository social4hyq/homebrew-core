'use strict';

const isZh = /^zh\b/i.test(navigator.language || '');
const T = isZh ? {
  appTag: '安装引导',
  disclaimer: '独立第三方兼容工具，不是 Antigravity 官方产品，未获得 Google 赞助或背书。',
  stepTitle: '导入桌面组件（Linux ARM64）',
  pending: '待导入',
  running: '导入中',
  downloading: '下载中',
  done: '已就绪',
  failed: '导入失败',
  choose: '选择安装包',
  download: '官方下载',
  restart: '重启应用',
  restarting: '正在重启...',
  readyTitle: '全部导入完成，请重启应用',
  readyDesc: '桌面组件已准备就绪，点击右侧按钮重新打开 Antigravity。',
  importedMsg: '桌面组件导入完成。',
  alreadyImportedMsg: '桌面组件已导入。',
  downloadedMsg: (p) => `已下载到：${p}，请点击“选择安装包”进行导入。`,
  working: '正在处理...',
  importDoneStage: '导入完成',
} : {
  appTag: 'Setup Guide',
  disclaimer: 'Independent third-party compatibility tool. Not an official Antigravity product, nor sponsored or endorsed by Google.',
  stepTitle: 'Import Desktop Component (Linux ARM64)',
  pending: 'Pending',
  running: 'Importing',
  downloading: 'Downloading',
  done: 'Ready',
  failed: 'Failed',
  choose: 'Select Package',
  download: 'Official Download',
  restart: 'Restart App',
  restarting: 'Restarting...',
  readyTitle: 'All components imported. Please restart',
  readyDesc: 'The desktop component is ready. Click Restart App to launch Antigravity.',
  importedMsg: 'Desktop component imported successfully.',
  alreadyImportedMsg: 'Desktop component is already imported.',
  downloadedMsg: (p) => `Saved to ${p}. Click "Select Package" to import it.`,
  working: 'Processing...',
  importDoneStage: 'Import complete',
};

const choose = document.querySelector('#choose');
const download = document.querySelector('#download');
const restart = document.querySelector('#restart');
const readyBanner = document.querySelector('#ready-banner');
const progressBox = document.querySelector('#progress-box');
const bar = document.querySelector('#bar');
const stage = document.querySelector('#stage');
const pctEl = document.querySelector('#pct');
const status = document.querySelector('#status');
const desktopBadge = document.querySelector('#desktop-badge');
const api = window.vendorImport;

function applyI18n(version = '') {
  document.documentElement.lang = isZh ? 'zh-CN' : 'en';
  document.querySelector('#app-tag').textContent = T.appTag;
  document.querySelector('#disclaimer').textContent = T.disclaimer;
  document.querySelector('#step-title').textContent = T.stepTitle;
  choose.textContent = T.choose;
  download.textContent = T.download;
  restart.textContent = T.restart;
  document.querySelector('#ready-title').textContent = T.readyTitle;
  document.querySelector('#ready-desc').textContent = T.readyDesc;
  if (!isZh) {
    const stepDesc = document.querySelector('#step-desc');
    stepDesc.innerHTML = 'Click "Official Download" to save the versioned package <strong id="version"></strong> (<code>Antigravity-<span id="version-file"></span>-linux-arm64.tar.gz</code>), then click "Select Package" to verify and adapt it locally.';
  }
  if (version) {
    document.querySelector('#version').textContent = version;
    const vf = document.querySelector('#version-file');
    if (vf) vf.textContent = version;
  }
  if (desktopBadge.dataset.state === 'pending') desktopBadge.textContent = T.pending;
}

applyI18n();

function setBadge(state, text) {
  desktopBadge.dataset.state = state;
  desktopBadge.textContent = text;
}

function setOutput(text, tone = '') {
  status.textContent = text;
  if (tone) status.dataset.tone = tone;
  else delete status.dataset.tone;
}

function markReady() {
  setBadge('done', T.done);
  choose.hidden = true;
  download.hidden = true;
  readyBanner.hidden = false;
  restart.hidden = false;
}

api.onProgress(({ pct, stage: label }) => {
  progressBox.hidden = false;
  bar.hidden = false;
  stage.hidden = false;
  const val = pct === null || pct === undefined ? bar.value : Math.max(0, Math.min(100, Math.round(pct)));
  bar.value = val;
  pctEl.textContent = `${val}%`;
  stage.textContent = label || T.working;
  setBadge('running', T.running);
});

api.status().then(({ result }) => {
  if (result && result.version) applyI18n(result.version);
  if (result && (result.imported || result.desktopImported)) {
    markReady();
    setOutput(T.alreadyImportedMsg, 'done');
  }
});

download.onclick = async () => {
  download.disabled = true;
  choose.disabled = true;
  setOutput('');
  try {
    const { result, error } = await api.download();
    if (error) {
      setOutput(error, 'error');
      setBadge('error', T.failed);
    } else if (result && result.savedPath) {
      setBadge('pending', T.pending);
      setOutput(T.downloadedMsg(result.savedPath), 'done');
    }
  } finally {
    download.disabled = false;
    choose.disabled = false;
  }
};

restart.onclick = () => {
  restart.disabled = true;
  restart.textContent = T.restarting;
  api.restart();
};

choose.onclick = async () => {
  choose.disabled = true;
  download.disabled = true;
  readyBanner.hidden = true;
  restart.hidden = true;
  setOutput('');
  try {
    const { result, error } = await api.import();
    if (error) {
      setOutput(error, 'error');
      setBadge('error', T.failed);
      progressBox.hidden = true;
      bar.hidden = true;
      stage.hidden = true;
    } else if (result) {
      progressBox.hidden = false;
      bar.hidden = false;
      stage.hidden = false;
      bar.value = 100;
      pctEl.textContent = '100%';
      stage.textContent = T.importDoneStage;
      setOutput(T.importedMsg, 'done');
      markReady();
    }
  } finally {
    choose.disabled = false;
    download.disabled = false;
  }
};
