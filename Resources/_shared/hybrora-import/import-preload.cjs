'use strict';

const { contextBridge, ipcRenderer } = require('electron');
const invoke = (channel) => () => ipcRenderer.invoke(channel);
const listen = (channel) => (callback) => {
  ipcRenderer.on(channel, (_event, payload) => callback(payload));
};

contextBridge.exposeInMainWorld('vendorImport', {
  status: invoke('vendor-status'),
  download: invoke('vendor-download'),
  downloadCli: invoke('cli-download'),
  retry: invoke('vendor-retry'),
  restart: invoke('vendor-restart'),
  import: invoke('vendor-import'),
  importCli: invoke('cli-import'),
  onProgress: listen('vendor-progress'),
  onCliProgress: listen('cli-progress'),
});
