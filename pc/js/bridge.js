// Сетевой мост: в Electron запросы идут через IPC-прокси главного процесса (без CORS),
// в обычном браузере — через стандартный fetch (часть источников может быть недоступна из-за CORS).
(function () {
  'use strict';

  const native = window.ks && typeof window.ks.fetchText === 'function' ? window.ks : null;

  async function fetchText(url, options) {
    options = options || {};
    if (native) {
      let res;
      try {
        res = await native.fetchText(url, options);
      } catch (e) {
        res = { ok: false, status: 0, url, text: '', error: String((e && e.message) || e) };
      }
      return {
        ok: !!res.ok,
        status: res.status || 0,
        url: res.url || url,
        text: res.text || '',
        headers: res.headers || {},
        error: res.error || null
      };
    }

    // Браузерный fallback
    const timeoutMs = Number(options.timeoutMs) || 20000;
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
      const init = {
        method: (options.method || 'GET').toUpperCase(),
        headers: options.headers || {},
        signal: controller.signal
      };
      if (options.body !== undefined && options.body !== null) init.body = options.body;
      const resp = await fetch(url, init);
      const text = await resp.text();
      const headers = {};
      resp.headers.forEach((v, k) => { headers[String(k).toLowerCase()] = v; });
      return { ok: resp.ok, status: resp.status, url: resp.url || url, text, headers, error: null };
    } catch (e) {
      return { ok: false, status: 0, url, text: '', error: String((e && e.message) || e) };
    } finally {
      clearTimeout(timer);
    }
  }

  async function fetchJson(url, options) {
    const res = await fetchText(url, options);
    let data = null;
    if (res.text) {
      try {
        data = JSON.parse(res.text);
      } catch (_e) {
        data = null;
      }
    }
    return { ok: res.ok, status: res.status, data, text: res.text, error: res.error };
  }

  window.KSBridge = {
    isElectron: !!native,
    fetchText,
    fetchJson,
    openExternal: function (url) {
      if (native && typeof native.openExternal === 'function') {
        native.openExternal(url);
      } else {
        window.open(url, '_blank');
      }
    }
  };
})();
