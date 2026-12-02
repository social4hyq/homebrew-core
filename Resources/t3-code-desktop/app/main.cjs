'use strict';

const { app, BrowserWindow } = require('electron');
const path = require('node:path');

app.whenReady().then(() => {
  const window = new BrowserWindow({
    backgroundColor: '#11141b',
    width: 1280,
    height: 800,
    autoHideMenuBar: true,
    webPreferences: {
      contextIsolation: true,
      sandbox: true,
      nodeIntegration: false,
    },
  });

  window.setWindowButtonVisibility(true);
  window.loadFile(path.join(__dirname, 'waiting.html'));
}).catch((error) => {
  console.error('T3_CODE_DESKTOP startup failed: ' + String(error));
  app.exit(1);
});

app.on('window-all-closed', () => app.quit());
