'use strict';

const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('vendorImport', {
  status: () => ipcRenderer.invoke('vendor-status'),
  download: () => ipcRenderer.invoke('vendor-download'),
  retry: () => ipcRenderer.invoke('vendor-retry'),
  import: () => ipcRenderer.invoke('vendor-import'),
});
