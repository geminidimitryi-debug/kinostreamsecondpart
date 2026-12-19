// Аккаунт и синхронизация истории просмотров KinoStream для ПК.
// Тот же протокол, что в iOS/Android: server/server.py (регистрация с кодом на почту,
// вход, /api/me, /api/sync с LWW-разрешением конфликтов и tombstone-удалениями).
(function () {
  'use strict';

  const CFG = window.KSConfig || {};

  const KEYS = {
    server: 'ks_sync_server_url',
    token: 'ks_sync_token',
    user: 'ks_sync_user',
    history: 'ks_history_v1',
    pendingDeleted: 'ks_sync_pending_deleted',
    lastSyncAt: 'ks_sync_last_at'
  };

  function normalizeServerUrl(raw) {
    let value = String(raw == null ? '' : raw).trim();
    // Если вставили полный адрес проверки вида http://IP:8080/api/health — оставляем адрес сервера.
    const apiIdx = value.toLowerCase().indexOf('/api/health');
    if (apiIdx >= 0) value = value.slice(0, apiIdx);
    while (value.charAt(value.length - 1) === '/') value = value.slice(0, -1);
    if (value && !/^https?:\/\//i.test(value)) value = 'http://' + value;
    return value;
  }

  function isLoopbackUrl(raw) {
    try {
      const host = new URL(normalizeServerUrl(raw)).hostname.toLowerCase();
      return host === 'localhost' || host === '0.0.0.0' || host === '::1' || host.indexOf('127.') === 0;
    } catch (_e) {
      return false;
    }
  }

  function readJson(key, fallback) {
    try {
      const raw = localStorage.getItem(key);
      if (raw === null || raw === '') return fallback;
      return JSON.parse(raw);
    } catch (_e) {
      return fallback;
    }
  }

  function writeJson(key, value) {
    try {
      localStorage.setItem(key, JSON.stringify(value));
    } catch (_e) { /* переполнение хранилища игнорируем */ }
  }

  function nowMs() {
    return Date.now();
  }

  function toStr(value, fallback) {
    if (value === null || value === undefined) return fallback || '';
    const s = String(value);
    return s === 'null' ? (fallback || '') : s;
  }

  function toNum(value, fallback) {
    const n = Number(value);
    return isFinite(n) ? n : (fallback || 0);
  }

  // ---------------------------------------------------------------------------
  //  Состояние
  // ---------------------------------------------------------------------------

  let initialServer = localStorage.getItem(KEYS.server);
  if (initialServer === null) initialServer = CFG.SYNC_DEFAULT_SERVER_URL || '';
  // Сохранённый «петлевой» адрес (127.x / localhost) не работает с других устройств —
  // заменяем его на встроенный адрес сервера по умолчанию. Лишний /api/health в адресе отрезаем.
  if (initialServer && CFG.SYNC_DEFAULT_SERVER_URL && isLoopbackUrl(initialServer)) {
    initialServer = CFG.SYNC_DEFAULT_SERVER_URL;
    try { localStorage.setItem(KEYS.server, initialServer); } catch (_e) { /* хранилище недоступно */ }
  } else if (initialServer) {
    const normalizedStored = normalizeServerUrl(initialServer);
    if (normalizedStored && normalizedStored !== initialServer) {
      initialServer = normalizedStored;
      try { localStorage.setItem(KEYS.server, initialServer); } catch (_e) { /* хранилище недоступно */ }
    }
  }

  const state = {
    serverUrl: normalizeServerUrl(initialServer),
    token: localStorage.getItem(KEYS.token) || '',
    user: readJson(KEYS.user, null),
    busy: false,
    codeSentTo: null,
    debugCode: null,
    message: null,
    isError: false,
    isSyncing: false,
    lastSyncAt: Number(localStorage.getItem(KEYS.lastSyncAt) || 0)
  };

  const listeners = new Set();
  const historyListeners = new Set();

  function emit() {
    listeners.forEach(function (fn) {
      try { fn(state); } catch (_e) { /* слушатель не должен ломать синк */ }
    });
  }

  function setState(patch) {
    Object.assign(state, patch);
    emit();
  }

  function emitHistory() {
    historyListeners.forEach(function (fn) {
      try { fn(); } catch (_e) { /* ... */ }
    });
  }

  function onChange(fn) {
    listeners.add(fn);
    try { fn(state); } catch (_e) { /* ... */ }
    return function () { listeners.delete(fn); };
  }

  function onHistoryChange(fn) {
    historyListeners.add(fn);
    return function () { historyListeners.delete(fn); };
  }

  function isLoggedIn() {
    return !!state.token;
  }

  // ---------------------------------------------------------------------------
  //  HTTP-клиент к серверу синхронизации
  // ---------------------------------------------------------------------------

  function apiError(code, message, status) {
    const err = new Error(message);
    err.code = code;
    err.status = status || 0;
    return err;
  }

  async function api(method, path, body, auth) {
    const base = normalizeServerUrl(state.serverUrl);
    if (!base) {
      throw apiError('no_server', 'Укажите адрес сервера синхронизации (например, http://192.168.1.50:8080)', 0);
    }
    const headers = { 'Accept': 'application/json' };
    let payload = null;
    if (body !== undefined && body !== null) {
      headers['Content-Type'] = 'application/json; charset=utf-8';
      payload = JSON.stringify(body);
    } else if (method !== 'GET') {
      headers['Content-Type'] = 'application/json; charset=utf-8';
      payload = '{}';
    }
    if (auth) {
      if (!state.token) throw apiError('unauthorized', 'Требуется вход в аккаунт', 401);
      headers['Authorization'] = 'Bearer ' + state.token;
    }
    const res = await window.KSBridge.fetchText(base + path, {
      method: method,
      headers: headers,
      body: payload,
      timeoutMs: 25000
    });
    if (!res.ok) {
      if (res.status === 0) {
        throw apiError('network', 'Нет связи с сервером (' + base + '). Проверьте, что сервер запущен и адрес указан верно.', 0);
      }
      let code = 'http_' + res.status;
      let message = 'Ошибка сервера (' + res.status + ')';
      try {
        const parsed = JSON.parse(res.text || '{}');
        if (parsed && parsed.error) code = String(parsed.error);
        if (parsed && parsed.message) message = String(parsed.message);
      } catch (_e) { /* тело не JSON */ }
      throw apiError(code, message, res.status);
    }
    try {
      return JSON.parse(res.text || '{}');
    } catch (_e) {
      throw apiError('bad_response', 'Сервер вернул неожиданный ответ', res.status);
    }
  }

  // ---------------------------------------------------------------------------
  //  История (localStorage)
  // ---------------------------------------------------------------------------

  function normalizeItem(raw) {
    const rating = toNum(raw && raw.rating, 7.5);
    const ts = Math.round(toNum(raw && (raw.lastWatchedAt || raw.updatedAt), 0)) || nowMs();
    return {
      contentKey: toStr(raw && raw.contentKey, ''),
      normalizedMediaKey: toStr(raw && raw.normalizedMediaKey, '') || toStr(raw && raw.contentKey, ''),
      title: toStr(raw && raw.title, '') || 'Без названия',
      originalTitle: toStr(raw && raw.originalTitle, ''),
      year: toStr(raw && raw.year, '') || '—',
      rating: isFinite(rating) ? rating : 7.5,
      genre: toStr(raw && raw.genre, ''),
      descriptionText: toStr(raw && raw.descriptionText, ''),
      posterURLString: toStr(raw && raw.posterURLString, '') || null,
      backdropURLString: toStr(raw && raw.backdropURLString, '') || null,
      isSeries: !!(raw && raw.isSeries),
      season: Math.max(1, Math.round(toNum(raw && raw.season, 1))),
      episode: Math.max(1, Math.round(toNum(raw && raw.episode, 1))),
      lastPositionSeconds: Math.max(0, toNum(raw && raw.lastPositionSeconds, 0)),
      totalDurationSeconds: Math.max(0, toNum(raw && raw.totalDurationSeconds, 0)),
      providerName: toStr(raw && raw.providerName, ''),
      voiceoverName: toStr(raw && raw.voiceoverName, ''),
      lastWatchedAt: ts,
      updatedAt: Math.round(toNum(raw && raw.updatedAt, ts)) || ts
    };
  }

  function loadHistoryRaw() {
    const arr = readJson(KEYS.history, []);
    return Array.isArray(arr) ? arr : [];
  }

  function getHistory() {
    return loadHistoryRaw().slice().sort(function (a, b) {
      return (Number(b.lastWatchedAt) || 0) - (Number(a.lastWatchedAt) || 0);
    });
  }

  function getHistoryItem(contentKey) {
    return loadHistoryRaw().find(function (i) { return i.contentKey === contentKey; }) || null;
  }

  function getLatestForMedia(normalizedMediaKey) {
    const list = loadHistoryRaw().filter(function (i) { return i.normalizedMediaKey === normalizedMediaKey; });
    list.sort(function (a, b) { return (Number(b.lastWatchedAt) || 0) - (Number(a.lastWatchedAt) || 0); });
    return list[0] || null;
  }

  // Сохранить прогресс просмотра (обновляет запись истории и планирует синхронизацию).
  function saveProgress(data) {
    if (!data || !data.contentKey) return null;
    const ts = nowMs();
    const list = loadHistoryRaw();
    const idx = list.findIndex(function (i) { return i.contentKey === data.contentKey; });
    const existing = idx >= 0 ? list[idx] : null;
    const merged = normalizeItem(Object.assign({}, existing || {}, data, { lastWatchedAt: ts, updatedAt: ts }));
    merged.lastPositionSeconds = Math.max(0, toNum(data.lastPositionSeconds, 0));
    merged.totalDurationSeconds = Math.max(0, toNum(data.totalDurationSeconds, merged.totalDurationSeconds || 0));
    if (idx >= 0) list[idx] = merged;
    else list.push(merged);
    writeJson(KEYS.history, list);
    // Если запись пересмотрена после удаления — удаление больше не нужно.
    const pending = readJson(KEYS.pendingDeleted, {});
    if (pending && pending[data.contentKey] && ts > pending[data.contentKey]) {
      delete pending[data.contentKey];
      writeJson(KEYS.pendingDeleted, pending);
    }
    emitHistory();
    return merged;
  }

  // Удалить запись истории (локально + «надгробие» для сервера и других устройств).
  function deleteHistory(contentKey) {
    if (!contentKey) return;
    const list = loadHistoryRaw().filter(function (i) { return i.contentKey !== contentKey; });
    writeJson(KEYS.history, list);
    const pending = readJson(KEYS.pendingDeleted, {});
    pending[contentKey] = nowMs();
    writeJson(KEYS.pendingDeleted, pending);
    emitHistory();
    if (state.token && normalizeServerUrl(state.serverUrl)) {
      syncNow(true);
    }
  }

  // ---------------------------------------------------------------------------
  //  Регистрация / вход
  // ---------------------------------------------------------------------------

  function applyAuth(resp) {
    const token = toStr(resp && resp.token, '');
    const user = (resp && resp.user) || null;
    try {
      localStorage.setItem(KEYS.token, token);
      writeJson(KEYS.user, user);
    } catch (_e) { /* ... */ }
    setState({
      token: token,
      user: user,
      busy: false,
      codeSentTo: null,
      debugCode: null,
      message: 'Вход выполнен. Синхронизация запущена.',
      isError: false
    });
  }

  async function register(email, password, name) {
    const cleanEmail = String(email || '').trim().toLowerCase();
    if (!cleanEmail || !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(cleanEmail)) {
      setState({ message: 'Введите корректный email.', isError: true });
      return;
    }
    if (String(password || '').length < 6) {
      setState({ message: 'Пароль должен быть не короче 6 символов.', isError: true });
      return;
    }
    setState({ busy: true, message: null, isError: false });
    try {
      const resp = await api('POST', '/api/auth/register', {
        email: cleanEmail,
        password: password,
        name: String(name || '').trim()
      });
      const debug = toStr(resp.debugCode, '') || null;
      setState({
        busy: false,
        codeSentTo: toStr(resp.email, cleanEmail),
        debugCode: debug,
        message: debug
          ? 'Почта на сервере не настроена — код показан на экране.'
          : 'Код подтверждения отправлен на ' + toStr(resp.email, cleanEmail) + '. Проверьте почту.',
        isError: false
      });
    } catch (e) {
      setState({ busy: false, message: (e && e.message) || 'Не удалось связаться с сервером.', isError: true });
    }
  }

  async function resendCode(email) {
    const cleanEmail = String(email || '').trim().toLowerCase();
    setState({ busy: true, message: null, isError: false });
    try {
      const resp = await api('POST', '/api/auth/resend', { email: cleanEmail });
      const debug = toStr(resp.debugCode, '') || null;
      setState({
        busy: false,
        codeSentTo: toStr(resp.email, cleanEmail),
        debugCode: debug,
        message: debug ? 'Код показан на экране (почта не настроена).' : 'Код отправлен повторно на ' + cleanEmail + '.',
        isError: false
      });
    } catch (e) {
      setState({ busy: false, message: (e && e.message) || 'Не удалось связаться с сервером.', isError: true });
    }
  }

  async function verify(email, code) {
    const cleanEmail = String(email || '').trim().toLowerCase();
    const cleanCode = String(code || '').trim();
    if (cleanCode.length < 4) {
      setState({ message: 'Введите код из письма (6 цифр).', isError: true });
      return false;
    }
    setState({ busy: true, message: null, isError: false });
    try {
      const resp = await api('POST', '/api/auth/verify', { email: cleanEmail, code: cleanCode });
      applyAuth(resp);
      await syncNow(true);
      return true;
    } catch (e) {
      setState({ busy: false, message: (e && e.message) || 'Не удалось связаться с сервером.', isError: true });
      return false;
    }
  }

  async function login(email, password) {
    const cleanEmail = String(email || '').trim().toLowerCase();
    if (!cleanEmail || String(password || '').length < 6) {
      setState({ message: 'Введите email и пароль (не менее 6 символов).', isError: true });
      return false;
    }
    setState({ busy: true, message: null, isError: false });
    try {
      const resp = await api('POST', '/api/auth/login', { email: cleanEmail, password: password });
      applyAuth(resp);
      await syncNow(true);
      return true;
    } catch (e) {
      if (e && e.code === 'not_verified') {
        // Email ещё не подтверждён — отправляем код повторно и просим ввести его.
        let resp = null;
        try {
          resp = await api('POST', '/api/auth/resend', { email: cleanEmail });
        } catch (_e2) { /* покажем общую подсказку */ }
        const debug = resp ? (toStr(resp.debugCode, '') || null) : null;
        setState({
          busy: false,
          codeSentTo: resp ? toStr(resp.email, cleanEmail) : cleanEmail,
          debugCode: debug,
          message: debug
            ? 'Подтвердите email. Код показан на экране (почта не настроена).'
            : 'Email не подтверждён. Новый код отправлен на почту — введите его.',
          isError: false
        });
        return false;
      }
      setState({ busy: false, message: (e && e.message) || 'Не удалось связаться с сервером.', isError: true });
      return false;
    }
  }

  async function logout() {
    if (state.token) {
      try { await api('POST', '/api/auth/logout', null, true); } catch (_e) { /* игнорируем */ }
    }
    try {
      localStorage.removeItem(KEYS.token);
      localStorage.removeItem(KEYS.user);
    } catch (_e) { /* ... */ }
    setState({
      token: '',
      user: null,
      codeSentTo: null,
      debugCode: null,
      busy: false,
      message: 'Вы вышли из аккаунта. История на этом устройстве сохранена.',
      isError: false
    });
  }

  function handleUnauthorized() {
    try {
      localStorage.removeItem(KEYS.token);
      localStorage.removeItem(KEYS.user);
    } catch (_e) { /* ... */ }
    setState({ isSyncing: false, token: '', user: null, message: 'Сессия истекла — войдите заново.', isError: true });
  }

  function setServerURL(raw) {
    const normalized = normalizeServerUrl(raw);
    try {
      localStorage.setItem(KEYS.server, normalized);
    } catch (_e) { /* ... */ }
    if (normalized !== state.serverUrl) setState({ serverUrl: normalized });
  }

  // ---------------------------------------------------------------------------
  //  Синхронизация
  // ---------------------------------------------------------------------------

  function buildItemPayload(item) {
    const ts = Math.round(toNum(item.lastWatchedAt, nowMs()));
    const d = {
      contentKey: item.contentKey,
      normalizedMediaKey: item.normalizedMediaKey,
      title: item.title,
      originalTitle: item.originalTitle || '',
      year: item.year || '—',
      rating: isFinite(Number(item.rating)) ? Number(item.rating) : 7.5,
      genre: item.genre || '',
      descriptionText: item.descriptionText || '',
      isSeries: !!item.isSeries,
      season: Math.max(1, Math.round(toNum(item.season, 1))),
      episode: Math.max(1, Math.round(toNum(item.episode, 1))),
      lastPositionSeconds: Math.max(0, toNum(item.lastPositionSeconds, 0)),
      totalDurationSeconds: Math.max(0, toNum(item.totalDurationSeconds, 0)),
      providerName: item.providerName || '',
      voiceoverName: item.voiceoverName || '',
      lastWatchedAt: ts,
      updatedAt: ts
    };
    if (item.posterURLString) d.posterURLString = item.posterURLString;
    if (item.backdropURLString) d.backdropURLString = item.backdropURLString;
    return d;
  }

  function mergeServerItem(serverItem, existing) {
    const serverMs = Math.round(toNum(serverItem.updatedAt, toNum(serverItem.lastWatchedAt, 0)));
    const normalized = normalizeItem(serverItem);
    if (existing) {
      return Object.assign({}, existing, normalized, {
        lastWatchedAt: serverMs || normalized.lastWatchedAt,
        updatedAt: serverMs || normalized.updatedAt
      });
    }
    normalized.lastWatchedAt = serverMs || normalized.lastWatchedAt;
    normalized.updatedAt = normalized.lastWatchedAt;
    return normalized;
  }

  async function syncNow(silent) {
    if (!state.token || !normalizeServerUrl(state.serverUrl)) return;
    if (state.isSyncing) {
      syncQueued = true;
      if (!silent) setState({ message: 'Синхронизация…', isError: false });
      return;
    }
    setState(silent ? { isSyncing: true } : { isSyncing: true, message: 'Синхронизация…', isError: false });
    try {
      const local = loadHistoryRaw();
      const localByKey = new Map(local.map(function (i) { return [i.contentKey, i]; }));
      const pending = readJson(KEYS.pendingDeleted, {});
      const deletedPayload = [];
      const sentTombstones = {};
      Object.keys(pending || {}).forEach(function (key) {
        const deletedAt = Number(pending[key]) || 0;
        if (!(deletedAt > 0)) return;
        const localItem = localByKey.get(key);
        if (localItem && (Number(localItem.lastWatchedAt) || 0) > deletedAt) return; // запись пересмотрена после удаления
        deletedPayload.push({ contentKey: key, deletedAt: deletedAt });
        sentTombstones[key] = deletedAt;
      });

      const itemsPayload = local.map(buildItemPayload);
      const resp = await api('POST', '/api/sync', { items: itemsPayload, deleted: deletedPayload }, true);
      const serverItems = Array.isArray(resp.items) ? resp.items : [];
      const serverDeleted = Array.isArray(resp.deleted) ? resp.deleted : [];

      // Применяем ответ сервера: более свежие записи и удаления с других устройств.
      let changed = false;
      const nextLocal = local.slice();
      serverItems.forEach(function (dto) {
        if (!dto || !dto.contentKey) return;
        const serverMs = Math.round(toNum(dto.updatedAt, toNum(dto.lastWatchedAt, 0)));
        const idx = nextLocal.findIndex(function (i) { return i.contentKey === dto.contentKey; });
        if (idx >= 0) {
          if (serverMs > (Number(nextLocal[idx].lastWatchedAt) || 0)) {
            nextLocal[idx] = mergeServerItem(dto, nextLocal[idx]);
            changed = true;
          }
        } else {
          nextLocal.push(mergeServerItem(dto, null));
          changed = true;
        }
      });
      let afterItems = nextLocal;
      serverDeleted.forEach(function (tomb) {
        if (!tomb || !tomb.contentKey) return;
        const deletedAt = Math.round(toNum(tomb.deletedAt, 0));
        afterItems = afterItems.filter(function (item) {
          if (item.contentKey !== tomb.contentKey) return true;
          if ((Number(item.lastWatchedAt) || 0) <= deletedAt) {
            changed = true;
            return false;
          }
          return true;
        });
      });
      if (changed) {
        writeJson(KEYS.history, afterItems);
        emitHistory();
      }

      // Чистим доставленные удаления (и устаревшие, если запись пересмотрена).
      const stillPending = Object.assign({}, readJson(KEYS.pendingDeleted, {}));
      Object.keys(sentTombstones).forEach(function (key) {
        if (Number(stillPending[key]) === sentTombstones[key]) delete stillPending[key];
      });
      const localNow = new Map(afterItems.map(function (i) { return [i.contentKey, i]; }));
      Object.keys(stillPending).forEach(function (key) {
        const it = localNow.get(key);
        if (it && (Number(it.lastWatchedAt) || 0) > Number(stillPending[key])) delete stillPending[key];
      });
      writeJson(KEYS.pendingDeleted, stillPending);

      const now = nowMs();
      try { localStorage.setItem(KEYS.lastSyncAt, String(now)); } catch (_e) { /* ... */ }
      setState({
        isSyncing: false,
        lastSyncAt: now,
        message: 'Синхронизировано: ' + serverItems.length + ' записей',
        isError: false
      });
    } catch (e) {
      if (e && (e.status === 401 || e.code === 'unauthorized')) {
        handleUnauthorized();
      } else if (!silent) {
        setState({ isSyncing: false, message: 'Ошибка синхронизации: ' + ((e && e.message) || 'неизвестная ошибка'), isError: true });
      } else {
        setState({ isSyncing: false });
      }
    } finally {
      if (syncQueued) {
        syncQueued = false;
        // Если во время синхронизации пришли новые изменения — сразу отправим их следом.
        if (state.token) {
          lastSyncAttemptAt = nowMs();
          syncNow(true);
        }
      }
    }
  }

  let syncTimer = null;
  let syncQueued = false;
  let lastSyncAttemptAt = 0;

  // Плановая синхронизация во время просмотра: не чаще одного раза в ~3.5 секунды.
  function scheduleSync() {
    if (!state.token || !normalizeServerUrl(state.serverUrl)) return;
    if (syncTimer) {
      syncQueued = true;
      return;
    }
    if (state.isSyncing) {
      syncQueued = true;
      return;
    }
    const wait = Math.max(0, (Number(CFG.SYNC_THROTTLE_MS) || 3500) - (nowMs() - lastSyncAttemptAt));
    syncTimer = setTimeout(function () {
      syncTimer = null;
      lastSyncAttemptAt = nowMs();
      syncQueued = false;
      syncNow(true);
    }, wait);
  }

  // Автосинхронизация при запуске приложения / открытии раздела «Моё».
  async function autoSync() {
    if (!state.token || !normalizeServerUrl(state.serverUrl)) return;
    try {
      const me = await api('GET', '/api/me', null, true);
      if (me && me.user) {
        const prev = state.user || {};
        if (prev.id !== me.user.id || prev.email !== me.user.email || prev.name !== me.user.name) {
          writeJson(KEYS.user, me.user);
          setState({ user: me.user });
        }
      }
      await syncNow(true);
    } catch (e) {
      if (e && (e.status === 401 || e.code === 'unauthorized')) handleUnauthorized();
      // Сервер недоступен (ноутбук выключен) — работаем локально без навязчивых ошибок.
    }
  }

  window.KSSync = {
    state: state,
    onChange: onChange,
    onHistoryChange: onHistoryChange,
    isLoggedIn: isLoggedIn,
    setServerURL: setServerURL,
    normalizeServerUrl: normalizeServerUrl,
    register: register,
    resendCode: resendCode,
    verify: verify,
    login: login,
    logout: logout,
    autoSync: autoSync,
    syncNow: syncNow,
    scheduleSync: scheduleSync,
    getHistory: getHistory,
    getHistoryItem: getHistoryItem,
    getLatestForMedia: getLatestForMedia,
    saveProgress: saveProgress,
    deleteHistory: deleteHistory
  };
})();
