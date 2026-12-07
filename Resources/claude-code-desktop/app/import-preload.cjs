'use strict';

const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('vendorImport', {
  status: () => ipcRenderer.invoke('vendor-status'),
  download: () => ipcRenderer.invoke('vendor-download'),
  retry: () => ipcRenderer.invoke('vendor-retry'),
  restart: () => ipcRenderer.invoke('vendor-restart'),
  import: () => ipcRenderer.invoke('vendor-import'),
  onProgress: (callback) => ipcRenderer.on('vendor-progress', (_event, payload) => callback(payload)),
});
