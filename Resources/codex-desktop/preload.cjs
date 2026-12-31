const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('codexImport', {
  status: () => ipcRenderer.invoke('status'),
  download: () => ipcRenderer.invoke('download'),
  import: () => ipcRenderer.invoke('import'),
  launch: () => ipcRenderer.invoke('launch'),
  restart: () => ipcRenderer.invoke('restart'),
  onProgress: (callback) => ipcRenderer.on('progress', (_event, payload) => callback(payload)),
});

require('./window-chrome-preload.cjs');
