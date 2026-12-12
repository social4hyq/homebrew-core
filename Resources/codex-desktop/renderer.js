'use strict';

const isZh = /^zh\b/i.test(navigator.language || '');
const T = isZh ? {
  appTag: '安装引导',
  disclaimer: '独立第三方兼容工具，不是 ChatGPT Desktop 官方产品，未获得 OpenAI 赞助或背书。',
  stepTitle: '导入桌面组件',
  pending: '待导入',
  running: '导入中',
  done: '已就绪',
  failed: '导入失败',
  retryBadge: '待重试',
  choose: '选择安装包',
  download: '打开官方下载',
  quit: '退出应用',
  quitRetry: '退出并重试',
  restart: '重启应用',
  restarting: '正在重启...',
  readyTitle: '全部导入完成，请重启应用',
  readyDesc: '桌面组件已准备就绪，点击右侧按钮重新打开 ChatGPT。',
  checking: '正在检查已导入组件…',
  selecting: '正在选择文件…',
  notImported: '尚未导入组件。',
  recovering: (v) => `上次启动未完成。可以重新导入，或退出后重试 ChatGPT（组件 ${v}）。`,
  imported: (v) => `组件 ${v} 导入完成。`,
  alreadyImported: (v) => `已导入 ChatGPT 桌面组件 ${v}，下次打开将直接运行它。`,
  reopen: '请重新打开应用。',
  working: '正在导入...',
  importDoneStage: '导入完成',
} : {
  appTag: 'Setup Guide',
  disclaimer: 'Independent third-party compatibility tool. Not an official ChatGPT Desktop product, nor sponsored or endorsed by OpenAI.',
  stepTitle: 'Import Desktop Component',
  pending: 'Pending',
  running: 'Importing',
  done: 'Ready',
  failed: 'Failed',
  retryBadge: 'Retry',
  choose: 'Select Package',
  download: 'Official Download',
  quit: 'Quit App',
  quitRetry: 'Quit and Retry',
  restart: 'Restart App',
  restarting: 'Restarting...',
  readyTitle: 'All components imported. Please restart',
  readyDesc: 'The desktop component is ready. Click Restart App to launch ChatGPT.',
  checking: 'Checking imported components...',
  selecting: 'Selecting file...',
  notImported: 'No desktop component imported yet.',
  recovering: (v) => `Previous launch did not complete. Re-import or quit and retry (${v}).`,
  imported: (v) => `Component ${v} imported successfully.`,
  alreadyImported: (v) => `ChatGPT desktop component ${v} is already imported and ready.`,
  reopen: 'Please reopen the app.',
  working: 'Importing...',
  importDoneStage: 'Import complete',
};

const packageStatus = document.querySelector('#package-status');
const choose = document.querySelector('#choose');
const download = document.querySelector('#download');
const launch = document.querySelector('#launch');
const restart = document.querySelector('#restart');
const readyBanner = document.querySelector('#ready-banner');
const progressBox = document.querySelector('#progress-box');
const bar = document.querySelector('#bar');
const stage = document.querySelector('#stage');
const pctEl = document.querySelector('#pct');
const desktopBadge = document.querySelector('#desktop-badge');

function applyI18n() {
  document.documentElement.lang = isZh ? 'zh-CN' : 'en';
  document.querySelector('#app-tag').textContent = T.appTag;
  document.querySelector('#disclaimer').textContent = T.disclaimer;
  document.querySelector('#step-title').textContent = T.stepTitle;
  choose.textContent = T.choose;
  download.textContent = T.download;
  restart.textContent = T.restart;
  document.querySelector('#ready-title').textContent = T.readyTitle;
  document.querySelector('#ready-desc').textContent = T.readyDesc;
  packageStatus.textContent = T.checking;
  if (!isZh) {
    const v = document.querySelector('#vendor-version')?.textContent || '';
    document.querySelector('#step-desc').innerHTML = `Download the Linux ARM64 package <strong id="vendor-version">${v}</strong> from OpenAI, then select the <code>.deb</code> file. Hybrora GPT verifies and adapts it locally without redistributing the installer.`;
  }
  if (desktopBadge.dataset.state === 'pending') desktopBadge.textContent = T.pending;
}

applyI18n();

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
  stage.textContent = label || T.working;
  setBadge('running', T.running);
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
    setBadge('error', T.failed);
    return show(packageStatus, error, true);
  }
  const ready = Boolean(result && !result.recovering);
  choose.hidden = justImported && ready;
  download.hidden = justImported && ready;
  launch.hidden = justImported || !result;
  readyBanner.hidden = !ready;
  restart.hidden = !ready;
  launch.textContent = result?.recovering ? T.quitRetry : T.quit;
  if (ready) {
    setBadge('done', T.done);
    if (justImported) {
      progressBox.hidden = false;
      bar.hidden = false;
      stage.hidden = false;
      bar.value = 100;
      pctEl.textContent = '100%';
      stage.textContent = T.importDoneStage;
    }
  } else if (result?.recovering) {
    setBadge('error', T.retryBadge);
  } else {
    setBadge('pending', T.pending);
  }
  const message = !result ? T.notImported : result.recovering
    ? T.recovering(result.version)
    : justImported
      ? T.imported(result.version)
      : T.alreadyImported(result.version);
  show(packageStatus, message, false, ready ? 'done' : '');
}

launch.onclick = async () => {
  const { result, error } = await window.codexImport.launch();
  show(packageStatus, result ? T.reopen : error, !result);
};

restart.onclick = () => {
  restart.disabled = true;
  restart.textContent = T.restarting;
  window.codexImport.restart();
};

window.codexImport.status().then(showImport);

choose.onclick = async () => {
  choose.disabled = true;
  launch.hidden = true;
  readyBanner.hidden = true;
  restart.hidden = true;
  show(packageStatus, T.selecting);
  try {
    const reply = await window.codexImport.import();
    if (reply.result || reply.error) showImport(reply, Boolean(reply.result));
    else showImport(await window.codexImport.status());
  } catch (error) {
    setBadge('error', T.failed);
    show(packageStatus, error.message, true);
  } finally {
    choose.disabled = false;
  }
};

download.onclick = async () => {
  const { error } = await window.codexImport.download();
  if (error) show(packageStatus, error, true);
};
