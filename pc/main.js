// KinoStream для ПК — главный процесс Electron.
// Окно приложения, IPC-прокси для сетевых запросов (обход CORS) и открытие внешних ссылок.

const { app, BrowserWindow, ipcMain, shell, net } = require('electron');
const path = require('path');

// User-Agent мобильного Safari (iPhone). Его же использует Android-версия (HttpClientProvider.MOBILE_USER_AGENT).
// ВАЖНО: CDN datavex (cdnr.interkh.com) отдаёт сегменты HLS только с этим User-Agent —
// с обычным UA Chrome/Electron на сегменты приходит 410 Gone. Поэтому окно приложения
// представляет себя мобильным Safari, чтобы плеер hls.js мог загружать видео.
const MOBILE_UA = 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1';
app.userAgentFallback = MOBILE_UA;

let mainWindow = null;

function createWindow() {
  mainWindow = new BrowserWindow({
    width: 1480,
    height: 920,
    minWidth: 1024,
    minHeight: 640,
    backgroundColor: '#0a0a0a',
    title: 'KinoStream',
    icon: path.join(__dirname, 'assets', 'icon.ico'),
    autoHideMenuBar: true,
    show: false,
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: false,
      // Нужно для HLS-потоков AniLibria (libria.fun) и постеров без CORS-заголовков.
      webSecurity: false,
      backgroundThrottling: false
    }
  });

  mainWindow.webContents.setUserAgent(MOBILE_UA);
  mainWindow.setMenuBarVisibility(false);
  mainWindow.loadFile(path.join(__dirname, 'index.html'));
  mainWindow.once('ready-to-show', () => {
    if (mainWindow) mainWindow.show();
  });

  // Все внешние ссылки открываем в системном браузере, а не внутри приложения.
  mainWindow.webContents.setWindowOpenHandler(({ url }) => {
    if (/^https?:\/\//i.test(url)) shell.openExternal(url).catch(() => {});
    return { action: 'deny' };
  });
  mainWindow.webContents.on('will-navigate', (event, url) => {
    if (!url.startsWith('file://')) {
      event.preventDefault();
      if (/^https?:\/\//i.test(url)) shell.openExternal(url).catch(() => {});
    }
  });

  mainWindow.on('closed', () => {
    mainWindow = null;
  });
}

// Сетевой прокси: запросы к AniLibria / datavex выполняются из главного процесса,
// поэтому не зависят от CORS-политики рендерера.
ipcMain.handle('ks:fetch', async (_event, payload) => {
  const url = payload && payload.url;
  const options = (payload && payload.options) || {};
  if (!url || !/^https?:\/\//i.test(url)) {
    return { ok: false, status: 0, url: String(url || ''), text: '', headers: {}, error: 'Некорректный адрес' };
  }
  const timeoutMs = Math.max(1000, Math.min(60000, Number(options.timeoutMs) || 20000));
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const init = {
      method: (options.method || 'GET').toUpperCase(),
      headers: options.headers || {},
      redirect: 'follow',
      signal: controller.signal
    };
    if (options.body !== undefined && options.body !== null) init.body = options.body;
    let resp;
    try {
      resp = await fetch(url, init);
    } catch (fetchErr) {
      if (controller.signal.aborted || !net || typeof net.fetch !== 'function') throw fetchErr;
      resp = await net.fetch(url, init);
    }
    const headers = {};
    resp.headers.forEach((value, key) => {
      headers[String(key).toLowerCase()] = value;
    });
    const reqRange = options.headers && (options.headers.Range || options.headers.range);
    let text = '';
    if (reqRange && resp.body && typeof resp.body.getReader === 'function') {
      const reader = resp.body.getReader();
      const chunks = [];
      let total = 0;
      const maxBytes = 65536;
      try {
        while (total < maxBytes) {
          const { done, value } = await reader.read();
          if (done || !value) break;
          chunks.push(value);
          total += value.byteLength;
        }
      } finally {
        try { await reader.cancel(); } catch (_e) {}
      }
      const merged = new Uint8Array(Math.min(total, maxBytes));
      let offset = 0;
      for (const ch of chunks) {
        const take = Math.min(ch.byteLength, merged.byteLength - offset);
        if (take <= 0) break;
        merged.set(ch.subarray(0, take), offset);
        offset += take;
      }
      text = new TextDecoder('utf-8', { fatal: false }).decode(merged);
    } else {
      text = await resp.text();
    }
    return { ok: resp.ok, status: resp.status, url: resp.url || url, text, headers, error: null };
  } catch (err) {
    const aborted = err && (err.name === 'AbortError' || /aborted/i.test(String(err.message || '')));
    return {
      ok: false,
      status: 0,
      url,
      text: '',
      headers: {},
      error: aborted ? 'Превышено время ожидания' : String((err && err.message) || err)
    };
  } finally {
    clearTimeout(timer);
  }
});

ipcMain.handle('ks:open-external', async (_event, url) => {
  if (typeof url === 'string' && /^https?:\/\//i.test(url)) {
    try {
      await shell.openExternal(url);
    } catch (_e) {
      /* игнорируем */
    }
  }
  return true;
});

ipcMain.handle('ks:app-info', async () => ({
  appVersion: app.getVersion(),
  electron: process.versions.electron,
  chrome: process.versions.chrome,
  platform: process.platform
}));

// Разрешаем аппаратное ускорение видео и автовоспроизведение без жеста.
app.commandLine.appendSwitch('autoplay-policy', 'no-user-gesture-required');

const gotLock = app.requestSingleInstanceLock();
if (!gotLock) {
  app.quit();
} else {
  app.on('second-instance', () => {
    if (mainWindow) {
      if (mainWindow.isMinimized()) mainWindow.restore();
      mainWindow.focus();
    }
  });

  app.whenReady().then(() => {
    createWindow();
    app.on('activate', () => {
      if (BrowserWindow.getAllWindows().length === 0) createWindow();
    });
  });

  app.on('window-all-closed', () => {
    if (process.platform !== 'darwin') app.quit();
  });
}
