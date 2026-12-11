'use strict';

const choose = document.querySelector('#choose');
const chooseCli = document.querySelector('#choose-cli');
const retry = document.querySelector('#retry');
const restart = document.querySelector('#restart');
const bar = document.querySelector('#bar');
const stage = document.querySelector('#stage');
const status = document.querySelector('#status');
const cliBar = document.querySelector('#cli-bar');
const cliStage = document.querySelector('#cli-stage');
const cliStatus = document.querySelector('#cli-status');
const api = window.vendorImport;

let desktopReady = false;
let cliReady = false;

function syncReadyState() {
  choose.hidden = desktopReady;
  chooseCli.hidden = cliReady;
  restart.hidden = !(desktopReady && cliReady);
  if (desktopReady && !status.textContent) {
    status.textContent = '桌面组件已导入。';
  }
  if (cliReady && !cliStatus.textContent) {
    cliStatus.textContent = 'Linux ARM64 CLI 已就绪。';
  }
}

api.onProgress(({ pct, stage: label }) => {
  bar.hidden = false;
  stage.hidden = false;
  bar.value = pct === null ? bar.value : pct;
  stage.textContent = label;
});
api.onCliProgress(({ pct, stage: label }) => {
  cliBar.hidden = false;
  cliStage.hidden = false;
  cliBar.value = pct === null ? cliBar.value : pct;
  cliStage.textContent = label;
});
api.status().then(({ result }) => {
  document.querySelector('#version').textContent = result.version;
  desktopReady = Boolean(result.desktopImported);
  cliReady = Boolean(result.cliImported);
  retry.hidden = !result.retry;
  syncReadyState();
});
document.querySelector('#download').onclick = async () => {
  const { error } = await api.download();
  if (error) status.textContent = error;
};
document.querySelector('#download-cli').onclick = async () => {
  const { error } = await api.downloadCli();
  if (error) cliStatus.textContent = error;
};
retry.onclick = () => api.retry();
restart.onclick = () => api.restart();
choose.onclick = async () => {
  choose.disabled = true;
  chooseCli.disabled = true;
  retry.disabled = true;
  status.textContent = '';
  try {
    const { result, error } = await api.import();
    if (error) {
      status.textContent = error;
      bar.hidden = true;
      stage.hidden = true;
    } else if (result) {
      desktopReady = Boolean(result.desktopImported);
      bar.value = 100;
      stage.textContent = '导入完成';
      status.textContent = '桌面组件导入完成。';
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
  cliStatus.textContent = '';
  try {
    const { result, error } = await api.importCli();
    if (error) {
      cliStatus.textContent = error;
      cliBar.hidden = true;
      cliStage.hidden = true;
    } else if (result) {
      cliReady = Boolean(result.cliImported);
      cliBar.value = 100;
      cliStage.textContent = 'CLI 导入完成';
      cliStatus.textContent = 'CLI 导入完成。';
      syncReadyState();
    }
  } finally {
    choose.disabled = false;
    chooseCli.disabled = false;
    retry.disabled = false;
  }
};
