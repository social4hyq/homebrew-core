const packageStatus = document.querySelector('#package-status');
const probeStatus = document.querySelector('#probe-status');
const choose = document.querySelector('#choose');
const probe = document.querySelector('#probe');
const launch = document.querySelector('#launch');

function show(output, message, error = false) {
  output.textContent = message;
  output.toggleAttribute('data-error', error);
}

function showImport({ result, error }) {
  if (error) return show(packageStatus, error, true);
  launch.hidden = !result;
  launch.textContent = result?.recovering ? '退出并重试' : '退出应用';
  const message = !result ? '尚未导入组件。' : result.recovering
    ? `上次启动未完成。可以重新导入，或退出后重试 Hybrora for GPT（组件 ${result.version}）。`
    : `已导入 ChatGPT 桌面组件 ${result.version}，下次打开 Hybrora for GPT 将直接运行它。`;
  show(packageStatus, message);
}

launch.onclick = async () => {
  const { result, error } = await window.codexImport.launch();
  show(packageStatus, result ? '请重新打开 Hybrora for GPT。' : error, !result);
};

window.codexImport.status().then(showImport);
choose.onclick = async () => {
  choose.disabled = true;
  show(packageStatus, '正在选择文件。确认后将校验并解包，可能需要几分钟。');
  try {
    const reply = await window.codexImport.import();
    showImport(reply.result || reply.error ? reply : await window.codexImport.status());
  } catch (error) {
    show(packageStatus, error.message, true);
  } finally {
    choose.disabled = false;
  }
};

document.querySelector('#download').onclick = async () => {
  const { error } = await window.codexImport.download();
  if (error) show(packageStatus, error, true);
};

probe.onclick = async () => {
  probe.disabled = true;
  show(probeStatus, '正在握手…');
  try {
    const { result, error } = await window.codexImport.probe();
    show(probeStatus, error || `握手成功。${result}`, Boolean(error));
  } catch (error) {
    show(probeStatus, error.message, true);
  } finally {
    probe.disabled = false;
  }
};
