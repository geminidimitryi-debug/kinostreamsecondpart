// Мост между главным процессом Electron и интерфейсом приложения.
const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('ks', {
  isElectron: true,
  fetchText: (url, options) => ipcRenderer.invoke('ks:fetch', { url, options: options || {} }),
  openExternal: (url) => ipcRenderer.invoke('ks:open-external', url),
  appInfo: () => ipcRenderer.invoke('ks:app-info')
});
