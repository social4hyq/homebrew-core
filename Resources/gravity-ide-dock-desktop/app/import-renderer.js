'use strict';

const choose = document.querySelector('#choose');
const retry = document.querySelector('#retry');
const status = document.querySelector('#status');
const api = window.vendorImport;

api.status().then(({ result }) => {
  document.querySelector('#version').textContent = result.version;
  retry.hidden = !result.retry;
});
document.querySelector('#download').onclick = async () => {
  const { error } = await api.download();
  if (error) status.textContent = error;
};
retry.onclick = () => api.retry();
choose.onclick = async () => {
  choose.disabled = true;
  retry.disabled = true;
  status.textContent = '正在选择、校验并导入安装包…';
  try {
    const { result, error } = await api.import();
    status.textContent = error || (result ? '导入完成。请重新打开 Gravity IDE Dock。' : '');
  } finally {
    choose.disabled = false;
    retry.disabled = false;
  }
};
