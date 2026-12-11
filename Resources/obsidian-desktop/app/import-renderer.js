'use strict';

const choose = document.querySelector('#choose');
const download = document.querySelector('#download');
const retry = document.querySelector('#retry');
const restart = document.querySelector('#restart');
const readyBanner = document.querySelector('#ready-banner');
const progressBox = document.querySelector('#progress-box');
const bar = document.querySelector('#bar');
const stage = document.querySelector('#stage');
const pctEl = document.querySelector('#pct');
const status = document.querySelector('#status');
const desktopBadge = document.querySelector('#desktop-badge');
const api = window.vendorImport;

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
  setBadge('done', '已就绪');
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
  stage.textContent = label || '正在导入...';
  setBadge('running', '导入中');
});

api.status().then(({ result }) => {
  document.querySelector('#version').textContent = result.version;
  retry.hidden = !result.retry;
  if (result.imported || result.desktopImported) {
    markReady();
    setOutput('桌面组件已导入。', 'done');
  }
});

download.onclick = async () => {
  const { error } = await api.download();
  if (error) setOutput(error, 'error');
};

retry.onclick = () => api.retry();

restart.onclick = () => {
  restart.disabled = true;
  restart.textContent = '正在重启...';
  api.restart();
};

choose.onclick = async () => {
  choose.disabled = true;
  retry.disabled = true;
  readyBanner.hidden = true;
  restart.hidden = true;
  setOutput('');
  try {
    const { result, error } = await api.import();
    if (error) {
      setOutput(error, 'error');
      setBadge('error', '导入失败');
      progressBox.hidden = true;
      bar.hidden = true;
      stage.hidden = true;
    } else if (result) {
      progressBox.hidden = false;
      bar.hidden = false;
      stage.hidden = false;
      bar.value = 100;
      pctEl.textContent = '100%';
      stage.textContent = '导入完成';
      setOutput('桌面组件导入完成。', 'done');
      markReady();
    }
  } finally {
    choose.disabled = false;
    retry.disabled = false;
  }
};
