'use strict';

// A positive count describes running work. A true result means the caller
// owns a running service whose tasks it cannot count.
function createQuitConfirmation({ dialog, name, manualCommand, running, quit, getWindow, showWindow }) {
  let pending;
  let resuming = false;
  let scheduled = false;

  async function finish(exit) {
    pending = undefined;
    scheduled = true;
    // Let Electron finish dispatching the vetoed event before calling quit again.
    await Promise.resolve();
    scheduled = false;
    resuming = true;
    try { exit(); } finally { resuming = false; }
  }

  async function confirmQuit(exit = quit) {
    if (resuming || scheduled) return;
    // A second explicit request bypasses a pending query or native dialog.
    if (pending) return finish(exit);
    const request = Symbol();
    pending = request;
    try {
      const work = await running();
      if (pending !== request) return;
      if (work === true || Number.isSafeInteger(work) && work > 0) {
        showWindow?.();
        const parent = getWindow?.();
        const canParent = parent && !parent.isDestroyed();
        if (canParent && parent.isVisible?.() === false) parent.show();
        const options = {
          type: 'warning',
          title: `退出 ${name}`,
          message: work === true ? '由本应用启动的后台服务正在运行' : `有 ${work} 个任务正在运行`,
          detail: '退出应用会结束由本应用启动的后台服务，运行中的任务会被中断。' +
            (manualCommand ? `如需服务独立运行，请先在终端运行 ${manualCommand}。` : ''),
          buttons: ['取消', '仍然退出'], defaultId: 0, cancelId: 0,
        };
        const { response } = canParent
          ? await dialog.showMessageBox(parent, options)
          : await dialog.showMessageBox(options);
        if (response !== 1) {
          if (pending === request) pending = undefined;
          return;
        }
      }
    } catch (error) {
      console.error(`${name} quit confirmation failed: ${String(error)}`);
    }
    if (pending === request) return finish(exit);
  }

  function guard(event) {
    if (resuming || event.defaultPrevented) return false;
    event.preventDefault();
    void confirmQuit();
    return true;
  }

  return { confirmQuit, guard };
}

module.exports = { createQuitConfirmation };
