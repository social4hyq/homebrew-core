'use strict';

const { app, Menu, Tray, nativeImage } = require('electron');
const path = require('node:path');

function attachWindowTray(window, name, onQuitRequest = () => app.quit()) {
  let tray;
  try {
    const image = nativeImage.createFromPath(path.join(__dirname, 'app-icon.png'));
    if (image.isEmpty()) throw new Error('tray icon is missing');
    tray = new Tray(image.resize({ width: 32, height: 32 }));
    const show = () => {
      if (window.isDestroyed()) return;
      if (window.isMinimized()) window.restore();
      window.show();
      window.focus();
    };
    tray.setToolTip(name);
    tray.on('click', show);
    tray.setContextMenu(Menu.buildFromTemplate([
      { label: '显示窗口', click: show },
      { type: 'separator' },
      { label: '退出应用', click: () => onQuitRequest() },
    ]));
    window.once('closed', () => tray.destroy());
    return true;
  } catch (error) {
    tray?.destroy();
    console.error(`[tray] ${name}: ${error.message}`);
    return false;
  }
}

module.exports = { attachWindowTray };
