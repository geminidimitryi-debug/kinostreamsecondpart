// Мост между главным процессом Electron и интерфейсом приложения.
const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('ks', {
  isElectron: true,
  fetchText: (url, options) => ipcRenderer.invoke('ks:fetch', { url, options: options || {} }),
  openExternal: (url) => ipcRenderer.invoke('ks:open-external', url),
  appInfo: () => ipcRenderer.invoke('ks:app-info'),
  checkUpdate: () => ipcRenderer.invoke('ks:check-update'),
  installUpdate: (url) => ipcRenderer.invoke('ks:install-update', url),
  onUpdateProgress: (cb) => {
    if (typeof cb !== 'function') return;
    ipcRenderer.removeAllListeners('ks:update-progress');
    ipcRenderer.on('ks:update-progress', (_ev, data) => cb(data));
  }
});
