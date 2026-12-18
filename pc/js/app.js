// KinoStream для ПК — интерфейс приложения: Главное, Поиск, Моё, Настройки, карточка тайтла и плеер.
(function () {
  'use strict';

  const CFG = window.KSConfig;
  const P = window.KSProviders;
  const S = window.KSSync;

  function $(id) {
    return document.getElementById(id);
  }

  const video = $('video');

  // ---------------------------------------------------------------------------
  //  Вспомогательные функции
  // ---------------------------------------------------------------------------

  function esc(value) {
    return String(value == null ? '' : value).replace(/[&<>"']/g, function (c) {
      return ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c];
    });
  }

  function fmtTime(sec) {
    let s = Math.floor(Number(sec) || 0);
    if (!isFinite(s) || s < 0) s = 0;
    const h = Math.floor(s / 3600);
    const m = Math.floor((s % 3600) / 60);
    const r = s % 60;
    const two = function (n) { return n < 10 ? '0' + n : String(n); };
    if (h > 0) return h + ':' + two(m) + ':' + two(r);
    return m + ':' + two(r);
  }

  function fmtSyncTime(ms) {
    try {
      return new Date(ms).toLocaleString('ru-RU', { day: '2-digit', month: '2-digit', hour: '2-digit', minute: '2-digit' });
    } catch (_e) {
      return '';
    }
  }

  function firstLetter(title) {
    const t = String(title || '?').trim();
    return (t.charAt(0) || '?').toUpperCase();
  }

  let toastTimer = null;
  function showToast(text, ms) {
    const el = $('toast');
    el.textContent = text;
    el.classList.remove('hidden');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { el.classList.add('hidden'); }, ms || 2600);
  }

  function posterHtml(item, progressPercent, extraClass) {
    const src = item.posterURL || item.backdropURL || '';
    const letter = esc(firstLetter(item.title));
    const rating = Number(item.rating);
    let html = '<div class="poster' + (extraClass ? ' ' + extraClass : '') + '">';
    html += '<span class="poster-fallback">' + letter + '</span>';
    if (src) html += '<img src="' + esc(src) + '" alt="" loading="lazy" onerror="this.remove()">';
    if (rating > 0) html += '<span class="rating-badge">' + rating.toFixed(1) + '</span>';
    if (progressPercent && progressPercent > 0) {
      html += '<div class="progress-strip"><span style="width:' + Math.min(100, progressPercent) + '%"></span></div>';
    }
    html += '</div>';
    return html;
  }

  function progressPercentOf(h) {
    if (!h) return 0;
    const dur = Number(h.totalDurationSeconds) || 0;
    const pos = Number(h.lastPositionSeconds) || 0;
    if (dur > 0 && pos > 0) return Math.max(1, Math.min(100, Math.round(pos / dur * 100)));
    return 0;
  }

  function cardHtml(item, wide) {
    const metaParts = [];
    if (item.year && item.year !== '—') metaParts.push(item.year);
    if (item.genre) metaParts.push(String(item.genre).split(',')[0].trim());
    if (item.isSeries && item.isAnime) metaParts.push('аниме');
    let progress = 0;
    if (item.isSeries) {
      const latest = S.getLatestForMedia(item.normalizedKey);
      progress = progressPercentOf(latest);
    } else {
      progress = progressPercentOf(S.getHistoryItem(item.normalizedKey));
    }
    return '<div class="card-item' + (wide ? ' wide' : '') + '" data-key="' + esc(item.normalizedKey) + '" tabindex="0">' +
      posterHtml(item, progress) +
      '<div class="card-title">' + esc(item.title) + '</div>' +
      '<div class="card-meta">' + esc(metaParts.join(' • ')) + '</div>' +
      '</div>';
  }

  function autoplayNext() {
    return localStorage.getItem(CFG.AUTO_NEXT_KEY) !== '0';
  }

  // ---------------------------------------------------------------------------
  //  Состояние интерфейса
  // ---------------------------------------------------------------------------

  const ui = {
    view: 'home',
    category: 'movies',
    detail: null,
    detailPlan: null,
    detailPlanLoaded: false,
    detailSeason: 1,
    detailPlanToken: 0,
    searchSeq: 0,
    searchTimer: null,
    authMode: 'login',
    authForm: { email: '', password: '', name: '', code: '' }
  };

  let player = null; // текущая сессия плеера
  let seeking = false;

  // ---------------------------------------------------------------------------
  //  Навигация
  // ---------------------------------------------------------------------------

  function setView(view) {
    ui.view = view;
    ['home', 'search', 'mylib', 'settings'].forEach(function (v) {
      $('view-' + v).classList.toggle('hidden', v !== view);
    });
    document.querySelectorAll('.nav-btn').forEach(function (b) {
      b.classList.toggle('active', b.dataset.view === view);
    });
    if (view === 'home') renderHome();
    if (view === 'search') {
      renderSearchResults();
      setTimeout(function () { $('searchInput').focus(); }, 30);
    }
    if (view === 'mylib') {
      renderMyLib();
      S.autoSync();
    }
    if (view === 'settings') {
      renderSettings();
      updateAccountUi(S.state);
    }
    window.scrollTo(0, 0);
  }

  // ---------------------------------------------------------------------------
  //  Главная
  // ---------------------------------------------------------------------------

  function renderHome() {
    const shelves = P.getShelves(ui.category);
    if (!shelves.length) {
      $('homeShelves').innerHTML = '<div class="empty-state">Каталог пуст.</div>';
      return;
    }
    $('homeShelves').innerHTML = shelves.map(function (shelf) {
      return '<section class="shelf">' +
        '<h2 class="shelf-title">' + esc(shelf.title) + '</h2>' +
        '<div class="shelf-row">' + shelf.items.map(function (it) { return cardHtml(it); }).join('') + '</div>' +
        '</section>';
    }).join('');
  }

  function onCardClick(event) {
    const card = event.target.closest('.card-item');
    if (!card) return;
    const item = P.getItem(card.dataset.key);
    if (item) openDetail(item);
  }

  function onCardKeydown(event) {
    if (event.key !== 'Enter' && event.key !== ' ') return;
    const card = event.target.closest('.card-item');
    if (!card) return;
    event.preventDefault();
    const item = P.getItem(card.dataset.key);
    if (item) openDetail(item);
  }

  // ---------------------------------------------------------------------------
  //  Поиск
  // ---------------------------------------------------------------------------

  function renderSearchResults() {
    const q = $('searchInput').value;
    if (!q.trim()) {
      $('searchResults').innerHTML = '';
      $('searchEmpty').classList.add('hidden');
      return;
    }
    const local = P.searchLocal(q);
    if (local.length) renderSearchList(local);
  }

  function renderSearchList(items, showEmpty) {
    if (!items.length) {
      $('searchResults').innerHTML = '';
      $('searchEmpty').classList.toggle('hidden', !showEmpty);
      return;
    }
    $('searchEmpty').classList.add('hidden');
    $('searchResults').innerHTML = items.map(function (it) { return cardHtml(it); }).join('');
  }

  function onSearchInput() {
    const q = $('searchInput').value;
    clearTimeout(ui.searchTimer);
    const seq = ++ui.searchSeq;
    if (!q.trim()) {
      $('searchStatus').textContent = '';
      renderSearchList([], false);
      return;
    }
    // Локальные совпадения показываем сразу, AniLibria подгружаем с задержкой
    const local = P.searchLocal(q);
    $('searchStatus').textContent = q.trim().length >= 2 ? 'Ищем…' : '';
    renderSearchList(local, false);
    if (q.trim().length < 2) return;
    ui.searchTimer = setTimeout(async function () {
      const all = await P.searchAll(q);
      if (seq !== ui.searchSeq) return;
      $('searchStatus').textContent = '';
      renderSearchList(all, true);
    }, 450);
  }

  // ---------------------------------------------------------------------------
  //  Карточка тайтла
  // ---------------------------------------------------------------------------

  function resumeInfo(item, plan) {
    if (item.isSeries) {
      const latest = S.getLatestForMedia(item.normalizedKey);
      if (latest) {
        const pos = Number(latest.lastPositionSeconds) || 0;
        const dur = Number(latest.totalDurationSeconds) || 0;
        return {
          season: Number(latest.season) || 1,
          episode: Number(latest.episode) || 1,
          pos: pos, dur: dur,
          percent: progressPercentOf(latest)
        };
      }
      const first = P.firstEpisode(plan) || { season: 1, episode: 1 };
      return { season: first.season, episode: first.episode, pos: 0, dur: 0, percent: 0 };
    }
    const h = S.getHistoryItem(item.normalizedKey);
    if (!h) return { season: 1, episode: 1, pos: 0, dur: 0, percent: 0 };
    return {
      season: 1, episode: 1,
      pos: Number(h.lastPositionSeconds) || 0,
      dur: Number(h.totalDurationSeconds) || 0,
      percent: progressPercentOf(h)
    };
  }

  function canResume(info) {
    return info.pos > 15 && (!info.dur || info.pos < info.dur - 20);
  }

  function openDetail(item) {
    ui.detail = item;
    ui.detailPlan = P.buildFallbackPlan(item);
    ui.detailPlanLoaded = !item.isSeries;
    const latest = S.getLatestForMedia(item.normalizedKey);
    ui.detailSeason = latest && latest.isSeries ? (Number(latest.season) || 1) : 1;
    const token = ++ui.detailPlanToken;
    renderDetail();
    $('detailOverlay').classList.remove('hidden');
    $('detailSheet').scrollTop = 0;
    if (item.isSeries) {
      P.getEpisodePlan(item).then(function (plan) {
        if (token !== ui.detailPlanToken || ui.detail !== item) return;
        ui.detailPlan = plan;
        ui.detailPlanLoaded = true;
        if (!plan.seasons.some(function (s) { return Number(s.season) === Number(ui.detailSeason); })) {
          ui.detailSeason = plan.seasons.length ? Number(plan.seasons[0].season) : 1;
        }
        renderDetail();
      });
    }
  }

  function closeDetail() {
    if (!ui.detail) return;
    ui.detail = null;
    ui.detailPlan = null;
    ui.detailPlanLoaded = false;
    ui.detailPlanToken++;
    $('detailOverlay').classList.add('hidden');
  }

  function renderDetail() {
    const item = ui.detail;
    if (!item) return;
    const plan = ui.detailPlan || P.buildFallbackPlan(item);
    const resume = resumeInfo(item, plan);
    const backdrop = item.backdropURL || item.posterURL || '';
    const posterSrc = item.posterURL || item.backdropURL || '';

    let mainLabel = 'Смотреть';
    if (canResume(resume)) {
      mainLabel = item.isSeries
        ? 'Продолжить: С' + resume.season + ' Э' + resume.episode + ' · ' + fmtTime(resume.pos)
        : 'Продолжить с ' + fmtTime(resume.pos);
    } else if (resume.pos > 0 && resume.dur > 0 && resume.pos >= resume.dur - 20) {
      mainLabel = 'Смотреть с начала';
    }

    let html = '';
    if (backdrop) html += '<div class="detail-backdrop"><img src="' + esc(backdrop) + '" alt="" onerror="this.remove()"></div>';
    else html += '<div class="detail-backdrop"></div>';
    html += '<button class="icon-btn detail-close" data-action="close" type="button" title="Закрыть (Esc)">✕</button>';
    html += '<div class="detail-body">';
    html += '<div class="detail-poster"><span class="poster-fallback">' + esc(firstLetter(item.title)) + '</span>' +
      (posterSrc ? '<img src="' + esc(posterSrc) + '" alt="" onerror="this.remove()">' : '') + '</div>';
    html += '<div class="detail-main">';
    html += '<h1 class="detail-title">' + esc(item.title) + '</h1>';
    if (item.originalTitle && item.originalTitle !== item.title) {
      html += '<div class="detail-orig">' + esc(item.originalTitle) + '</div>';
    }
    const chips = [];
    if (Number(item.rating) > 0) chips.push('<span class="chip gold">★ ' + Number(item.rating).toFixed(1) + '</span>');
    if (item.year && item.year !== '—') chips.push('<span class="chip">' + esc(item.year) + '</span>');
    if (item.isSeries) chips.push('<span class="chip">' + (item.isAnime ? 'Аниме' : 'Сериал') + '</span>');
    if (item.genre) chips.push('<span>' + esc(item.genre) + '</span>');
    html += '<div class="detail-meta">' + chips.join('') + '</div>';
    if (item.description) html += '<p class="detail-desc">' + esc(item.description) + '</p>';
    html += '<div class="detail-actions">';
    html += '<button class="btn primary" data-action="play-resume" type="button">▶ ' + esc(mainLabel) + '</button>';
    if (item.isSeries && canResume(resume)) {
      html += '<button class="btn" data-action="play-start" type="button">Смотреть с начала</button>';
    }
    html += '</div>';
    html += '</div></div>';

    if (item.isSeries) {
      html += '<div class="detail-episodes">';
      if (plan.seasons.length > 1) {
        html += '<div class="season-chips">' + plan.seasons.map(function (s) {
          const active = Number(s.season) === Number(ui.detailSeason);
          return '<button class="season-chip' + (active ? ' active' : '') + '" data-action="season" data-season="' + s.season + '" type="button">Сезон ' + s.season + '</button>';
        }).join('') + '</div>';
      }
      const seasonObj = plan.seasons.find(function (s) { return Number(s.season) === Number(ui.detailSeason); }) || plan.seasons[0];
      const eps = seasonObj ? seasonObj.episodes : [];
      html += '<h2 class="detail-episodes-title">Серии' + (seasonObj && plan.seasons.length > 1 ? ' · сезон ' + seasonObj.season : '') + '</h2>';
      if (!ui.detailPlanLoaded) {
        html += '<div class="episodes-hint">Загружаем список серий…</div>';
      }
      html += '<div class="episodes-grid">' + eps.map(function (ep) {
        const s = Number(ep.season) || Number(ui.detailSeason) || 1;
        const e = Number(ep.episode);
        const key = P.contentKeyFor(item, s, e);
        const h = S.getHistoryItem(key);
        const pct = progressPercentOf(h);
        const isCurrent = canResume(resume) && Number(resume.season) === s && Number(resume.episode) === e;
        const name = ep.title && ep.title !== 'Серия ' + e ? ep.title : '';
        return '<button class="ep-btn' + (isCurrent ? ' current' : '') + '" data-action="play-ep" data-season="' + s + '" data-episode="' + e + '" type="button">' +
          '<span class="ep-num">Серия ' + e + '</span>' +
          (name ? '<span class="ep-name">' + esc(name) + '</span>' : '') +
          (pct > 0 ? '<span class="ep-progress"><span style="width:' + pct + '%"></span></span>' : '') +
          '</button>';
      }).join('') + '</div>';
      if (!eps.length) html += '<div class="episodes-hint">Список серий пока недоступен.</div>';
      html += '</div>';
    }

    $('detailSheet').innerHTML = html;
  }

  function onDetailClick(event) {
    if (event.target === $('detailOverlay')) {
      closeDetail();
      return;
    }
    const btn = event.target.closest('[data-action]');
    if (!btn) return;
    const action = btn.dataset.action;
    const item = ui.detail;
    if (!item) return;
    if (action === 'close') {
      closeDetail();
    } else if (action === 'season') {
      ui.detailSeason = Number(btn.dataset.season) || 1;
      renderDetail();
    } else if (action === 'play-resume') {
      const plan = ui.detailPlan;
      const resume = resumeInfo(item, plan || P.buildFallbackPlan(item));
      closeDetail();
      playItem(item, resume.season, resume.episode, plan);
    } else if (action === 'play-start') {
      const plan = ui.detailPlan;
      const first = P.firstEpisode(plan || P.buildFallbackPlan(item)) || { season: 1, episode: 1 };
      closeDetail();
      playItem(item, first.season, first.episode, plan);
    } else if (action === 'play-ep') {
      const plan = ui.detailPlan;
      const s = Number(btn.dataset.season) || 1;
      const e = Number(btn.dataset.episode) || 1;
      closeDetail();
      playItem(item, s, e, plan);
    }
  }

  // ---------------------------------------------------------------------------
  //  Моё (история просмотров)
  // ---------------------------------------------------------------------------

  function updateMyLibHint() {
    const el = $('mylibHint');
    if (!el) return;
    const st = S.state;
    if (!st.token) {
      el.textContent = 'История хранится на этом компьютере. Войдите в аккаунт в Настройках, чтобы синхронизировать её с Android и iOS.';
    } else if (!st.serverUrl) {
      el.textContent = 'Аккаунт: ' + ((st.user && st.user.email) || '') + '. Укажите адрес сервера в Настройках.';
    } else if (st.lastSyncAt) {
      el.textContent = 'Аккаунт: ' + ((st.user && st.user.email) || '') + ' · синхронизировано ' + fmtSyncTime(st.lastSyncAt) + (st.isSyncing ? ' · обновляем…' : '');
    } else {
      el.textContent = 'Аккаунт: ' + ((st.user && st.user.email) || '') + (st.isSyncing ? ' · синхронизация…' : '');
    }
  }

  function libItemHtml(h) {
    const dur = Number(h.totalDurationSeconds) || 0;
    const pos = Number(h.lastPositionSeconds) || 0;
    const percent = progressPercentOf(h);
    const metaParts = [];
    if (h.isSeries) metaParts.push('Сезон ' + (Number(h.season) || 1) + ' · Серия ' + (Number(h.episode) || 1));
    if (h.year && h.year !== '—') metaParts.push(h.year);
    if (h.genre) metaParts.push(String(h.genre).split(',')[0].trim());
    let progText;
    if (pos > 15 && dur > 0) {
      progText = 'Просмотрено ' + Math.max(1, percent) + '% · остановились на ' + fmtTime(pos) + (dur > pos ? ' · осталось ' + fmtTime(dur - pos) : '');
    } else if (pos > 15) {
      progText = 'Остановились на ' + fmtTime(pos);
    } else if (dur > 0) {
      progText = 'Просмотрено до конца';
    } else {
      progText = 'Начато недавно';
    }
    const src = h.posterURLString || h.backdropURLString || '';
    return '<div class="lib-item" data-key="' + esc(h.contentKey) + '">' +
      '<div class="lib-poster"><span class="poster-fallback">' + esc(firstLetter(h.title)) + '</span>' +
      (src ? '<img src="' + esc(src) + '" alt="" loading="lazy" onerror="this.remove()">' : '') + '</div>' +
      '<div class="lib-info">' +
      '<div class="lib-title">' + esc(h.title) + '</div>' +
      '<div class="lib-meta">' + esc(metaParts.join(' · ')) + '</div>' +
      ((pos > 15 || dur > 0) ? '<div class="lib-progress"><span style="width:' + percent + '%"></span></div>' : '') +
      '<div class="lib-progress-text">' + esc(progText) + '</div>' +
      '</div>' +
      '<div class="lib-actions">' +
      '<button class="btn primary small" data-action="continue" type="button">' + (pos > 15 ? 'Продолжить' : 'Смотреть') + '</button>' +
      '<button class="icon-btn danger" data-action="delete" type="button" title="Удалить из истории">✕</button>' +
      '</div>' +
      '</div>';
  }

  function renderMyLib() {
    const list = S.getHistory();
    updateMyLibHint();
    $('mylibEmpty').classList.toggle('hidden', list.length > 0);
    $('mylibList').innerHTML = list.map(libItemHtml).join('');
  }

  function continueFromHistory(h) {
    const item = P.itemFromHistory(h);
    const season = Number(h.season) || 1;
    const episode = Number(h.episode) || 1;
    playItem(item, season, episode, null);
  }

  function onMyLibClick(event) {
    const row = event.target.closest('.lib-item');
    if (!row) return;
    const key = row.dataset.key;
    const h = S.getHistory().find(function (i) { return i.contentKey === key; });
    if (!h) return;
    if (event.target.closest('[data-action="delete"]')) {
      S.deleteHistory(key);
      showToast('Удалено из истории');
      return;
    }
    continueFromHistory(h);
  }

  // ---------------------------------------------------------------------------
  //  Настройки
  // ---------------------------------------------------------------------------

  let appVersion = '2.0.0';

  function renderSettings() {
    const st = S.state;
    const autoplay = autoplayNext();
    const isReg = ui.authMode === 'register';
    $('settingsContainer').innerHTML =
      '<div class="card" id="accountCard">' +
        '<div class="card-title">Аккаунт и синхронизация</div>' +
        '<p class="card-desc">Один аккаунт для ПК, Android и iOS: история просмотров, прогресс и таймкоды синхронизируются через ваш сервер на ноутбуке. ' + esc(CFG.EMAIL_HINT) + '</p>' +
        '<div class="field">' +
          '<label for="setServerUrl">Адрес сервера синхронизации</label>' +
          '<input id="setServerUrl" class="input" type="text" spellcheck="false" autocomplete="off" placeholder="http://192.168.1.50:8080" value="' + esc(st.serverUrl) + '">' +
        '</div>' +
        '<div id="accLoggedOut">' +
          '<div class="segmented" id="authModeTabs">' +
            '<button class="seg-btn' + (isReg ? '' : ' active') + '" data-mode="login" type="button">Вход</button>' +
            '<button class="seg-btn' + (isReg ? ' active' : '') + '" data-mode="register" type="button">Регистрация</button>' +
          '</div>' +
          '<div class="field" id="accNameField"' + (isReg ? '' : ' style="display:none"') + '>' +
            '<label for="accName">Имя (необязательно)</label>' +
            '<input id="accName" class="input" type="text" autocomplete="off" placeholder="Как к вам обращаться">' +
          '</div>' +
          '<div class="field">' +
            '<label for="accEmail">Email</label>' +
            '<input id="accEmail" class="input" type="email" autocomplete="email" spellcheck="false" placeholder="you@yandex.ru">' +
          '</div>' +
          '<div class="field">' +
            '<label for="accPassword">Пароль (не менее 6 символов)</label>' +
            '<input id="accPassword" class="input" type="password" autocomplete="new-password" placeholder="••••••">' +
          '</div>' +
          '<div class="account-actions">' +
            '<button id="accSubmitBtn" class="btn primary" type="button">Войти</button>' +
          '</div>' +
          '<div id="accCodeBox" class="code-box hidden">' +
            '<div class="code-hint">Код подтверждения отправлен на <span id="accCodeSentTo"></span></div>' +
            '<div id="accDebugCode" class="debug-code hidden"></div>' +
            '<div class="field">' +
              '<label for="accCode">Код из письма (6 цифр)</label>' +
              '<input id="accCode" class="input" type="text" inputmode="numeric" autocomplete="one-time-code" placeholder="000000" maxlength="8">' +
            '</div>' +
            '<div class="account-actions">' +
              '<button id="accVerifyBtn" class="btn primary" type="button">Подтвердить код</button>' +
              '<button id="accResendBtn" class="btn" type="button">Отправить код ещё раз</button>' +
            '</div>' +
          '</div>' +
        '</div>' +
        '<div id="accLoggedIn" class="hidden">' +
          '<div class="account-user">' +
            '<div class="avatar" id="accAvatar">U</div>' +
            '<div>' +
              '<div class="u-email" id="accUserEmail"></div>' +
              '<div class="u-name" id="accUserName"></div>' +
            '</div>' +
          '</div>' +
          '<div class="account-actions">' +
            '<button id="accSyncBtn" class="btn primary" type="button">Синхронизировать сейчас</button>' +
            '<button id="accLogoutBtn" class="btn" type="button">Выйти из аккаунта</button>' +
          '</div>' +
        '</div>' +
        '<div id="accMessage" class="account-message hidden"></div>' +
      '</div>' +

      '<div class="card">' +
        '<div class="card-title">Где указать почту Яндекса и сервер</div>' +
        '<p class="card-desc">Приложение не хранит почтовые данные — всё настраивается в файлах на ноутбуке, где запущен сервер.</p>' +
        '<div class="info-row">' +
          '<div>' +
            '<div class="i-title">Почта для кодов подтверждения</div>' +
            '<div class="i-desc">Файл <code>server/config.json</code> → поля <code>smtp.username</code> (логин@yandex.ru), <code>smtp.password</code> (пароль приложения Яндекса) и <code>smtp.from_email</code>. Пока почта не настроена, код подтверждения показывается прямо на экране.</div>' +
          '</div>' +
        '</div>' +
        '<div class="info-row">' +
          '<div>' +
            '<div class="i-title">Запуск сервера</div>' +
            '<div class="i-desc">Запустите <code>server/start_server.bat</code> (Windows) или <code>server/start_server.sh</code>. Подробная инструкция — <code>server/README.md</code>. В приложениях укажите адрес вида <code>http://192.168.1.50:8080</code> (или адрес Tailscale / туннеля).</div>' +
          '</div>' +
        '</div>' +
        '<div class="info-row">' +
          '<div>' +
            '<div class="i-title">Адрес сервера по умолчанию</div>' +
            '<div class="i-desc">Можно вписать в коде: <code>pc/js/config.js</code> → <code>SYNC_DEFAULT_SERVER_URL</code>, <code>KinoStream/Services/AccountSync.swift</code> → <code>SyncConfig.defaultServerURL</code>, <code>android/.../services/SyncConfig.kt</code> → <code>defaultServerURL</code>.</div>' +
          '</div>' +
        '</div>' +
      '</div>' +

      '<div class="card">' +
        '<div class="card-title">Воспроизведение</div>' +
        '<div class="info-row">' +
          '<div>' +
            '<div class="i-title">Автоматически включать следующую серию</div>' +
            '<div class="i-desc">Когда серия заканчивается, плеер сам запускает следующую.</div>' +
          '</div>' +
          '<div class="switch' + (autoplay ? ' on' : '') + '" id="autoplaySwitch" role="switch" aria-checked="' + (autoplay ? 'true' : 'false') + '" tabindex="0"></div>' +
        '</div>' +
      '</div>' +

      '<div class="card">' +
        '<div class="card-title">О приложении</div>' +
        '<p class="card-desc">KinoStream для ПК · версия ' + esc(appVersion) + '. История просмотров хранится локально и синхронизируется через ваш сервер (server/server.py).</p>' +
      '</div>';

    bindSettingsEvents();
  }

  function bindSettingsEvents() {
    const serverInput = $('setServerUrl');
    serverInput.addEventListener('input', function () { S.setServerURL(serverInput.value); });
    serverInput.addEventListener('change', function () {
      serverInput.value = S.normalizeServerUrl(serverInput.value);
      S.setServerURL(serverInput.value);
    });

    document.querySelectorAll('#authModeTabs .seg-btn').forEach(function (btn) {
      btn.addEventListener('click', function () {
        ui.authMode = btn.dataset.mode === 'register' ? 'register' : 'login';
        document.querySelectorAll('#authModeTabs .seg-btn').forEach(function (b) {
          b.classList.toggle('active', b === btn);
        });
        $('accNameField').style.display = ui.authMode === 'register' ? '' : 'none';
        updateAccountUi(S.state);
      });
    });

    const nameInput = $('accName');
    const emailInput = $('accEmail');
    const passInput = $('accPassword');
    const codeInput = $('accCode');
    nameInput.value = ui.authForm.name;
    emailInput.value = ui.authForm.email;
    passInput.value = ui.authForm.password;
    codeInput.value = ui.authForm.code;
    nameInput.addEventListener('input', function () { ui.authForm.name = nameInput.value; });
    emailInput.addEventListener('input', function () { ui.authForm.email = emailInput.value; });
    passInput.addEventListener('input', function () { ui.authForm.password = passInput.value; });
    codeInput.addEventListener('input', function () { ui.authForm.code = codeInput.value; });
    passInput.addEventListener('keydown', function (e) { if (e.key === 'Enter') $('accSubmitBtn').click(); });
    codeInput.addEventListener('keydown', function (e) { if (e.key === 'Enter') $('accVerifyBtn').click(); });

    $('accSubmitBtn').addEventListener('click', function () {
      const f = ui.authForm;
      if (ui.authMode === 'login') S.login(f.email, f.password);
      else S.register(f.email, f.password, f.name);
    });
    $('accVerifyBtn').addEventListener('click', async function () {
      const email = S.state.codeSentTo || ui.authForm.email;
      const ok = await S.verify(email, ui.authForm.code);
      if (ok) {
        ui.authForm.code = '';
        ui.authForm.password = '';
        const c = $('accCode');
        if (c) c.value = '';
        const p = $('accPassword');
        if (p) p.value = '';
      }
    });
    $('accResendBtn').addEventListener('click', function () {
      S.resendCode(S.state.codeSentTo || ui.authForm.email);
    });
    $('accSyncBtn').addEventListener('click', function () { S.syncNow(false); });
    $('accLogoutBtn').addEventListener('click', function () { S.logout(); });

    const sw = $('autoplaySwitch');
    function toggleAutoplay() {
      const on = !sw.classList.contains('on');
      sw.classList.toggle('on', on);
      sw.setAttribute('aria-checked', on ? 'true' : 'false');
      try { localStorage.setItem(CFG.AUTO_NEXT_KEY, on ? '1' : '0'); } catch (_e) { /* ... */ }
    }
    sw.addEventListener('click', toggleAutoplay);
    sw.addEventListener('keydown', function (e) { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); toggleAutoplay(); } });
  }

  function updateAccountUi(st) {
    // Бейдж в шапке
    const badge = $('accountBadge');
    if (st.token) {
      const name = (st.user && (st.user.email || st.user.name)) || 'Аккаунт';
      const title = st.isSyncing ? 'Синхронизация…' : (st.serverUrl ? 'Аккаунт и синхронизация' : 'Укажите адрес сервера в Настройках');
      badge.innerHTML = '<span class="avatar">' + esc(firstLetter(name)) + '</span>' +
        '<span class="badge-text">' + esc(name) + '</span>' +
        '<span class="dot' + (st.serverUrl ? '' : ' offline') + '"></span>';
      badge.title = title;
    } else {
      badge.innerHTML = '<span class="badge-text" style="padding:0 8px">Войти</span>';
      badge.title = 'Аккаунт и синхронизация';
    }

    if (ui.view === 'mylib') updateMyLibHint();

    const loggedOut = $('accLoggedOut');
    if (!loggedOut) return;
    const loggedIn = !!st.token;
    $('accLoggedIn').classList.toggle('hidden', !loggedIn);
    loggedOut.classList.toggle('hidden', loggedIn);

    if (loggedIn) {
      const email = (st.user && st.user.email) || '';
      const name = (st.user && st.user.name) || '';
      $('accUserEmail').textContent = email || 'Вы вошли в аккаунт';
      $('accUserName').textContent = name;
      $('accAvatar').textContent = firstLetter(email || name || 'A');
      const syncBtn = $('accSyncBtn');
      syncBtn.textContent = st.isSyncing ? 'Синхронизация…' : 'Синхронизировать сейчас';
      syncBtn.disabled = st.isSyncing || !st.serverUrl;
      $('accLogoutBtn').disabled = !!st.busy;
    } else {
      const codeBox = $('accCodeBox');
      if (st.codeSentTo) {
        codeBox.classList.remove('hidden');
        $('accCodeSentTo').textContent = st.codeSentTo;
        const dbg = $('accDebugCode');
        if (st.debugCode) {
          dbg.classList.remove('hidden');
          dbg.textContent = 'Код (режим отладки — почта на сервере не настроена): ' + st.debugCode;
        } else {
          dbg.classList.add('hidden');
          dbg.textContent = '';
        }
      } else {
        codeBox.classList.add('hidden');
      }
      const btn = $('accSubmitBtn');
      btn.disabled = !!st.busy || !st.serverUrl;
      btn.textContent = st.busy ? 'Подождите…' : (ui.authMode === 'login' ? 'Войти' : 'Зарегистрироваться');
      const vbtn = $('accVerifyBtn');
      if (vbtn) vbtn.disabled = !!st.busy;
      const rbtn = $('accResendBtn');
      if (rbtn) rbtn.disabled = !!st.busy;
    }

    const msg = $('accMessage');
    let msgText = st.message || '';
    if (!msgText && !st.serverUrl) msgText = 'Укажите адрес сервера синхронизации (например, http://192.168.1.50:8080).';
    if (msgText) {
      msg.classList.remove('hidden');
      msg.textContent = msgText;
      msg.classList.toggle('error', !!st.isError);
    } else {
      msg.classList.add('hidden');
      msg.textContent = '';
    }
  }

  // ---------------------------------------------------------------------------
  //  Плеер
  // ---------------------------------------------------------------------------

  function buildHistoryMeta(item, season, episode) {
    return {
      contentKey: P.contentKeyFor(item, season, episode),
      normalizedMediaKey: item.normalizedKey,
      title: item.title || 'Без названия',
      originalTitle: item.originalTitle || '',
      year: item.year || '—',
      rating: Number(item.rating) || 7.5,
      genre: item.genre || '',
      descriptionText: item.description || item.descriptionText || '',
      posterURLString: item.posterURL || item.posterURLString || null,
      backdropURLString: item.backdropURL || item.backdropURLString || null,
      isSeries: !!item.isSeries,
      season: Number(season) || 1,
      episode: Number(episode) || 1,
      providerName: item.providerName || '',
      voiceoverName: ''
    };
  }

  function subtitleFor(item, plan, season, episode) {
    if (!item.isSeries) {
      return [item.year && item.year !== '—' ? item.year : '', String(item.genre || '').split(',')[0].trim()].filter(Boolean).join(' • ');
    }
    let text = 'Сезон ' + season + ' • Серия ' + episode;
    if (plan && plan.hasRealTitles) {
      const title = P.episodeTitle(plan, season, episode);
      if (title && title !== 'Серия ' + episode) text += ' • ' + title;
    }
    return text;
  }

  async function playItem(item, season, episode, presetPlan) {
    // Закрываем предыдущую сессию, если была
    if (player) {
      clearTimeout(player.loadGuard);
      clearTimeout(player.idleTimer);
      destroyHls(player);
    }
    const contentKey = P.contentKeyFor(item, season, episode);
    const plan = presetPlan || (item.isSeries ? null : P.buildFallbackPlan(item));
    const play = {
      item: item,
      season: Number(season) || 1,
      episode: Number(episode) || 1,
      plan: plan,
      meta: buildHistoryMeta(item, season, episode),
      contentKey: contentKey,
      hls: null,
      started: false,
      ended: false,
      loading: true,
      errorShown: false,
      lastSaveAt: 0,
      loadGuard: null,
      idleTimer: null,
      hlsNetworkRetried: false,
      seekApplied: false,
      nextEp: null
    };
    player = play;

    const overlay = $('playerOverlay');
    overlay.classList.remove('hidden', 'idle');
    $('playerError').classList.add('hidden');
    $('playerLoading').classList.remove('hidden');
    $('playerLoadingText').textContent = 'Поиск источника…';
    $('playerTitle').textContent = item.title || '';
    $('playerSubtitle').textContent = subtitleFor(item, plan, play.season, play.episode);
    $('playerSource').textContent = '';
    $('playerBigPlay').classList.add('hidden');
    $('nextEpBtn').classList.add('hidden');
    $('skipIntroBtn').classList.add('hidden');
    $('seekSlider').value = 0;
    $('seekPlayed').style.width = '0%';
    $('seekBuffered').style.width = '0%';
    $('timeCurrent').textContent = '0:00';
    $('timeTotal').textContent = '--:--';
    try {
      video.pause();
      video.removeAttribute('src');
      video.load();
    } catch (_e) { /* ... */ }
    updatePlayPauseUi();
    startPlayback(play);
  }

  function showLoading(play, text) {
    if (player !== play) return;
    play.loading = true;
    play.errorShown = false;
    $('playerError').classList.add('hidden');
    $('playerLoading').classList.remove('hidden');
    $('playerLoadingText').textContent = text || 'Загрузка…';
    $('playerBigPlay').classList.add('hidden');
  }

  function hideLoading(play) {
    $('playerLoading').classList.add('hidden');
    if (player === play) play.loading = false;
    updatePlayPauseUi();
  }

  function showPlayerError(text) {
    if (player) {
      player.errorShown = true;
      player.loading = false;
      clearTimeout(player.loadGuard);
    }
    $('playerLoading').classList.add('hidden');
    $('playerErrorText').textContent = text || 'Не удалось воспроизвести видео.';
    $('playerError').classList.remove('hidden');
    $('playerBigPlay').classList.add('hidden');
    const overlay = $('playerOverlay');
    overlay.classList.remove('idle');
  }

  function destroyHls(play) {
    if (!play || !play.hls) return;
    try { play.hls.destroy(); } catch (_e) { /* ... */ }
    play.hls = null;
  }

  async function startPlayback(play) {
    if (player !== play) return;
    play.errorShown = false;
    showLoading(play, 'Поиск источника…');
    try {
      if (play.item.isSeries) {
        // Уточняем план серий (названия серий, реальный список, id релиза AniLibria)
        const plan = await P.getEpisodePlan(play.item);
        if (player !== play) return;
        if (plan && !plan._fallback) play.plan = plan;
        else if (!play.plan || play.plan._fallback) play.plan = plan || play.plan;
        $('playerSubtitle').textContent = subtitleFor(play.item, play.plan, play.season, play.episode);
      }
      showLoading(play, 'Загрузка видеопотока…');
      const stream = await P.resolveStream(play.item, play.season, play.episode, play.plan);
      if (player !== play) return;
      $('playerSource').textContent = stream.sourceName || 'Онлайн';
      attachStream(play, stream);
    } catch (e) {
      if (player !== play) return;
      showPlayerError((e && e.message) || 'Не удалось запустить видео.');
    }
  }

  function attachStream(play, stream) {
    destroyHls(play);
    play.hlsNetworkRetried = false;
    play.seekApplied = false;
    const url = stream.url;
    const isHls = !!stream.isHls || /\.m3u8(\?|#|$)/i.test(url);

    if (isHls && window.Hls && window.Hls.isSupported()) {
      const hls = new window.Hls({
        enableWorker: true,
        backBufferLength: 120,
        maxBufferLength: 30,
        manifestLoadingTimeOut: 20000,
        levelLoadingTimeOut: 20000,
        fragLoadingTimeOut: 30000
      });
      play.hls = hls;
      hls.on(window.Hls.Events.ERROR, function (_ev, data) {
        if (!data || !data.fatal || player !== play) return;
        if (data.type === window.Hls.ErrorTypes.NETWORK_ERROR) {
          if (!play.hlsNetworkRetried) {
            play.hlsNetworkRetried = true;
            try { hls.startLoad(); return; } catch (_e) { /* ... */ }
          }
          showPlayerError('Ошибка сети при загрузке потока. Проверьте подключение к интернету и нажмите «Повторить».');
        } else if (data.type === window.Hls.ErrorTypes.MEDIA_ERROR) {
          try { hls.recoverMediaError(); } catch (_e) { showPlayerError('Ошибка воспроизведения потока. Нажмите «Повторить».'); }
        } else {
          showPlayerError('Не удалось воспроизвести поток. Нажмите «Повторить».');
        }
      });
      hls.loadSource(url);
      hls.attachMedia(video);
    } else if (isHls && video.canPlayType('application/vnd.apple.mpegurl')) {
      video.src = url;
    } else {
      video.src = url;
    }

    clearTimeout(play.loadGuard);
    play.loadGuard = setTimeout(function () {
      if (player !== play || play.started || play.ended || play.errorShown) return;
      showPlayerError('Видео долго не загружается. Проверьте подключение и нажмите «Повторить».');
    }, 30000);

    try {
      const p = video.play();
      if (p && typeof p.catch === 'function') {
        p.catch(function () {
          // Автозапуск мог быть отклонён — покажем большую кнопку Play
          if (player === play) updatePlayPauseUi();
        });
      }
    } catch (_e) { /* ... */ }
  }

  function togglePlay() {
    if (!player) return;
    if (video.paused) {
      if (player.ended) {
        player.ended = false;
        try { video.currentTime = 0; } catch (_e) { /* ... */ }
      }
      const p = video.play();
      if (p && typeof p.catch === 'function') p.catch(function () { /* ... */ });
    } else {
      video.pause();
    }
    bumpActivity();
  }

  function seekBy(delta) {
    if (!player || !player.started) return;
    const dur = isFinite(video.duration) ? video.duration : 0;
    if (!(dur > 0)) return;
    const next = Math.max(0, Math.min(dur - 0.5, video.currentTime + delta));
    try { video.currentTime = next; } catch (_e) { /* ... */ }
    showToast((delta < 0 ? '−' : '+') + Math.abs(delta) + ' с', 900);
    updateProgressUi();
  }

  function setVolume(v) {
    const val = Math.max(0, Math.min(1, Number(v) || 0));
    video.volume = val;
    video.muted = val === 0;
    updateVolumeUi();
  }

  function toggleMute() {
    video.muted = !video.muted;
    if (!video.muted && video.volume === 0) video.volume = 0.5;
    updateVolumeUi();
  }

  function updateVolumeUi() {
    const slider = $('volumeSlider');
    slider.value = video.muted ? 0 : video.volume;
    const vol = video.muted ? 0 : video.volume;
    $('muteBtn').textContent = vol === 0 ? '🔇' : (vol < 0.5 ? '🔉' : '🔊');
  }

  function updatePlayPauseUi() {
    const paused = !player || video.paused;
    $('playPauseBtn').textContent = paused ? '▶' : '❚❚';
    const showBig = !!player && paused && !player.loading && !player.errorShown &&
      $('playerLoading').classList.contains('hidden') &&
      $('playerError').classList.contains('hidden');
    const big = $('playerBigPlay');
    big.classList.toggle('hidden', !showBig);
    big.textContent = player && player.ended ? '↻' : '▶';
  }

  function toggleFullscreen() {
    const overlay = $('playerOverlay');
    if (!document.fullscreenElement) {
      const p = overlay.requestFullscreen ? overlay.requestFullscreen() : null;
      if (p && p.catch) p.catch(function () { /* ... */ });
    } else {
      document.exitFullscreen().catch(function () { /* ... */ });
    }
  }

  function bumpActivity() {
    const overlay = $('playerOverlay');
    overlay.classList.remove('idle');
    if (!player) return;
    clearTimeout(player.idleTimer);
    player.idleTimer = setTimeout(function () {
      if (player && !video.paused && $('playerError').classList.contains('hidden')) {
        overlay.classList.add('idle');
      }
    }, 3200);
  }

  function updateProgressUi() {
    const dur = isFinite(video.duration) && video.duration > 0 ? video.duration : 0;
    const cur = isFinite(video.currentTime) ? video.currentTime : 0;
    if (!seeking) {
      $('seekSlider').value = dur > 0 ? Math.round(cur / dur * 1000) : 0;
      $('seekPlayed').style.width = (dur > 0 ? Math.min(100, cur / dur * 100) : 0) + '%';
    }
    $('timeCurrent').textContent = fmtTime(cur);
    $('timeTotal').textContent = dur > 0 ? fmtTime(dur) : '--:--';

    let bufEnd = 0;
    try {
      for (let i = 0; i < video.buffered.length; i++) {
        if (video.buffered.start(i) <= cur + 0.5) bufEnd = Math.max(bufEnd, video.buffered.end(i));
      }
    } catch (_e) { /* ... */ }
    $('seekBuffered').style.width = dur > 0 ? Math.min(100, bufEnd / dur * 100) + '%' : '0%';

    if (!player) return;
    const showIntro = player.started && cur >= 5 && cur < 120 && dur > 300;
    $('skipIntroBtn').classList.toggle('hidden', !showIntro);

    const next = player.started && player.item.isSeries && player.plan
      ? P.nextEpisode(player.plan, player.season, player.episode)
      : null;
    player.nextEp = next;
    $('nextEpBtn').classList.toggle('hidden', !next);

    if (player.started && !player.ended && cur > 1 && Date.now() - player.lastSaveAt >= 5000) {
      saveProgressNow(player);
    }
  }

  function saveProgressNow(play, opts) {
    opts = opts || {};
    if (!play || !play.started) return;
    const dur = isFinite(video.duration) && video.duration > 0 ? video.duration : (Number(play.meta.totalDurationSeconds) || 0);
    let pos = opts.finished ? 0 : (isFinite(video.currentTime) ? video.currentTime : 0);
    if (!opts.finished && pos < 1) return;
    if (!opts.finished && dur > 0 && pos > dur - 5) pos = 0; // досмотрели почти до конца — в следующий раз с начала
    const data = Object.assign({}, play.meta, {
      lastPositionSeconds: pos,
      totalDurationSeconds: dur
    });
    S.saveProgress(data);
    S.scheduleSync();
    play.lastSaveAt = Date.now();
  }

  function handleEnded(play) {
    if (player !== play) return;
    const next = play.item.isSeries && play.plan ? P.nextEpisode(play.plan, play.season, play.episode) : null;
    if (next && autoplayNext()) {
      showToast('Следующая серия…', 1400);
      setTimeout(function () {
        if (player === play) playItem(play.item, next.season, next.episode, play.plan);
      }, 700);
      return;
    }
    updatePlayPauseUi();
  }

  function closePlayer() {
    const p = player;
    if (p) {
      if (p.started && !p.ended) saveProgressNow(p);
      clearTimeout(p.loadGuard);
      clearTimeout(p.idleTimer);
      destroyHls(p);
    }
    player = null;
    try {
      video.pause();
      video.removeAttribute('src');
      video.load();
    } catch (_e) { /* ... */ }
    $('playerOverlay').classList.add('hidden');
    $('playerOverlay').classList.remove('idle');
    if (document.fullscreenElement) {
      try { document.exitFullscreen(); } catch (_e) { /* ... */ }
    }
    if (ui.view === 'mylib') renderMyLib();
    if (ui.detail) renderDetail();
  }

  function switchToNextEpisode() {
    const p = player;
    if (!p || !p.nextEp) return;
    saveProgressNow(p);
    const next = p.nextEp;
    clearTimeout(p.loadGuard);
    clearTimeout(p.idleTimer);
    playItem(p.item, next.season, next.episode, p.plan);
  }

  function bindVideoEvents() {
    video.addEventListener('loadedmetadata', function () {
      const p = player;
      if (!p) return;
      hideLoading(p);
      if (!p.seekApplied) {
        p.seekApplied = true;
        const h = S.getHistoryItem(p.contentKey);
        const pos = h ? Number(h.lastPositionSeconds) || 0 : 0;
        const dur = isFinite(video.duration) && video.duration > 0 ? video.duration : 0;
        if (pos > 15 && (!dur || pos < dur - 20)) {
          try { video.currentTime = pos; } catch (_e) { /* ... */ }
          showToast('Продолжаем с ' + fmtTime(pos));
        }
      }
      updateProgressUi();
    });
    video.addEventListener('canplay', function () {
      if (player) hideLoading(player);
    });
    video.addEventListener('playing', function () {
      const p = player;
      if (!p) return;
      clearTimeout(p.loadGuard);
      p.started = true;
      p.loading = false;
      p.errorShown = false;
      $('playerError').classList.add('hidden');
      $('playerLoading').classList.add('hidden');
      if (p.ended && (isFinite(video.duration) ? video.currentTime < video.duration - 1 : true)) p.ended = false;
      updatePlayPauseUi();
      bumpActivity();
    });
    video.addEventListener('play', function () {
      if (player && player.ended && (!isFinite(video.duration) || video.currentTime < video.duration - 1)) player.ended = false;
      updatePlayPauseUi();
      bumpActivity();
    });
    video.addEventListener('pause', function () {
      if (player && player.started && !player.ended) saveProgressNow(player);
      updatePlayPauseUi();
      $('playerOverlay').classList.remove('idle');
    });
    video.addEventListener('waiting', function () {
      if (!player || !player.started || player.errorShown) return;
      // Короткая буферизация — показываем спиннер поверх видео
      $('playerLoadingText').textContent = 'Буферизация…';
      $('playerLoading').classList.remove('hidden');
    });
    video.addEventListener('timeupdate', function () {
      if (!player) return;
      if (!$('playerLoading').classList.contains('hidden') && player.started && !video.paused && video.readyState >= 3) {
        $('playerLoading').classList.add('hidden');
      }
      updateProgressUi();
    });
    video.addEventListener('progress', function () {
      if (player) updateProgressUi();
    });
    video.addEventListener('volumechange', updateVolumeUi);
    video.addEventListener('ended', function () {
      const p = player;
      if (!p || p.ended) return;
      p.ended = true;
      p.started = true;
      saveProgressNow(p, { finished: true });
      $('playerLoading').classList.add('hidden');
      handleEnded(p);
    });
    video.addEventListener('error', function () {
      const p = player;
      if (!p || p.errorShown) return;
      if (!p.started || (video.error && video.error.code === 2)) {
        showPlayerError('Ошибка воспроизведения видео. Нажмите «Повторить» или выберите другой тайтл.');
      }
    });
  }

  function bindPlayerControls() {
    $('playerBack').addEventListener('click', closePlayer);
    $('playerCloseBtn').addEventListener('click', closePlayer);
    $('playerRetryBtn').addEventListener('click', function () {
      if (player) startPlayback(player);
    });
    $('playerBigPlay').addEventListener('click', togglePlay);
    $('playPauseBtn').addEventListener('click', togglePlay);
    $('muteBtn').addEventListener('click', toggleMute);
    $('volumeSlider').addEventListener('input', function () {
      setVolume($('volumeSlider').value);
    });
    $('fullscreenBtn').addEventListener('click', toggleFullscreen);
    $('skipIntroBtn').addEventListener('click', function () {
      if (!player || !player.started) return;
      const dur = isFinite(video.duration) ? video.duration : 0;
      try { video.currentTime = Math.min(dur > 0 ? dur - 1 : video.currentTime + 85, video.currentTime + 85); } catch (_e) { /* ... */ }
      showToast('Интро пропущено', 1200);
    });
    $('nextEpBtn').addEventListener('click', switchToNextEpisode);

    const slider = $('seekSlider');
    slider.addEventListener('input', function () {
      seeking = true;
      const dur = isFinite(video.duration) && video.duration > 0 ? video.duration : 0;
      if (dur > 0) {
        const t = (Number(slider.value) / 1000) * dur;
        $('timeCurrent').textContent = fmtTime(t);
        $('seekPlayed').style.width = (Number(slider.value) / 10) + '%';
        try { video.currentTime = t; } catch (_e) { /* ... */ }
      }
    });
    slider.addEventListener('change', function () {
      seeking = false;
      updateProgressUi();
    });

    const overlay = $('playerOverlay');
    overlay.addEventListener('mousemove', bumpActivity);
    overlay.addEventListener('mousedown', bumpActivity);
    $('playerBottom').addEventListener('mouseenter', function () {
      if (player) { clearTimeout(player.idleTimer); overlay.classList.remove('idle'); }
    });
    $('playerBottom').addEventListener('mouseleave', bumpActivity);
  }

  // ---------------------------------------------------------------------------
  //  Клавиатура
  // ---------------------------------------------------------------------------

  function onKeyDown(event) {
    const tag = (event.target && event.target.tagName ? event.target.tagName : '').toLowerCase();
    const typing = tag === 'input' || tag === 'textarea';

    if (player && !typing) {
      switch (event.code) {
        case 'Space': event.preventDefault(); togglePlay(); break;
        case 'ArrowLeft': event.preventDefault(); seekBy(-10); break;
        case 'ArrowRight': event.preventDefault(); seekBy(10); break;
        case 'ArrowUp': event.preventDefault(); setVolume(video.volume + 0.05); showToast('Громкость ' + Math.round(video.volume * 100) + '%', 800); break;
        case 'ArrowDown': event.preventDefault(); setVolume(video.volume - 0.05); showToast('Громкость ' + Math.round(video.volume * 100) + '%', 800); break;
        case 'KeyM': toggleMute(); break;
        case 'KeyF': toggleFullscreen(); break;
        case 'Escape': event.preventDefault(); closePlayer(); break;
      }
      bumpActivity();
      return;
    }
    if (event.code === 'Escape' && ui.detail) {
      event.preventDefault();
      closeDetail();
    }
  }

  // ---------------------------------------------------------------------------
  //  Инициализация
  // ---------------------------------------------------------------------------

  function bindStaticEvents() {
    document.querySelectorAll('.nav-btn').forEach(function (btn) {
      btn.addEventListener('click', function () { setView(btn.dataset.view); });
    });
    $('brandHome').addEventListener('click', function () { setView('home'); });
    $('accountBadge').addEventListener('click', function () { setView('settings'); });

    $('categoryTabs').addEventListener('click', function (event) {
      const btn = event.target.closest('.cat-btn');
      if (!btn) return;
      ui.category = btn.dataset.category;
      document.querySelectorAll('.cat-btn').forEach(function (b) {
        b.classList.toggle('active', b === btn);
      });
      renderHome();
    });

    $('homeShelves').addEventListener('click', onCardClick);
    $('homeShelves').addEventListener('keydown', onCardKeydown);
    $('searchResults').addEventListener('click', onCardClick);
    $('searchResults').addEventListener('keydown', onCardKeydown);

    $('searchInput').addEventListener('input', onSearchInput);

    $('detailOverlay').addEventListener('click', onDetailClick);

    $('mylibList').addEventListener('click', onMyLibClick);

    bindVideoEvents();
    bindPlayerControls();

    document.addEventListener('keydown', onKeyDown);

    S.onChange(function (st) {
      updateAccountUi(st);
    });
    S.onHistoryChange(function () {
      if (ui.view === 'mylib') renderMyLib();
    });
    document.addEventListener('fullscreenchange', function () {
      // после выхода из полноэкранного режима возвращаем управление плееру
      if (!document.fullscreenElement) updatePlayPauseUi();
    });
  }

  function init() {
    if (window.ks && typeof window.ks.appInfo === 'function') {
      window.ks.appInfo().then(function (info) {
        if (info && info.platform) {
          // На macOS системный SF Pro доступен только через -apple-system (см. styles.css).
          document.documentElement.dataset.platform = info.platform;
        }
        if (info && info.appVersion) {
          appVersion = info.appVersion;
          if (ui.view === 'settings') renderSettings();
        }
      }).catch(function () { /* ... */ });
    }
    bindStaticEvents();
    setView('home');
    updateVolumeUi();
    // Автосинхронизация истории при запуске (если пользователь вошёл в аккаунт)
    setTimeout(function () { S.autoSync(); }, 500);
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
})();
