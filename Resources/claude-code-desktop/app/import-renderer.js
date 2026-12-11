'use strict';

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
    setBadge(desktopBadge, 'done', '已就绪');
    if (!status.textContent) setOutput(status, '桌面组件已导入。', 'done');
  }
  if (cliReady) {
    setBadge(cliBadge, 'done', '已就绪');
    if (!cliStatus.textContent) setOutput(cliStatus, 'Linux ARM64 CLI 已就绪。', 'done');
  }
}

api.onProgress(({ pct, stage: label }) => {
  progressBox.hidden = false;
  bar.hidden = false;
  stage.hidden = false;
  const val = pct === null || pct === undefined ? bar.value : Math.max(0, Math.min(100, Math.round(pct)));
  bar.value = val;
  pctEl.textContent = `${val}%`;
  stage.textContent = label || '正在导入...';
  setBadge(desktopBadge, 'running', '导入中');
});

api.onCliProgress(({ pct, stage: label }) => {
  cliProgressBox.hidden = false;
  cliBar.hidden = false;
  cliStage.hidden = false;
  const val = pct === null || pct === undefined ? cliBar.value : Math.max(0, Math.min(100, Math.round(pct)));
  cliBar.value = val;
  cliPctEl.textContent = `${val}%`;
  cliStage.textContent = label || '正在导入...';
  setBadge(cliBadge, 'running', '导入中');
});

api.status().then(({ result }) => {
  document.querySelector('#version').textContent = result.version;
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
  restart.textContent = '正在重启...';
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
      setBadge(desktopBadge, 'error', '导入失败');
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
      stage.textContent = '导入完成';
      setOutput(status, '桌面组件导入完成。', 'done');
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
      setBadge(cliBadge, 'error', '导入失败');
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
      cliStage.textContent = 'CLI 导入完成';
      setOutput(cliStatus, 'CLI 导入完成。', 'done');
      syncReadyState();
    }
  } finally {
    choose.disabled = false;
    chooseCli.disabled = false;
    retry.disabled = false;
  }
};
