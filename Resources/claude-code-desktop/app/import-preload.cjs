'use strict';

const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('vendorImport', {
  status: () => ipcRenderer.invoke('vendor-status'),
  download: () => ipcRenderer.invoke('vendor-download'),
  downloadCli: () => ipcRenderer.invoke('cli-download'),
  retry: () => ipcRenderer.invoke('vendor-retry'),
  restart: () => ipcRenderer.invoke('vendor-restart'),
  import: () => ipcRenderer.invoke('vendor-import'),
  importCli: () => ipcRenderer.invoke('cli-import'),
  onProgress: (callback) => ipcRenderer.on('vendor-progress', (_event, payload) => callback(payload)),
  onCliProgress: (callback) => ipcRenderer.on('cli-progress', (_event, payload) => callback(payload)),
});
