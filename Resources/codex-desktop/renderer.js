'use strict';

const packageStatus = document.querySelector('#package-status');
const probeStatus = document.querySelector('#probe-status');
const choose = document.querySelector('#choose');
const download = document.querySelector('#download');
const probe = document.querySelector('#probe');
const launch = document.querySelector('#launch');
const restart = document.querySelector('#restart');
const readyBanner = document.querySelector('#ready-banner');
const progressBox = document.querySelector('#progress-box');
const bar = document.querySelector('#bar');
const stage = document.querySelector('#stage');
const pctEl = document.querySelector('#pct');
const desktopBadge = document.querySelector('#desktop-badge');

function setBadge(state, text) {
  desktopBadge.dataset.state = state;
  desktopBadge.textContent = text;
}

window.codexImport.onProgress(({ pct, stage: label }) => {
  progressBox.hidden = false;
  bar.hidden = false;
  stage.hidden = false;
  const val = pct === null || pct === undefined ? bar.value : Math.max(0, Math.min(100, Math.round(pct)));
  bar.value = val;
  pctEl.textContent = `${val}%`;
  stage.textContent = label || '正在导入...';
  setBadge('running', '导入中');
});

function show(output, message, error = false, tone = '') {
  output.textContent = message;
  output.toggleAttribute('data-error', error);
  if (tone) output.dataset.tone = tone;
  else delete output.dataset.tone;
}

function showImport({ result, error }, justImported = false) {
  if (error) {
    progressBox.hidden = true;
    bar.hidden = true;
    stage.hidden = true;
    readyBanner.hidden = true;
    restart.hidden = true;
    setBadge('error', '导入失败');
    return show(packageStatus, error, true);
  }
  const ready = Boolean(result && !result.recovering);
  choose.hidden = justImported && ready;
  download.hidden = justImported && ready;
  launch.hidden = justImported || !result;
  readyBanner.hidden = !ready;
  restart.hidden = !ready;
  launch.textContent = result?.recovering ? '退出并重试' : '退出应用';
  if (ready) {
    setBadge('done', '已就绪');
    if (justImported) {
      progressBox.hidden = false;
      bar.hidden = false;
      stage.hidden = false;
      bar.value = 100;
      pctEl.textContent = '100%';
      stage.textContent = '导入完成';
    }
  } else if (result?.recovering) {
    setBadge('error', '待重试');
  } else {
    setBadge('pending', '待导入');
  }
  const message = !result ? '尚未导入组件。' : result.recovering
    ? `上次启动未完成。可以重新导入，或退出后重试 Hybrora GPT（组件 ${result.version}）。`
    : justImported
      ? `组件 ${result.version} 导入完成。`
      : `已导入 ChatGPT 桌面组件 ${result.version}，下次打开 Hybrora GPT 将直接运行它。`;
  show(packageStatus, message, false, ready ? 'done' : '');
}

launch.onclick = async () => {
  const { result, error } = await window.codexImport.launch();
  show(packageStatus, result ? '请重新打开 Hybrora GPT。' : error, !result);
};

restart.onclick = () => {
  restart.disabled = true;
  restart.textContent = '正在重启...';
  window.codexImport.restart();
};

window.codexImport.status().then(showImport);

choose.onclick = async () => {
  choose.disabled = true;
  launch.hidden = true;
  readyBanner.hidden = true;
  restart.hidden = true;
  show(packageStatus, '正在选择文件…');
  try {
    const reply = await window.codexImport.import();
    if (reply.result || reply.error) showImport(reply, Boolean(reply.result));
    else showImport(await window.codexImport.status());
  } catch (error) {
    setBadge('error', '导入失败');
    show(packageStatus, error.message, true);
  } finally {
    choose.disabled = false;
  }
};

download.onclick = async () => {
  const { error } = await window.codexImport.download();
  if (error) show(packageStatus, error, true);
};

probe.onclick = async () => {
  probe.disabled = true;
  show(probeStatus, '正在握手…');
  try {
    const { result, error } = await window.codexImport.probe();
    show(probeStatus, error || `握手成功。${result}`, Boolean(error), error ? '' : 'done');
  } catch (error) {
    show(probeStatus, error.message, true);
  } finally {
    probe.disabled = false;
  }
};
