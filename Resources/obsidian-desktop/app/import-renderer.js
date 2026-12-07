'use strict';

const choose = document.querySelector('#choose');
const retry = document.querySelector('#retry');
const restart = document.querySelector('#restart');
const bar = document.querySelector('#bar');
const stage = document.querySelector('#stage');
const status = document.querySelector('#status');
const api = window.vendorImport;

api.onProgress(({ pct, stage: label }) => {
  bar.hidden = false;
  stage.hidden = false;
  bar.value = pct === null ? bar.value : pct;
  stage.textContent = label;
});
api.status().then(({ result }) => {
  document.querySelector('#version').textContent = result.version;
  retry.hidden = !result.retry;
});
document.querySelector('#download').onclick = async () => {
  const { error } = await api.download();
  if (error) status.textContent = error;
};
retry.onclick = () => api.retry();
restart.onclick = () => api.restart();
choose.onclick = async () => {
  choose.disabled = true;
  retry.disabled = true;
  restart.hidden = true;
  status.textContent = '';
  try {
    const { result, error } = await api.import();
    if (error) {
      status.textContent = error;
      bar.hidden = true;
      stage.hidden = true;
    } else if (result) {
      bar.value = 100;
      stage.textContent = '导入完成';
      status.textContent = '导入完成。点击"重启应用"继续使用 Hybrora for OBS。';
      choose.hidden = true;
      restart.hidden = false;
    }
  } finally {
    choose.disabled = false;
    retry.disabled = false;
  }
};
