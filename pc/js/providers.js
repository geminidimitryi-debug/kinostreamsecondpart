// Источники KinoStream для ПК:
//  - встроенный каталог (data/catalog.js — сгенерирован из Android-версии MediaProvider.kt);
//  - поиск и серии аниме через AniLibria API v1 (HLS);
//  - фильмы и сериалы через datavex (Kinopoisk ID → HLS).
(function () {
  'use strict';

  const CFG = window.KSConfig;
  const MOBILE_UA = 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1';

  const catalog = window.KS_CATALOG || { movies: [], series: [], anime: [], shelves: { movies: [], series: [], anime: [] } };
  const byKey = new Map();
  const allCatalogItems = [];
  [catalog.movies, catalog.series, catalog.anime].forEach(function (list) {
    (list || []).forEach(function (item) {
      byKey.set(item.normalizedKey, item);
      allCatalogItems.push(item);
    });
  });
  // Результаты онлайн-поиска AniLibria тоже запоминаем, чтобы карточка из поиска открывалась по ключу.
  const remoteByKey = new Map();

  // ---------------------------------------------------------------------------
  //  Вспомогательное
  // ---------------------------------------------------------------------------

  function sleep(ms) {
    return new Promise(function (resolve) { setTimeout(resolve, ms); });
  }

  function norm(value) {
    return String(value == null ? '' : value).toLowerCase().replace(/ё/g, 'е').replace(/\s+/g, ' ').trim();
  }

  // Нормализация названия для сравнения: только буквы/цифры, без пунктуации.
  function normTitle(value) {
    return norm(value).replace(/[^0-9a-zа-я]+/g, ' ').trim();
  }

  function cleanStr(value) {
    if (value === null || value === undefined) return '';
    const s = String(value).trim();
    if (!s || s.toLowerCase() === 'null' || s.toLowerCase() === 'undefined') return '';
    return s;
  }

  function decodeEscapes(input) {
    return String(input == null ? '' : input)
      .replace(/\\u0026/gi, '&')
      .replace(/\\u003d/gi, '=')
      .replace(/\\u002f/gi, '/')
      .replace(/\\u003a/gi, ':')
      .replace(/\\\//g, '/')
      .replace(/&amp;/g, '&')
      .replace(/&quot;/g, '"')
      .replace(/&#x27;|&#39;/g, "'");
  }

  function buildAniLibriaImage(path) {
    const p = cleanStr(path);
    if (!p) return null;
    if (/^https?:\/\//i.test(p)) return p;
    return CFG.ANILIBRIA_IMAGE_BASE + (p.charAt(0) === '/' ? p : '/' + p);
  }

  function extractKinopoiskIdFromPoster(poster) {
    const m = /\/kp\/(\d+)\.jpg/i.exec(String(poster || ''));
    return m ? Number(m[1]) : null;
  }

  // ---------------------------------------------------------------------------
  //  Каталог
  // ---------------------------------------------------------------------------

  function getShelves(category) {
    const raw = (catalog.shelves && catalog.shelves[category]) || [];
    return raw.map(function (shelf) {
      return {
        id: shelf.id,
        title: shelf.title,
        items: shelf.items.map(function (key) { return byKey.get(key); }).filter(Boolean)
      };
    }).filter(function (shelf) { return shelf.items.length > 0; });
  }

  function getItem(key) {
    return byKey.get(key) || remoteByKey.get(key) || null;
  }

  // Ищет тайтл встроенного каталога по названию/оригинальному названию и году.
  // Нужно для записей истории с других устройств (например, tvmaze_78665 → «Декстер: Воскрешение»).
  function findCatalogMatchByMeta(title, originalTitle, year, isSeries) {
    const wanted = [normTitle(title), normTitle(originalTitle)].filter(Boolean);
    if (!wanted.length) return null;
    const y = String(year == null ? '' : year).trim();
    const hasYear = !!y && y !== '—';
    const wantSeries = typeof isSeries === 'boolean' ? isSeries : null;
    let best = null;
    let bestScore = 0;
    allCatalogItems.forEach(function (item) {
      const itemTitles = [normTitle(item.title), normTitle(item.originalTitle)].filter(Boolean);
      let matched = false;
      for (let i = 0; i < wanted.length; i++) {
        if (itemTitles.indexOf(wanted[i]) >= 0) { matched = true; break; }
      }
      if (!matched) return;
      const iy = String(item.year == null ? '' : item.year).trim();
      let score = 10;
      if (hasYear && iy && iy !== '—') {
        if (y !== iy) return;
        score += 5;
      }
      if (wantSeries !== null && !!item.isSeries === wantSeries) score += 3;
      if (String(item.normalizedKey || '').indexOf('builtin_') === 0) score += 2;
      if (score > bestScore) { bestScore = score; best = item; }
    });
    return best;
  }

  // ---------------------------------------------------------------------------
  //  Связанные тайтлы (франшизы/циклы): ручные группы + авто по префиксу названия
  // ---------------------------------------------------------------------------

  const RELATED_SEPARATORS = [':', ' - ', ' — ', ' – ', '. ', ' ('];
  const RELATED_MANUAL_GROUPS = [
    ['builtin_s3', 'builtin_s216', 'builtin_s217', 'builtin_s236'],
    ['builtin_a19', 'builtin_a43'],
    ['builtin_m43', 'builtin_m44', 'builtin_m45', 'builtin_m46', 'builtin_m47', 'builtin_m48', 'builtin_m49', 'builtin_m50'],
    ['builtin_m51', 'builtin_m52', 'builtin_m53', 'builtin_m54', 'builtin_m55', 'builtin_m56', 'builtin_m57', 'builtin_m58', 'builtin_m59', 'builtin_m60', 'builtin_m61'],
    ['builtin_m65', 'builtin_m66', 'builtin_m67', 'builtin_m68', 'builtin_m69', 'builtin_m70'],
    ['builtin_m26', 'builtin_m208', 'builtin_m209', 'builtin_m210'],
    ['builtin_m85', 'builtin_m86', 'builtin_m87', 'builtin_m88', 'builtin_m89', 'builtin_m90', 'builtin_m91', 'builtin_m92', 'builtin_m93', 'builtin_m94'],
    ['builtin_m244', 'builtin_m277', 'builtin_m278'],
    ['builtin_m175', 'builtin_m176', 'builtin_m177', 'builtin_m178', 'builtin_m179'],
    ['builtin_m167', 'builtin_m168', 'builtin_m169', 'builtin_m170', 'builtin_m171', 'builtin_m172', 'builtin_m173', 'builtin_m174'],
    ['builtin_m79', 'builtin_m80', 'builtin_m81', 'builtin_m82', 'builtin_m83', 'builtin_m84'],
    ['builtin_m17', 'builtin_m156', 'builtin_m157'],
    ['builtin_m158', 'builtin_m159', 'builtin_m160', 'builtin_m161'],
    ['builtin_m200', 'builtin_m201', 'builtin_m202', 'builtin_m203', 'builtin_m204', 'builtin_m205', 'builtin_m206', 'builtin_m207'],
    ['builtin_m193', 'builtin_m194', 'builtin_m195', 'builtin_m196', 'builtin_m197', 'builtin_m198', 'builtin_m199'],
    ['builtin_m74', 'builtin_m75', 'builtin_m76', 'builtin_m77', 'builtin_m78'],
    ['builtin_m263', 'builtin_m274']
  ];

  function titlePrefix(title) {
    const t = norm(title);
    let cut = -1;
    for (let i = 0; i < RELATED_SEPARATORS.length; i++) {
      const pos = t.indexOf(RELATED_SEPARATORS[i]);
      if (pos > 0 && (cut < 0 || pos < cut)) cut = pos;
    }
    if (cut < 0) return { prefix: t, hasSub: false };
    return { prefix: t.slice(0, cut).replace(/[\s.\-—–]+$/g, '').trim(), hasSub: true };
  }

  function getRelated(item) {
    if (!item) return [];
    const key = item.normalizedKey;
    // Для записи истории с чужим ключом (например, tvmaze_78665) берём её тайтл из каталога.
    const self = byKey.get(key) || findCatalogMatchByMeta(item.title, item.originalTitle, item.year, typeof item.isSeries === 'boolean' ? item.isSeries : null);
    const selfKey = self ? self.normalizedKey : key;
    const selfTitle = self ? self.title : item.title;
    const found = new Map();
    RELATED_MANUAL_GROUPS.forEach(function (group) {
      if (group.indexOf(selfKey) < 0) return;
      group.forEach(function (k) {
        const it = byKey.get(k);
        if (it && it.normalizedKey !== selfKey) found.set(it.normalizedKey, it);
      });
    });
    const base = titlePrefix(selfTitle);
    if (base.prefix && base.prefix.length >= 4) {
      allCatalogItems.forEach(function (other) {
        if (other.normalizedKey === selfKey || found.has(other.normalizedKey)) return;
        const op = titlePrefix(other.title);
        if (!op.prefix || op.prefix !== base.prefix) return;
        if (base.hasSub) {
          if (op.hasSub || norm(other.title) === base.prefix) found.set(other.normalizedKey, other);
        } else if (op.hasSub) {
          found.set(other.normalizedKey, other);
        }
      });
    }
    return Array.from(found.values()).sort(function (a, b) {
      const ya = parseInt(a.year, 10) || 0;
      const yb = parseInt(b.year, 10) || 0;
      if (ya !== yb) return ya - yb;
      return String(a.title).localeCompare(String(b.title), 'ru');
    });
  }

  function searchLocal(query) {
    const nq = norm(query);
    if (!nq) return [];
    const terms = nq.split(' ').filter(Boolean);
    const scored = [];
    byKey.forEach(function (item) {
      if (isBlockedDeathNoteMovieItem(item)) return;
      const hay = norm([item.title, item.originalTitle, item.year, item.genre].join(' '));
      if (!terms.every(function (t) { return hay.indexOf(t) >= 0; })) return;
      const title = norm(item.title);
      let score = 0;
      if (title === nq) score += 100;
      else if (title.indexOf(nq) === 0) score += 60;
      else if (title.indexOf(nq) >= 0) score += 40;
      score += (Number(item.rating) || 0);
      scored.push({ item: item, score: score });
    });
    scored.sort(function (a, b) { return b.score - a.score; });
    return scored.map(function (x) { return x.item; });
  }

  // ---------------------------------------------------------------------------
  //  AniLibria API v1
  // ---------------------------------------------------------------------------

  function isBlockedDeathNoteRelease(rel) {
    if (!rel) return false;
    const id = Number(rel.id) || 0;
    const n = rel.name || {};
    const text = norm((n.main || '') + ' ' + (n.english || ''));
    if (id === 5158) return true;
    if (text.indexOf('тетрадь смерти') >= 0 || text.indexOf('death note') >= 0) {
      const tval = (rel.type && rel.type.value ? String(rel.type.value) : '').toUpperCase();
      if (tval === 'MOVIE' || !(Number(rel.episodes_total) > 1)) return true;
    }
    return false;
  }

  function isBlockedDeathNoteMovieItem(item) {
    if (!item) return false;
    if (item.normalizedKey === 'anilibria_5158') return true;
    const text = norm((item.title || '') + ' ' + (item.originalTitle || ''));
    if (text.indexOf('тетрадь смерти') >= 0 || text.indexOf('death note') >= 0) {
      return !item.isSeries;
    }
    return false;
  }

  function mapAniLibriaRelease(rel) {
    if (isBlockedDeathNoteRelease(rel)) return null;
    const id = Number(rel && rel.id) || 0;
    if (!id) return null;
    const key = 'anilibria_' + id;
    const nameObj = rel.name || {};
    const mainName = cleanStr(nameObj.main);
    const engName = cleanStr(nameObj.english);
    const title = mainName || engName || 'Аниме';
    const orig = engName || title;
    const year = rel.year ? String(rel.year) : '—';
    const epCount = Number(rel.episodes_total) > 0 ? Number(rel.episodes_total) : 12;
    const genreNames = Array.isArray(rel.genres)
      ? rel.genres.map(function (g) { return cleanStr(g && g.name).toLowerCase(); }).filter(Boolean)
      : [];
    const genreStr = genreNames.length ? genreNames.join(', ') : 'аниме';
    const posterObj = rel.poster || {};
    const opt = posterObj.optimized || {};
    const posterPath = cleanStr(opt.src) || cleanStr(opt.preview) || cleanStr(opt.thumbnail) ||
      cleanStr(posterObj.src) || cleanStr(posterObj.preview) || cleanStr(posterObj.thumbnail);
    const shikimoriId = rel.shikimori && Number(rel.shikimori.id) > 0 ? Number(rel.shikimori.id) : null;
    const posterURL = buildAniLibriaImage(posterPath) || (shikimoriId ? 'https://shikimori.io/system/animes/original/' + shikimoriId + '.jpg' : null);
    return {
      id: key,
      normalizedKey: key,
      aniLibriaId: id,
      shikimoriId: shikimoriId,
      providerName: 'Аниме',
      title: title,
      originalTitle: orig,
      year: year,
      rating: 8.3,
      genre: genreStr,
      description: cleanStr(rel.description) || ('Аниме-сериал (' + epCount + ' серий).'),
      isSeries: epCount !== 1,
      isAnime: true,
      episodeCount: epCount,
      posterURL: posterURL,
      backdropURL: posterURL,
      pageURL: 'https://anilibria.top'
    };
  }

  async function searchAniLibriaRaw(query) {
    const res = await window.KSBridge.fetchJson(
      CFG.ANILIBRIA_API + '/app/search/releases?query=' + encodeURIComponent(query),
      { headers: { 'Accept': 'application/json', 'User-Agent': MOBILE_UA }, timeoutMs: 15000 }
    );
    return res.ok && Array.isArray(res.data) ? res.data : [];
  }

  async function searchAniLibria(query) {
    try {
      const list = await searchAniLibriaRaw(query);
      const items = list.map(mapAniLibriaRelease).filter(Boolean);
      items.forEach(function (item) { remoteByKey.set(item.normalizedKey, item); });
      return items;
    } catch (_e) {
      return [];
    }
  }

  async function searchAll(query) {
    const q = String(query || '').trim();
    if (!q) return [];
    const local = searchLocal(q);
    let remote = [];
    if (q.length >= 2) remote = await searchAniLibria(q);
    // Не дублируем тайтлы, которые уже есть в локальном каталоге (то же название или тот же ID Shikimori).
    const seenKeys = new Set(local.map(function (i) { return i.normalizedKey; }));
    const seenTitles = new Set(local.map(function (i) { return norm(i.title); }));
    const seenShiki = new Set(local.map(function (i) { return i.shikimoriId; }).filter(Boolean));
    return local.concat(remote.filter(function (i) {
      if (isBlockedDeathNoteMovieItem(i)) return false;
      if (seenKeys.has(i.normalizedKey)) return false;
      if (seenTitles.has(norm(i.title))) return false;
      if (i.shikimoriId && seenShiki.has(i.shikimoriId)) return false;
      return true;
    }));
  }

  const aniEpisodesCache = new Map(); // releaseId -> { ts, episodes }

  async function fetchAniLibriaEpisodes(releaseId, force) {
    const cached = aniEpisodesCache.get(releaseId);
    if (!force && cached && Date.now() - cached.ts < 10 * 60 * 1000) return cached.episodes;
    const res = await window.KSBridge.fetchJson(CFG.ANILIBRIA_API + '/anime/releases/' + releaseId, {
      headers: { 'Accept': 'application/json', 'User-Agent': MOBILE_UA },
      timeoutMs: 20000
    });
    if (!res.ok || !res.data) throw new Error('AniLibria не ответила на запрос серий');
    const detail = res.data;
    const rawEps = Array.isArray(detail.episodes) ? detail.episodes : [];
    const out = [];
    rawEps.forEach(function (ep, idx) {
      if (!ep) return;
      const ord = ep.ordinal !== null && ep.ordinal !== undefined ? Math.round(Number(ep.ordinal)) : null;
      const sort = ep.sort_order !== null && ep.sort_order !== undefined ? Number(ep.sort_order) : null;
      const num = ord !== null && !isNaN(ord) ? ord : (sort !== null && !isNaN(sort) ? sort : idx + 1);
      if (!(num > 0)) return;
      const name = cleanStr(ep.name) || ('Серия ' + num);
      const durationSec = Number(ep.duration) > 0 ? Number(ep.duration) : 1440;
      const qualities = [];
      if (cleanStr(ep.hls_1080)) qualities.push({ label: '1080p', height: 1080, url: cleanStr(ep.hls_1080) });
      if (cleanStr(ep.hls_720)) qualities.push({ label: '720p', height: 720, url: cleanStr(ep.hls_720) });
      if (cleanStr(ep.hls_480)) qualities.push({ label: '480p', height: 480, url: cleanStr(ep.hls_480) });
      const hls = qualities.length ? qualities[0].url : '';
      out.push({ number: num, name: name, durationSec: durationSec, hls: hls, qualities: qualities, sortOrder: sort !== null && !isNaN(sort) ? sort : idx });
    });
    out.sort(function (a, b) {
      if (a.number !== b.number) return a.number - b.number;
      return a.sortOrder - b.sortOrder;
    });
    // убираем возможные дубли номеров (оставляем первый с потоком)
    const seen = new Set();
    const unique = [];
    out.forEach(function (ep) {
      if (seen.has(ep.number)) return;
      seen.add(ep.number);
      unique.push(ep);
    });

    // Полнометражные аниме-фильмы: серий нет, есть объект movie с HLS
    if (!unique.length && detail.movie) {
      const mv = detail.movie;
      const hls = cleanStr(mv.hls_1080) || cleanStr(mv.hls_720) || cleanStr(mv.hls_480);
      if (hls) {
        unique.push({ number: 1, name: cleanStr(mv.name) || 'Фильм', durationSec: Number(mv.duration) > 0 ? Number(mv.duration) : 5400, hls: hls, sortOrder: 0 });
      }
    }

    aniEpisodesCache.set(releaseId, { ts: Date.now(), episodes: unique });
    return unique;
  }

  async function findAniLibriaRelease(item, force) {
    const key = String(item.normalizedKey || '');
    const fromKey = /^anilibria_(\d+)$/.exec(key);
    if (fromKey) return Number(fromKey[1]);
    if (item.aniLibriaId) return Number(item.aniLibriaId);

    const queries = [item.title, item.originalTitle].map(function (q) { return String(q || '').trim(); }).filter(Boolean);
    for (let qi = 0; qi < queries.length; qi++) {
      const q = queries[qi];
      let list;
      try {
        list = await searchAniLibriaRaw(q);
      } catch (_e) {
        continue;
      }
      if (!list.length) continue;
      const filteredList = list.filter(function (r) {
        if (isBlockedDeathNoteRelease(r)) return false;
        const isMovie = r.type && String(r.type.value || '').toUpperCase() === 'MOVIE';
        if (item.isSeries && Number(item.episodeCount) > 1 && isMovie) return false;
        return true;
      });
      if (!filteredList.length) continue;
      const pool = filteredList;
      if (item.shikimoriId) {
        const byShiki = pool.find(function (r) {
          return r && r.shikimori && Number(r.shikimori.id) === Number(item.shikimoriId);
        });
        if (byShiki) return Number(byShiki.id);
      }
      const nq = norm(q);
      const exact = pool.find(function (r) {
        const n = (r && r.name) || {};
        return norm(n.main) === nq || norm(n.english) === nq;
      });
      if (exact) return Number(exact.id);
      const partial = pool.find(function (r) {
        const n = (r && r.name) || {};
        const a = norm(n.main);
        const b = norm(n.english);
        return (a && (a.indexOf(nq) >= 0 || nq.indexOf(a) >= 0 && a.length >= 4)) ||
          (b && (b.indexOf(nq) >= 0 || nq.indexOf(b) >= 0 && b.length >= 4));
      });
      if (partial) return Number(partial.id);
      // Не возвращаем случайный релиз с другого аниме (например, «Тетрадь дружбы Нацумэ» вместо «Тетрадь смерти»).
    }
    return null;
  }

  const DESKTOP_UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  // ---------------------------------------------------------------------------
  //  Collaps / datavex (зеркала по Kinopoisk ID → HLS)
  // ---------------------------------------------------------------------------

  const embedCache = new Map(); // url -> { ts, html }
  const datavexSeasonsCache = new Map(); // kpId -> { ts, data }
  let collapsCooldownUntil = 0;

  function collapsBases() {
    if (Array.isArray(CFG.COLLAPS_BASES) && CFG.COLLAPS_BASES.length) return CFG.COLLAPS_BASES;
    return [CFG.DATA_VEX_BASE || 'https://api.kinogram.best/embed/kp/'];
  }

  function buildCollapsUrl(base, kpId, isSeries, season, episode) {
    let url = base + kpId + '?theme=2';
    if (isSeries) url += '&season=' + encodeURIComponent(season) + '&episode=' + encodeURIComponent(episode);
    return url + '&sharing=false&fullscreenTitleOnly=true&noPreview=true';
  }

  function datavexEmbedUrl(kpId, isSeries, season, episode) {
    return buildCollapsUrl(collapsBases()[0], kpId, isSeries, season, episode);
  }

  function isValidCollapsHtml(text) {
    if (!text || text.length < 500) return false;
    return text.indexOf('makePlayer') >= 0 || text.indexOf('playlist:') >= 0 || /\.m3u8/i.test(text);
  }

  async function fetchCollapsHtmlDirect(url) {
    const cached = embedCache.get(url);
    if (cached && Date.now() - cached.ts < 4 * 60 * 1000) return cached.html;
    const res = await window.KSBridge.fetchText(url, {
      headers: {
        'User-Agent': MOBILE_UA,
        'Accept-Language': 'ru-RU,ru;q=0.9,en;q=0.8',
        'Referer': url
      },
      timeoutMs: 6000
    });
    if (res.ok && isValidCollapsHtml(res.text)) {
      collapsCooldownUntil = 0;
      embedCache.set(url, { ts: Date.now(), html: res.text });
      return res.text;
    }
    const err = new Error('HTTP ' + (res.status || 0));
    err.status = res.status || 0;
    throw err;
  }

  async function fetchDatavexHtml(kpId, isSeries, season, episode) {
    const primaryUrl = datavexEmbedUrl(kpId, isSeries, season, episode);
    const cachedPrimary = embedCache.get(primaryUrl);
    if (cachedPrimary && Date.now() - cachedPrimary.ts < 4 * 60 * 1000) return cachedPrimary.html;

    if (Date.now() < collapsCooldownUntil) {
      throw new Error('Зеркала Collaps временно ограничивают запросы.');
    }

    const bases = collapsBases();
    let lastStatus = 0;
    let rateLimitedAll = true;
    let consecutive422 = 0;
    for (let i = 0; i < bases.length; i++) {
      const url = buildCollapsUrl(bases[i], kpId, isSeries, season, episode);
      try {
        const html = await fetchCollapsHtmlDirect(url);
        embedCache.set(primaryUrl, { ts: Date.now(), html: html });
        return html;
      } catch (e) {
        lastStatus = e.status || 0;
        if (lastStatus === 422 || lastStatus === 429) consecutive422++;
        if (lastStatus !== 422 && lastStatus !== 429 && lastStatus !== 503) rateLimitedAll = false;
        if (consecutive422 >= 2) break;
      }
    }
    if (rateLimitedAll && lastStatus) {
      collapsCooldownUntil = Date.now() + 90 * 1000;
    }
    throw new Error('Сервер видео (Collaps) не ответил' + (lastStatus ? ' (код ' + lastStatus + ')' : '') + '.');
  }

  function extractDatavexSeasonsJson(html) {
    const playlistIdx = html.indexOf('playlist:');
    if (playlistIdx < 0) return null;
    const seasonsIdx = html.indexOf('seasons:', playlistIdx);
    if (seasonsIdx < 0) return null;
    const open = html.indexOf('[', seasonsIdx);
    if (open < 0) return null;
    let depth = 0;
    let inStr = false;
    let esc = false;
    for (let i = open; i < html.length; i++) {
      const ch = html.charAt(i);
      if (inStr) {
        if (esc) esc = false;
        else if (ch === '\\') esc = true;
        else if (ch === '"') inStr = false;
      } else if (ch === '"') {
        inStr = true;
      } else if (ch === '[') {
        depth++;
      } else if (ch === ']') {
        depth--;
        if (depth === 0) return html.slice(open, i + 1);
      }
    }
    return null;
  }

  function parseDatavexSeasons(html) {
    const json = extractDatavexSeasonsJson(html);
    if (!json) return null;
    try {
      const arr = JSON.parse(json);
      return Array.isArray(arr) ? arr : null;
    } catch (_e) {
      try {
        const fixed = json.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f]/g, ' ');
        const arr = JSON.parse(fixed);
        return Array.isArray(arr) ? arr : null;
      } catch (_e2) {
        return null;
      }
    }
  }

  function selectDatavexStream(seasons, season, episode) {
    if (!Array.isArray(seasons)) return null;
    const sObj = seasons.find(function (s) {
      return s && (Number(s.season) === Number(season) || String(s.season) === String(season));
    });
    if (!sObj || !Array.isArray(sObj.episodes) || !sObj.episodes.length) return null;
    const epNum = Number(episode);
    let eObj = sObj.episodes.find(function (e) {
      return e && (Number(e.episode) === epNum || String(e.episode) === String(episode));
    });
    // Некоторые сериалы (напр. «Кухня») имеют сквозную нумерацию (2 сезон: 21..40),
    // а из истории/резервного плана может прийти 1..20 внутри сезона.
    if (!eObj && epNum >= 1) {
      const sorted = sObj.episodes.slice().sort(function (a, b) { return (Number(a && a.episode) || 0) - (Number(b && b.episode) || 0); });
      const firstEp = Number(sorted[0] && sorted[0].episode) || 0;
      if (firstEp > 1 && epNum <= sorted.length) {
        eObj = sorted[epNum - 1];
      }
    }
    if (!eObj) return null;
    const cleaned = decodeEscapes(cleanStr(eObj.hls)).trim();
    return /^https?:\/\//i.test(cleaned) ? cleaned : null;
  }

  // Запасной вариант (фильмы без массива seasons): ищем master.m3u8 / mp4 прямо в HTML.
  function extractFallbackStreams(html) {
    const text = decodeEscapes(html);
    const found = [];
    const seen = new Set();
    function add(url) {
      const cleaned = String(url || '').trim().replace(/[)\]},;]+$/, '');
      if (!/^https?:\/\//i.test(cleaned) || seen.has(cleaned)) return;
      if (/(vast|vmap|vpaid|advert|\/ads?\/|preroll|midroll|postroll|trailer|preview|sprite|thumb)/i.test(cleaned)) return;
      seen.add(cleaned);
      found.push(cleaned);
    }
    const m3u8Re = /https?:\/\/[^"'\s<>\\]+?\.m3u8(?:\?[^"'\s<>\\]*)?/gi;
    let m;
    while ((m = m3u8Re.exec(text)) !== null) add(m[0]);
    const mp4Re = /https?:\/\/[^"'\s<>\\]+?\.mp4(?=["'\s<>\\,]|$)/gi;
    while ((m = mp4Re.exec(text)) !== null) add(m[0]);
    const hls = found.filter(function (u) { return /\.m3u8(\?|$)/i.test(u); });
    const mp4 = found.filter(function (u) { return /\.mp4(\?|$)/i.test(u); });
    return hls.concat(mp4);
  }

  async function verifyHls(url) {
    if (!url || !/^https?:\/\//i.test(url)) return false;
    const res = await window.KSBridge.fetchText(url, {
      headers: { 'User-Agent': MOBILE_UA, 'Accept': '*/*', 'Range': 'bytes=0-65535' },
      timeoutMs: 10000
    });
    return (res.ok || res.status === 206) && /#EXTM3U/i.test(res.text.slice(0, 4096));
  }

  async function resolveCollapsFromHtml(html, isSeries, season, episode) {
    const seasons = parseDatavexSeasons(html);
    if (seasons) {
      const url = selectDatavexStream(seasons, season, episode);
      if (url) {
        const ok = await verifyHls(url);
        if (ok) return { url: url, sourceName: 'Collaps (HLS)', isHls: true };
      }
      if (isSeries) return null;
    }
    const candidates = extractFallbackStreams(html);
    for (let i = 0; i < Math.min(candidates.length, 5); i++) {
      const cand = candidates[i];
      if (/\.m3u8(\?|$)/i.test(cand)) {
        const ok = await verifyHls(cand);
        if (ok) return { url: cand, sourceName: 'Collaps (HLS)', isHls: true };
      } else if (/\.mp4(\?|$)/i.test(cand)) {
        return { url: cand, sourceName: 'Collaps (MP4)', isHls: false };
      }
    }
    return null;
  }

  async function resolveDatavex(kpId, isSeries, season, episode) {
    const html = await fetchDatavexHtml(kpId, isSeries, season, episode);
    const res = await resolveCollapsFromHtml(html, isSeries, season, episode);
    if (res) return res;
    if (isSeries) {
      throw new Error('В источнике нет серии ' + episode + ' (сезон ' + season + ').');
    }
    throw new Error('Не удалось найти видеопоток для этого тайтла.');
  }

  async function resolveCollapsUrl(iframeUrl, isSeries, season, episode) {
    if (!iframeUrl || Date.now() < collapsCooldownUntil) return null;
    const targets = [iframeUrl];
    const kinogramMirror = String(iframeUrl).replace(/https?:\/\/[^\/]+/i, 'https://api.kinogram.best');
    if (kinogramMirror !== iframeUrl) targets.unshift(kinogramMirror);
    for (let i = 0; i < targets.length; i++) {
      let u = targets[i];
      if (isSeries) {
        u += (u.indexOf('?') >= 0 ? '&' : '?') + 'season=' + encodeURIComponent(season) + '&episode=' + encodeURIComponent(episode);
      }
      try {
        const html = await fetchCollapsHtmlDirect(u);
        const out = await resolveCollapsFromHtml(html, isSeries, season, episode);
        if (out) return out;
      } catch (_e) {}
    }
    return null;
  }

  async function fetchDatavexSeasons(kpId) {
    const cached = datavexSeasonsCache.get(kpId);
    if (cached && Date.now() - cached.ts < 10 * 60 * 1000) return cached.data;
    const html = await fetchDatavexHtml(kpId, true, 1, 1);
    const raw = parseDatavexSeasons(html);
    if (!raw) return null;
    const seasons = raw.map(function (s) {
      const seasonNum = Number(s && s.season);
      const eps = Array.isArray(s && s.episodes) ? s.episodes : [];
      return {
        season: seasonNum,
        episodes: eps.map(function (e) {
          const epNum = Number(e && e.episode);
          const title = cleanStr(e && e.title) || ('Серия ' + epNum);
          return { episode: epNum, title: title };
        }).filter(function (e) { return e.episode > 0; }).sort(function (a, b) { return a.episode - b.episode; })
      };
    }).filter(function (s) { return s.season > 0 && s.episodes.length > 0; }).sort(function (a, b) { return a.season - b.season; });
    const data = seasons.length ? seasons : null;
    datavexSeasonsCache.set(kpId, { ts: Date.now(), data: data });
    return data;
  }

  // ---------------------------------------------------------------------------
  //  Kinobox (fbphdplay.top / api.kinobox.tv) → Veoveo + Turbo + Collaps
  // ---------------------------------------------------------------------------

  const kinoboxCache = new Map(); // kpId -> { ts, players }
  const kinoboxInFlight = new Map(); // kpId -> Promise
  const veoveoCache = new Map(); // iframeUrl -> { ts, episodes }
  const veoveoInFlight = new Map(); // iframeUrl -> Promise
  const turboCache = new Map(); // iframeUrl -> { ts, data }
  const turboInFlight = new Map(); // iframeUrl -> Promise
  let kinoboxCooldownUntil = 0;

  function kinoboxBases() {
    if (Array.isArray(CFG.KINOBOX_BASES) && CFG.KINOBOX_BASES.length) return CFG.KINOBOX_BASES;
    return ['https://fbphdplay.top/api/players', 'https://api.kinobox.tv/api/players'];
  }

  async function fetchKinoboxPlayers(kpId) {
    if (!kpId) return [];
    const cached = kinoboxCache.get(kpId);
    if (cached && Date.now() - cached.ts < 15 * 60 * 1000) return cached.players;
    // Если оба домена Kinobox недавно не отвечали — не ждём таймаут на каждом открытии фильма.
    if (Date.now() < kinoboxCooldownUntil) return [];
    if (kinoboxInFlight.has(kpId)) return kinoboxInFlight.get(kpId);

    const promise = (async function () {
      const bases = kinoboxBases();
      let allNetworkFailed = true;
      for (let i = 0; i < bases.length; i++) {
        const base = bases[i];
        const url = base + (base.indexOf('?') >= 0 ? '&' : '?') + 'kinopoisk=' + encodeURIComponent(kpId);
        try {
          const res = await window.KSBridge.fetchJson(url, {
            headers: {
              'User-Agent': DESKTOP_UA,
              'Accept': 'application/json',
              'Referer': 'https://fbphdplay.top/'
            },
            timeoutMs: 4500
          });
          if (res && res.status) allNetworkFailed = false;
          const list = res.ok && res.data && Array.isArray(res.data.data) ? res.data.data : null;
          if (list && list.length) {
            const valid = list.filter(function (p) { return p && p.iframeUrl; });
            if (valid.length) {
              kinoboxCooldownUntil = 0;
              kinoboxCache.set(kpId, { ts: Date.now(), players: valid });
              return valid;
            }
          }
        } catch (_e) {}
      }
      if (allNetworkFailed) {
        kinoboxCooldownUntil = Date.now() + 180 * 1000;
      }
      return [];
    })();

    kinoboxInFlight.set(kpId, promise);
    try {
      return await promise;
    } finally {
      kinoboxInFlight.delete(kpId);
    }
  }

  function sliceBalancedBraces(text, fromIdx) {
    const start = text.indexOf('{', fromIdx);
    if (start < 0) return null;
    let depth = 0;
    let inStr = false;
    let qChar = '';
    let esc = false;
    for (let i = start; i < text.length; i++) {
      const ch = text.charAt(i);
      if (inStr) {
        if (esc) esc = false;
        else if (ch === '\\') esc = true;
        else if (ch === qChar) inStr = false;
      } else if (ch === '"' || ch === "'") {
        inStr = true;
        qChar = ch;
      } else if (ch === '{') {
        depth++;
      } else if (ch === '}') {
        depth--;
        if (depth === 0) return text.slice(start, i + 1);
      }
    }
    return null;
  }

  function parseVeoveoConfig(html) {
    const baseMatch = /window\.ENV_BASE_URL\s*=\s*['"]([^'"]+)['"]/i.exec(html);
    if (!baseMatch) return null;
    const headers = {};
    const headersAt = html.indexOf('window.REQUEST_HEADERS');
    if (headersAt >= 0) {
      const raw = sliceBalancedBraces(html, headersAt);
      if (raw) {
        let parsed = null;
        try { parsed = JSON.parse(raw); } catch (_e) {
          try {
            const jsonified = raw
              .replace(/'([^'\\]*(?:\\.[^'\\]*)*)'/g, function (_m, inner) {
                return '"' + inner.replace(/"/g, '\\"') + '"';
              })
              .replace(/,\s*}/g, '}');
            parsed = JSON.parse(jsonified);
          } catch (_e2) { parsed = null; }
        }
        if (parsed && typeof parsed === 'object') {
          Object.keys(parsed).forEach(function (k) {
            if (typeof parsed[k] === 'string') headers[k] = parsed[k];
          });
        }
      }
    }
    return { base: baseMatch[1].replace(/\/+$/, ''), headers: headers };
  }

  async function fetchVeoveoEpisodes(iframeUrl) {
    const cached = veoveoCache.get(iframeUrl);
    if (cached && Date.now() - cached.ts < 15 * 60 * 1000) return cached.episodes;
    if (veoveoInFlight.has(iframeUrl)) return veoveoInFlight.get(iframeUrl);

    const promise = (async function () {
      const res = await window.KSBridge.fetchText(iframeUrl, {
        headers: { 'User-Agent': DESKTOP_UA, 'Referer': 'https://fbphdplay.top/' },
        timeoutMs: 12000
      });
      if (!res.ok || !res.text) return null;
      const cfg = parseVeoveoConfig(res.text);
      if (!cfg || !cfg.base) return null;
      let movieId = '';
      let origin = 'https://kurolesya.link';
      try {
        const u = new URL(res.url || iframeUrl);
        movieId = u.searchParams.get('movie_id') || '';
        origin = u.origin || origin;
      } catch (_e) {}
      if (!movieId) {
        try { movieId = new URL(iframeUrl).searchParams.get('movie_id') || ''; } catch (_e) {}
      }
      if (!movieId) return null;
      const epUrl = cfg.base + '/catalog-api/episodes?content-id=' + encodeURIComponent(movieId);
      const epRes = await window.KSBridge.fetchJson(epUrl, {
        headers: Object.assign({}, cfg.headers, {
          'User-Agent': DESKTOP_UA,
          'Accept': 'application/json',
          'Referer': origin + '/',
          'Origin': origin
        }),
        timeoutMs: 12000
      });
      if (!epRes.ok || !Array.isArray(epRes.data) || !epRes.data.length) return null;
      veoveoCache.set(iframeUrl, { ts: Date.now(), episodes: epRes.data });
      return epRes.data;
    })();

    veoveoInFlight.set(iframeUrl, promise);
    try {
      return await promise;
    } finally {
      veoveoInFlight.delete(iframeUrl);
    }
  }

  function scoreRussianTrackName(name, isForeign) {
    const s = cleanStr(name);
    const low = norm(s);
    if (!s) return 0;
    if (/\((?:ukr|ua)\)|\bукр\b|\bбагатог/i.test(s)) return -200;
    if (/\((?:de|pt|es|fr|it|jp|ja|en|eng)\)/i.test(s)) return -250;
    if (/оригинал\s*\(eng\)/i.test(low)) return -250;
    if (low === 'original' || low === 'оригинал' || low === 'default') {
      return isForeign ? 25 : 90;
    }
    let score = 0;
    if (/\bдубляж\b|\bдублир|\(ru\)\s*dub|\bdub\b|пифагор|мосфильм|невафильм|rhs|red head sound/i.test(low)) score += 200;
    else if (/\bmvo\b|многогол|lostfilm|tvshows|hdrezka|newstudio|jaskier|кубик/i.test(low)) score += 170;
    else if (/\bdvo\b|двухгол|авторск|\bvo\b|одноголос/i.test(low)) score += 120;
    if (/\(ru\)|\(rus\)|\bрус\b|[а-яё]/i.test(s)) score += 60;
    if (/dvdrip|camrip/i.test(low)) score -= 60;
    return score;
  }

  function selectVeoveoEpisode(episodes, isSeries, season, episode) {
    if (!Array.isArray(episodes) || !episodes.length) return null;
    if (!isSeries) return episodes[0];
    const s = Number(season) || 1;
    const e = Number(episode) || 1;
    let found = episodes.find(function (ep) {
      return ep && (ep.season ? Number(ep.season.order) === s : s === 1) && Number(ep.order) === e;
    });
    if (!found && e > 1) {
      // Если пришёл сквозной номер серии (например, 21 для 2 сезона «Кухни»), переводим в номер внутри сезона.
      const bySeason = new Map();
      episodes.forEach(function (ep) {
        if (!ep) return;
        const sn = ep.season && Number(ep.season.order) > 0 ? Number(ep.season.order) : 1;
        if (!bySeason.has(sn)) bySeason.set(sn, []);
        bySeason.get(sn).push(ep);
      });
      let prior = 0;
      Array.from(bySeason.keys()).sort(function (a, b) { return a - b; }).forEach(function (sn) {
        if (sn < s) prior += bySeason.get(sn).length;
      });
      const curList = (bySeason.get(s) || []).slice().sort(function (a, b) { return (Number(a.order) || 0) - (Number(b.order) || 0); });
      const rel = e - prior;
      if (rel >= 1 && rel <= curList.length) {
        found = curList.find(function (ep) { return Number(ep.order) === rel; }) || curList[rel - 1];
      }
    }
    return found || null;
  }

  async function probeVeoveoStream(url) {
    if (!url || !/^https?:\/\//i.test(url)) return null;
    const res = await window.KSBridge.fetchText(url, {
      headers: { 'User-Agent': MOBILE_UA, 'Accept': '*/*', 'Range': 'bytes=0-65535' },
      timeoutMs: 10000
    });
    if (!res.ok && res.status !== 206) return null;
    const text = String(res.text || '');
    const isHls = /#EXTM3U/i.test(text.slice(0, 4096));
    const ct = res.headers && (res.headers['content-type'] || '') ? String(res.headers['content-type']).toLowerCase() : '';
    if (!isHls) {
      if (ct.indexOf('video/mp4') >= 0 || text.slice(4, 8) === 'ftyp') {
        return { isHls: false, isMp4: true, maxHeight: 0, hasRu: true, onlyForeign: false };
      }
      return null;
    }
    let maxH = 0;
    const resRe = /RESOLUTION=\d+x(\d+)/gi;
    let m;
    while ((m = resRe.exec(text)) !== null) {
      const h = Number(m[1]) || 0;
      if (h > maxH) maxH = h;
    }
    const audioNames = [];
    const audRe = /TYPE=AUDIO[^\n]*NAME="([^"]+)"/gi;
    while ((m = audRe.exec(text)) !== null) audioNames.push(String(m[1] || '').toLowerCase());
    const hasRu = audioNames.some(function (n) {
      return /\(rus\)|\(ru\)|рус|дубляж|многогол|авторск/i.test(n);
    });
    return { isHls: true, isMp4: false, maxHeight: maxH, hasRu: hasRu, onlyForeign: audioNames.length > 0 && !hasRu };
  }

  async function resolveVeoveo(iframeUrl, isSeries, season, episode, item) {
    const episodes = await fetchVeoveoEpisodes(iframeUrl);
    if (!episodes) return null;
    const ep = selectVeoveoEpisode(episodes, isSeries, season, episode);
    if (!ep || !Array.isArray(ep.episodeVariants)) return null;
    const isForeign = !!(item && item.originalTitle && /[a-z]/i.test(item.originalTitle));
    const seen = new Set();
    const variants = ep.episodeVariants
      .map(function (v) {
        const u = cleanStr(v && (v.filepath || v.m3u8MasterFilePath));
        if (!u || !/^https?:\/\//i.test(u) || seen.has(u)) return null;
        seen.add(u);
        const title = cleanStr(v.title) || 'Озвучка';
        const qHint = cleanStr(v.streamQuality).toLowerCase();
        let score = scoreRussianTrackName(title, isForeign);
        if (/оригинал|original|default/i.test(title)) score = Math.max(score, 150);
        if (/m3u8/i.test(u)) score += 30;
        if (/1080|fhd|bdremux|bdrip/i.test(qHint)) score += 20;
        if (/dvdrip|cam/i.test(qHint)) score -= 40;
        return { title: title, url: u, score: score };
      })
      .filter(Boolean)
      .sort(function (a, b) { return b.score - a.score; });

    let best = null;
    let bestRank = -1e9;
    for (let i = 0; i < Math.min(6, variants.length); i++) {
      const probe = await probeVeoveoStream(variants[i].url);
      if (!probe) continue;
      if (probe.onlyForeign && isForeign) continue;
      let rank = 100;
      if (probe.isHls && probe.maxHeight >= 1000) rank = 1000 + probe.maxHeight;
      else if (probe.isHls && probe.maxHeight >= 700) rank = 700 + probe.maxHeight;
      else if (probe.isHls && probe.maxHeight > 0) rank = 400 + probe.maxHeight;
      else if (probe.isHls) rank = 500;
      else if (probe.isMp4) rank = 350;
      if (probe.hasRu) rank += 80;
      rank += Math.max(-100, Math.min(100, variants[i].score)) / 4;
      if (rank > bestRank) {
        bestRank = rank;
        const qLabel = probe.maxHeight >= 1000 ? ' 1080p' : (probe.maxHeight >= 700 ? ' 720p' : '');
        best = {
          url: variants[i].url,
          sourceName: probe.isHls ? ('Veoveo (HLS' + qLabel + ')') : 'Veoveo (MP4)',
          isHls: probe.isHls,
          maxHeight: probe.maxHeight || 0
        };
        if (probe.isHls && probe.maxHeight >= 1000 && (!isForeign || probe.hasRu)) break;
      }
    }
    return best;
  }

  function veoveoToSeasons(episodes) {
    if (!Array.isArray(episodes) || !episodes.length) return null;
    const map = new Map();
    episodes.forEach(function (ep) {
      if (!ep) return;
      const sNum = ep.season && Number(ep.season.order) > 0 ? Number(ep.season.order) : 1;
      const eNum = Number(ep.order) || 0;
      if (eNum <= 0) return;
      if (!map.has(sNum)) map.set(sNum, []);
      map.get(sNum).push({ episode: eNum, title: cleanStr(ep.title) || ('Серия ' + eNum) });
    });
    const seasons = Array.from(map.keys()).sort(function (a, b) { return a - b; }).map(function (sNum) {
      const eps = map.get(sNum).sort(function (a, b) { return a.episode - b.episode; });
      return { season: sNum, episodes: eps };
    }).filter(function (s) { return s.episodes.length > 0; });
    return seasons.length ? seasons : null;
  }

  function decodeBase64Utf8(b64) {
    let s = String(b64 || '').replace(/[^A-Za-z0-9+/=]/g, '');
    while (s.length % 4 !== 0) s += '=';
    const bin = atob(s);
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    if (typeof TextDecoder !== 'undefined') return new TextDecoder('utf-8').decode(bytes);
    return decodeURIComponent(escape(bin));
  }

  function parseTurboPayload(html) {
    if (!html) return null;
    const idx = html.indexOf('new Player(');
    if (idx < 0) return null;
    const q = html.charAt(idx + 11);
    if (q !== '"' && q !== "'") return null;
    const end = html.indexOf(q, idx + 12);
    if (end < 0) return null;
    const enc = html.slice(idx + 12, end);
    const eyIdx = enc.indexOf('eyJ');
    if (eyIdx < 0) return null;
    const cleaned = enc.slice(eyIdx).replace(/\/\/[^=]{3,16}=/g, '');
    try {
      return JSON.parse(decodeBase64Utf8(cleaned));
    } catch (_e) {
      return null;
    }
  }

  function parseTurboQualities(fileStr) {
    const raw = cleanStr(fileStr);
    if (!raw) return [];
    const qualities = [];
    const seen = new Set();
    const re = /\[(\d{3,4})p\]([^,\[]+)/gi;
    let m;
    while ((m = re.exec(raw)) !== null) {
      const h = Number(m[1]) || 0;
      const part = m[2].split(/\s+or\s+/i)[0].trim();
      if (!/^https?:\/\//i.test(part) || seen.has(part)) continue;
      seen.add(part);
      qualities.push({ label: h + 'p', height: h, url: part });
    }
    if (!qualities.length && /^https?:\/\//i.test(raw)) {
      const first = raw.split(/[,\s]+/)[0].trim();
      if (/^https?:\/\//i.test(first)) qualities.push({ label: 'HD', height: 720, url: first });
    }
    qualities.sort(function (a, b) { return (b.height || 0) - (a.height || 0); });
    return qualities;
  }

  async function fetchTurboPayload(iframeUrl) {
    const cached = turboCache.get(iframeUrl);
    if (cached && Date.now() - cached.ts < 15 * 60 * 1000) return cached.data;
    if (turboInFlight.has(iframeUrl)) return turboInFlight.get(iframeUrl);

    const promise = (async function () {
      const res = await window.KSBridge.fetchText(iframeUrl, {
        headers: { 'User-Agent': DESKTOP_UA, 'Referer': 'https://fbphdplay.top/' },
        timeoutMs: 12000
      });
      if (!res.ok || !res.text) return null;
      const obj = parseTurboPayload(res.text);
      if (!obj || !obj.file) return null;
      turboCache.set(iframeUrl, { ts: Date.now(), data: obj });
      return obj;
    })();

    turboInFlight.set(iframeUrl, promise);
    try {
      return await promise;
    } finally {
      turboInFlight.delete(iframeUrl);
    }
  }

  function parseNumberFromLabel(label, fallback) {
    const m = /(\d+)/.exec(String(label || ''));
    return m ? Number(m[1]) : fallback;
  }

  function pickBestTurboFile(entries, isForeign) {
    if (!Array.isArray(entries) || !entries.length) return null;
    const ranked = entries.map(function (entry) {
      const q = parseTurboQualities(entry && entry.file);
      return { entry: entry, qualities: q, score: scoreRussianTrackName(entry && entry.title, isForeign) };
    }).filter(function (x) { return x.qualities.length > 0; });
    if (!ranked.length) return null;
    ranked.sort(function (a, b) { return b.score - a.score; });
    return ranked[0];
  }

  async function resolveTurbo(iframeUrl, isSeries, season, episode, item) {
    const payload = await fetchTurboPayload(iframeUrl);
    if (!payload || !payload.file) return null;
    const isForeign = !!(item && item.originalTitle && /[a-z]/i.test(item.originalTitle));
    const f = payload.file;

    if (typeof f === 'string') {
      if (isSeries) return null;
      const q = parseTurboQualities(f);
      if (!q.length) return null;
      return { url: q[0].url, qualities: q, sourceName: 'Turbo (MP4)', isHls: false };
    }
    if (!Array.isArray(f) || !f.length) return null;

    if (!isSeries || !Array.isArray(f[0].folder)) {
      const picked = pickBestTurboFile(f, isForeign);
      if (!picked) return null;
      return { url: picked.qualities[0].url, qualities: picked.qualities, sourceName: 'Turbo (MP4)', isHls: false };
    }

    const s = Number(season) || 1;
    const e = Number(episode) || 1;
    const sObj = f.find(function (sec, idx) { return parseNumberFromLabel(sec && sec.title, idx + 1) === s; });
    if (!sObj || !Array.isArray(sObj.folder) || !sObj.folder.length) return null;

    let epObj = sObj.folder.find(function (ep, idx) { return parseNumberFromLabel(ep && ep.title, idx + 1) === e; });
    if (!epObj && e > 1) {
      let prior = 0;
      f.forEach(function (sec, idx) {
        const sn = parseNumberFromLabel(sec && sec.title, idx + 1);
        if (sn < s && Array.isArray(sec.folder)) prior += sec.folder.length;
      });
      const rel = e - prior;
      if (rel >= 1 && rel <= sObj.folder.length) epObj = sObj.folder[rel - 1];
    }
    if (!epObj) return null;

    if (typeof epObj.file === 'string') {
      const q = parseTurboQualities(epObj.file);
      if (!q.length) return null;
      return { url: q[0].url, qualities: q, sourceName: 'Turbo (MP4)', isHls: false };
    }
    if (Array.isArray(epObj.folder)) {
      const picked = pickBestTurboFile(epObj.folder, isForeign);
      if (!picked) return null;
      return { url: picked.qualities[0].url, qualities: picked.qualities, sourceName: 'Turbo (MP4)', isHls: false };
    }
    return null;
  }

  function turboToSeasons(payload) {
    if (!payload || !Array.isArray(payload.file) || !payload.file.length || !Array.isArray(payload.file[0].folder)) return null;
    const seasons = payload.file.map(function (sec, sIdx) {
      const sNum = parseNumberFromLabel(sec && sec.title, sIdx + 1);
      const eps = (Array.isArray(sec && sec.folder) ? sec.folder : []).map(function (ep, eIdx) {
        const eNum = parseNumberFromLabel(ep && ep.title, eIdx + 1);
        let epTitle = 'Серия ' + eNum;
        const dub = Array.isArray(ep && ep.folder) && ep.folder[0] ? ep.folder[0] : null;
        const rawT1 = cleanStr(dub && dub.t1);
        const m = /^S\d+E\d+\s*-\s*(.+)$/i.exec(rawT1);
        if (m && cleanStr(m[1])) epTitle = cleanStr(m[1]);
        return { episode: eNum, title: epTitle };
      }).filter(function (x) { return x.episode > 0; }).sort(function (a, b) { return a.episode - b.episode; });
      return { season: sNum, episodes: eps };
    }).filter(function (s) { return s.season > 0 && s.episodes.length > 0; }).sort(function (a, b) { return a.season - b.season; });
    return seasons.length ? seasons : null;
  }

  async function fetchKinoboxSeasons(kpId) {
    const players = await fetchKinoboxPlayers(kpId);
    if (!players.length) return null;
    const veoveo = players.find(function (p) { return /veoveo/i.test(String(p.type || '')); });
    if (veoveo) {
      try {
        const eps = await fetchVeoveoEpisodes(veoveo.iframeUrl);
        const seasons = veoveoToSeasons(eps);
        if (seasons) return seasons;
      } catch (_e) {}
    }
    const turbo = players.find(function (p) { return /turbo/i.test(String(p.type || '')); });
    if (turbo) {
      try {
        const payload = await fetchTurboPayload(turbo.iframeUrl);
        const seasons = turboToSeasons(payload);
        if (seasons) return seasons;
      } catch (_e) {}
    }
    return null;
  }

  const RT_HD_JUNK_WORDS = [
    'обзор', 'трейлер', 'тизер', 'реакция', 'реакт', 'разбор', 'пересказ',
    'интервью', 'подкаст', 'геймплей', 'gameplay', 'стрим', 'stream', 'прохождение',
    'летсплей', 'minecraft', 'майнкрафт', 'roblox', 'роблокс', 'gta', 'нарезка',
    'лучшие моменты', 'shorts', 'шортс', 'клип', 'эдит', 'edit', 'amv', 'пародия',
    'аудиокнига', 'комикс', 'манга', 'объяснение', 'пасхалки', 'киногрехи', 'ляпы'
  ];

  function parseHlsMaxResolution(playlist) {
    let maxW = 0;
    let maxH = 0;
    const re = /RESOLUTION=(\d+)x(\d+)/gi;
    let m;
    while ((m = re.exec(String(playlist || ''))) !== null) {
      const w = Number(m[1]) || 0;
      const h = Number(m[2]) || 0;
      if (h > maxH || (h === maxH && w > maxW)) { maxW = w; maxH = h; }
    }
    return { width: maxW, height: maxH };
  }

  function matchRuTubeSeriesEp(text, season, episode) {
    const s = Number(season) || 1;
    const e = Number(episode) || 1;
    const t = norm(text);
    const sxe = new RegExp('(?<![a-zа-я0-9])s0*' + s + '[\\.\\-_ ]?e0*' + e + '(?!\\d)', 'i');
    const xf = new RegExp('(?<!\\d)0*' + s + '\\s*[xх]\\s*0*' + e + '(?!\\d)', 'i');
    if (sxe.test(t) || xf.test(t)) return true;
    const hasS = new RegExp('(?:(?<!\\d)0*' + s + '\\s*сез|сез[а-я.]*\\s*[:#№\\-]?\\s*0*' + s + '(?!\\d)|season\\s*0*' + s + '(?!\\d))', 'i').test(t);
    const hasE = new RegExp('(?:(?<!\\d)0*' + e + '\\s*(?:сер|эп)|(?:сер|эп)[а-я.]*\\s*[:#№\\-]?\\s*0*' + e + '(?!\\d)|episode\\s*0*' + e + '(?!\\d))', 'i').test(t);
    return hasS && hasE;
  }

  async function resolveRuTube1080p(item, isSeries, season, episode) {
    if (!item || !item.title) return null;
    const title = cleanStr(item.title);
    const year = cleanStr(item.year).replace(/\D/g, '').slice(0, 4);
    const q = isSeries
      ? (title + ' ' + (Number(season) || 1) + ' сезон ' + (Number(episode) || 1) + ' серия')
      : (title + (year.length === 4 ? (' ' + year) : '') + ' фильм');

    let res;
    try {
      res = await window.KSBridge.fetchJson('https://rutube.ru/api/search/video/?query=' + encodeURIComponent(q) + '&page=1', {
        headers: { 'User-Agent': MOBILE_UA, 'Referer': 'https://rutube.ru/' },
        timeoutMs: 6000
      });
    } catch (_e) {
      return null;
    }
    const items = res && res.ok && res.data && Array.isArray(res.data.results) ? res.data.results : [];
    if (!items.length) return null;

    const minDur = isSeries ? 1100 : 240;
    const maxDur = isSeries ? 5400 : 16000;
    const reqWords = normTitle(title).split(' ').filter(function (w) { return w.length > 1 && !RT_STOP_WORDS.has(w); });
    const reqHasYear = year.length === 4;
    const reqHasDigit = /\d/.test(title);

    const candidates = [];
    for (let i = 0; i < items.length; i++) {
      const it = items[i];
      if (!it || !it.id || !it.title) continue;
      const dur = Number(it.duration) || 0;
      if (dur < minDur || dur > maxDur) continue;
      const xt = norm(it.title);
      if (RT_HD_JUNK_WORDS.some(function (j) { return xt.indexOf(j) >= 0; })) continue;
      if (reqWords.length && !reqWords.every(function (w) { return xt.indexOf(w) >= 0; })) continue;
      if (isSeries) {
        if (!matchRuTubeSeriesEp(xt, season, episode)) continue;
      } else {
        if (!reqHasDigit && new RegExp(normTitle(title).replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + '\\s+[2-9](?!\\d|\\s*сез|\\s*к)', 'i').test(normTitle(it.title))) continue;
      }
      let score = 0;
      if (!isSeries && dur >= 3600) score += 50; // предпочитать полнометражные версии перед короткими
      if (reqHasYear && xt.indexOf(year) >= 0) score += 20;
      if (isSeries) score += 10;
      candidates.push({ id: it.id, score: score });
    }
    candidates.sort(function (a, b) { return b.score - a.score; });

    const top = candidates.slice(0, 5);
    let best = null;
    for (let i = 0; i < top.length; i++) {
      try {
        const opt = await window.KSBridge.fetchJson('https://rutube.ru/api/play/options/' + top[i].id + '/?format=json&no_404=true', {
          headers: { 'User-Agent': MOBILE_UA, 'Referer': 'https://rutube.ru/' },
          timeoutMs: 5000
        });
        const root = opt && opt.ok && opt.data ? opt.data : null;
        if (!root) continue;
        if (root.acl_access && root.acl_access.allowed === false) continue;
        if (root.drm_info) continue;
        if (root.detail && /subscription|подписк|premier/i.test(String(root.detail.type || '') + ' ' + String(root.detail.name || ''))) continue;
        const bal = root.video_balancer || {};
        const m3u8 = cleanStr(bal.m3u8 || bal.hls);
        if (!/^https?:\/\//i.test(m3u8)) continue;
        const pl = await window.KSBridge.fetchText(m3u8, {
          headers: { 'User-Agent': MOBILE_UA, 'Referer': 'https://rutube.ru/', 'Range': 'bytes=0-32767' },
          timeoutMs: 5000
        });
        if (!(pl.ok || pl.status === 206) || !/#EXTM3U/i.test(pl.text || '')) continue;
        const r = parseHlsMaxResolution(pl.text);
        if (r.height >= 1000 || r.width >= 1800) {
          return { url: m3u8, sourceName: 'RuTube (HLS 1080p)', isHls: true, maxHeight: r.height || 1080 };
        }
        const cand = {
          url: m3u8,
          sourceName: (r.height >= 700 || r.width >= 1200) ? 'RuTube (HLS 720p)' : 'RuTube (HLS)',
          isHls: true,
          maxHeight: r.height || 480
        };
        if (!best || cand.maxHeight > best.maxHeight) best = cand;
      } catch (_e) {}
    }
    return best;
  }

  // Проверенные чистые RuTube HLS для фильмов, у которых в Collaps вшита заглушка Lift (liftapp.ink)
  const CLEAN_RUTUBE_OVERRIDES = {
    485775: ['214ef1e8c6c83c6e1c46c5a861b2dd22', 'baca408537cdc197f8b71aa6c2684469'], // В поисках Санта Лапуса (2010)
    694391: ['cd511c58eb2daebdcfa6fb12760dce19'], // Санта Лапус 2: Санта лапушки (2012)
    432619: ['7bdb92b6f83ac017809f3caeb1a01733']  // Санта-щенки / Рождественская пятёрка (2009)
  };

  async function resolveCleanRuTubeOverride(kpId) {
    const ids = CLEAN_RUTUBE_OVERRIDES[Number(kpId)];
    if (!ids || !ids.length) return null;
    for (let i = 0; i < ids.length; i++) {
      try {
        const opt = await window.KSBridge.fetchJson('https://rutube.ru/api/play/options/' + ids[i] + '/?format=json&no_404=true', {
          headers: { 'User-Agent': MOBILE_UA, 'Referer': 'https://rutube.ru/' },
          timeoutMs: 6000
        });
        const root = opt && opt.ok && opt.data ? opt.data : null;
        if (!root) continue;
        if (root.acl_access && root.acl_access.allowed === false) continue;
        if (root.drm_info) continue;
        const bal = root.video_balancer || {};
        const m3u8 = cleanStr(bal.m3u8 || bal.hls);
        if (!/^https?:\/\//i.test(m3u8)) continue;
        let qLabel = '720p';
        let maxH = 720;
        const pl = await window.KSBridge.fetchText(m3u8, {
          headers: { 'User-Agent': MOBILE_UA, 'Referer': 'https://rutube.ru/', 'Range': 'bytes=0-32767' },
          timeoutMs: 6000
        });
        if ((pl.ok || pl.status === 206) && /#EXTM3U/i.test(pl.text || '')) {
          const r = parseHlsMaxResolution(pl.text);
          if (r.height >= 1000 || r.width >= 1800) { qLabel = '1080p'; maxH = r.height || 1080; }
          else if (r.height >= 700 || r.width >= 1200) { qLabel = '720p'; maxH = r.height || 720; }
          else { qLabel = 'HLS'; maxH = r.height || 480; }
          return {
            url: m3u8,
            sourceName: 'RuTube (HLS ' + qLabel + ')',
            isHls: true,
            maxHeight: maxH,
            headers: { 'User-Agent': MOBILE_UA, 'Referer': 'https://rutube.ru/' }
          };
        }
      } catch (_e) {}
    }
    return null;
  }

  async function resolveByKinopoisk(kpId, isSeries, season, episode, item) {
    if (!isSeries && CLEAN_RUTUBE_OVERRIDES[Number(kpId)]) {
      const cleanRt = await resolveCleanRuTubeOverride(kpId).catch(function () { return null; });
      if (cleanRt && cleanRt.url) return cleanRt;
    }

    // Запускаем ПАРАЛЛЕЛЬНО:
    //  - Kinobox (Veoveo/Turbo 1080p, если доступен),
    //  - RuTube Full HD (строгий поиск 1080p HLS без DRM/рекламы),
    //  - зеркала Collaps (nextembed / ortified / datavex / kinogram, 720p — гарантированный резерв).
    const collapsPromise = resolveDatavex(kpId, isSeries, season, episode).catch(function () { return null; });
    const rutubePromise = resolveRuTube1080p(item, isSeries, season, episode).catch(function () { return null; });
    const kinoboxPromise = (async function () {
      const players = await fetchKinoboxPlayers(kpId);
      if (!players.length) return null;
      const collapsP = players.find(function (p) { return /collaps/i.test(String(p.type || '')); });
      const veoveoP = players.find(function (p) { return /veoveo/i.test(String(p.type || '')); });
      const turboP = players.find(function (p) { return /turbo/i.test(String(p.type || '')); });

      const [ve, tu] = await Promise.all([
        veoveoP ? resolveVeoveo(veoveoP.iframeUrl, isSeries, season, episode, item).catch(function () { return null; }) : Promise.resolve(null),
        turboP ? resolveTurbo(turboP.iframeUrl, isSeries, season, episode, item).catch(function () { return null; }) : Promise.resolve(null)
      ]);
      const veH = ve && ve.maxHeight ? ve.maxHeight : 0;
      const tuH = tu && Array.isArray(tu.qualities) && tu.qualities.length ? (Number(tu.qualities[0].height) || 0) : 0;
      let chosen = null;
      if (ve && tu) chosen = (tuH > veH + 100) ? tu : ve;
      else chosen = ve || tu;
      if (chosen) {
        return { stream: chosen, height: chosen === tu ? tuH : veH };
      }
      if (collapsP && /\/embed\/movie\//i.test(collapsP.iframeUrl)) {
        try {
          const cm = await resolveCollapsUrl(collapsP.iframeUrl, isSeries, season, episode);
          if (cm && cm.url) return { stream: cm, height: 720 };
        } catch (_e) {}
      }
      return null;
    })();

    const [kb, rt, col] = await Promise.all([kinoboxPromise, rutubePromise, collapsPromise]);
    if (kb && kb.stream && kb.height >= 1000) return kb.stream;
    if (rt && rt.url) return rt;
    if (kb && kb.stream && kb.height >= 720) return kb.stream;
    if (col && col.url) return col;
    if (kb && kb.stream) return kb.stream;
    return null;
  }

  // ---------------------------------------------------------------------------
  //  План серий и выбор потока
  // ---------------------------------------------------------------------------

  function rangeEpisodes(season, count) {
    const out = [];
    const n = Math.max(1, Math.min(300, Number(count) || 1));
    for (let i = 1; i <= n; i++) out.push({ season: season, episode: i, title: 'Серия ' + i });
    return out;
  }

  function seriesSeasonCounts(item) {
    if (Array.isArray(item.seasonCounts) && item.seasonCounts.length) {
      return item.seasonCounts.map(function (c) { return Math.max(1, Number(c) || 1); });
    }
    if (Number(item.seasonsCount) > 0) {
      const out = [];
      for (let i = 0; i < Number(item.seasonsCount); i++) out.push(Number(item.episodesPerSeason) || 12);
      return out;
    }
    return [12];
  }

  function animeEpisodeCount(item) {
    return Math.max(1, Number(item.episodeCount) || 12);
  }

  const planCache = new Map(); // normalizedKey -> { ts, plan, temp }

  async function buildEpisodePlan(item) {
    if (!item.isSeries) {
      return { kind: 'movie', releaseId: null, hasRealTitles: false, seasons: [] };
    }
    if (item.isAnime) {
      try {
        const rid = await findAniLibriaRelease(item);
        if (rid) {
          const eps = await fetchAniLibriaEpisodes(rid);
          if (eps.length) {
            return {
              kind: 'anilibria',
              releaseId: rid,
              hasRealTitles: eps.some(function (e) { return e.name && !/^Серия \d+$/.test(e.name); }),
              seasons: [{
                season: 1,
                episodes: eps.map(function (e) { return { season: 1, episode: e.number, title: e.name, hls: e.hls, qualities: e.qualities || [] }; })
              }]
            };
          }
        }
      } catch (_e) { /* ниже — YummyAnime/Kodik или резервный список по количеству серий */ }
      try {
        const ykPlan = await fetchYummyEpisodePlan(item);
        if (ykPlan && ykPlan.seasons && ykPlan.seasons.length) return ykPlan;
      } catch (_e) {}
      return {
        kind: 'anilibria',
        releaseId: null,
        hasRealTitles: false,
        seasons: Array.isArray(item.seasonCounts) && item.seasonCounts.length > 1
          ? item.seasonCounts.map(function (count, idx) {
              return { season: idx + 1, episodes: rangeEpisodes(idx + 1, Math.max(1, Number(count) || 12)) };
            })
          : [{ season: 1, episodes: rangeEpisodes(1, animeEpisodeCount(item)) }]
      };
    }
    // Сериал (Kinopoisk: Collaps → Kinobox Veoveo/Turbo)
    if (item.kpId) {
      let seasons = null;
      // Сначала план из Kinobox (Veoveo/Turbo) — он совпадает с источником воспроизведения и содержит все серии.
      try { seasons = await fetchKinoboxSeasons(item.kpId); } catch (_e) { seasons = null; }
      if (!seasons || !seasons.length) {
        try { seasons = await fetchDatavexSeasons(item.kpId); } catch (_e) { seasons = null; }
      }
      if (seasons && seasons.length) {
        return {
          kind: 'datavex',
          releaseId: null,
          hasRealTitles: seasons.some(function (s) {
            return s.episodes.some(function (e) { return e.title && !/^Серия \d+$/.test(e.title); });
          }),
          seasons: seasons.map(function (s) {
            return {
              season: s.season,
              episodes: s.episodes.map(function (e) { return { season: s.season, episode: e.episode, title: e.title || ('Серия ' + e.episode) }; })
            };
          })
        };
      }
    }
    return {
      kind: item.kpId ? 'datavex' : 'fallback',
      releaseId: null,
      hasRealTitles: false,
      _fallback: true,
      seasons: seriesSeasonCounts(item).map(function (count, idx) {
        return { season: idx + 1, episodes: rangeEpisodes(idx + 1, count) };
      })
    };
  }

  // Быстрый план (без сети) — чтобы сразу показать список серий, затем уточнить названия.
  function buildFallbackPlan(item) {
    if (!item.isSeries) return { kind: 'movie', releaseId: null, hasRealTitles: false, seasons: [] };
    if (item.isAnime) {
      return {
        kind: 'anilibria', releaseId: null, hasRealTitles: false, _fallback: true,
        seasons: Array.isArray(item.seasonCounts) && item.seasonCounts.length > 1
          ? item.seasonCounts.map(function (count, idx) {
              return { season: idx + 1, episodes: rangeEpisodes(idx + 1, Math.max(1, Number(count) || 12)) };
            })
          : [{ season: 1, episodes: rangeEpisodes(1, animeEpisodeCount(item)) }]
      };
    }
    return {
      kind: item.kpId ? 'datavex' : 'fallback',
      releaseId: null,
      hasRealTitles: false,
      _fallback: true,
      seasons: seriesSeasonCounts(item).map(function (count, idx) {
        return { season: idx + 1, episodes: rangeEpisodes(idx + 1, count) };
      })
    };
  }

  async function getEpisodePlan(item, force) {
    if (!item.isSeries) return buildFallbackPlan(item);
    const key = String(item.normalizedKey || item.title || '');
    const cached = planCache.get(key);
    if (!force && cached && Date.now() - cached.ts < 5 * 60 * 1000) return cached.plan;
    try {
      const plan = await buildEpisodePlan(item);
      // Резервный план не кэшируем надолго — при следующем открытии попробуем снова получить реальные серии.
      if (!plan._fallback) planCache.set(key, { ts: Date.now(), plan: plan });
      return plan;
    } catch (_e) {
      return buildFallbackPlan(item);
    }
  }

  function findEpisode(plan, season, episode) {
    if (!plan || !Array.isArray(plan.seasons)) return null;
    const s = plan.seasons.find(function (x) { return Number(x.season) === Number(season); });
    if (!s) return null;
    return s.episodes.find(function (e) { return Number(e.episode) === Number(episode); }) || null;
  }

  function episodeTitle(plan, season, episode) {
    const ep = findEpisode(plan, season, episode);
    if (ep && ep.title) return ep.title;
    return 'Серия ' + episode;
  }

  function firstEpisode(plan) {
    if (!plan || !Array.isArray(plan.seasons)) return null;
    for (let i = 0; i < plan.seasons.length; i++) {
      const s = plan.seasons[i];
      if (s.episodes && s.episodes.length) return { season: Number(s.season), episode: Number(s.episodes[0].episode) };
    }
    return null;
  }

  function nextEpisode(plan, season, episode) {
    if (!plan || !Array.isArray(plan.seasons) || !plan.seasons.length) return null;
    const sIdx = plan.seasons.findIndex(function (x) { return Number(x.season) === Number(season); });
    if (sIdx < 0) return firstEpisode(plan);
    const s = plan.seasons[sIdx];
    const eIdx = s.episodes.findIndex(function (e) { return Number(e.episode) === Number(episode); });
    if (eIdx >= 0 && eIdx + 1 < s.episodes.length) {
      const ne = s.episodes[eIdx + 1];
      return { season: Number(s.season), episode: Number(ne.episode) };
    }
    if (sIdx + 1 < plan.seasons.length) {
      const ns = plan.seasons[sIdx + 1];
      if (ns.episodes && ns.episodes.length) return { season: Number(ns.season), episode: Number(ns.episodes[0].episode) };
    }
    return null;
  }

  function pickAniEpisode(eps, episode) {
    if (!Array.isArray(eps) || !eps.length) return null;
    return eps.find(function (e) { return Number(e.number) === Number(episode); }) ||
      eps.find(function (e) { return e.number >= episode; }) ||
      eps[eps.length - 1] || null;
  }

  function contentKeyFor(item, season, episode) {
    if (item.isSeries) {
      return item.normalizedKey + '_s' + (Number(season) || 1) + '_e' + (Number(episode) || 1);
    }
    return item.normalizedKey;
  }

  const yaniVideosCache = new Map(); // animeId -> videos[]

  function rot18Base64Decode(src) {
    let rot = '';
    for (let i = 0; i < src.length; i++) {
      const c = src.charCodeAt(i);
      if (c >= 65 && c <= 90) rot += String.fromCharCode(65 + ((c - 65 + 18) % 26));
      else if (c >= 97 && c <= 122) rot += String.fromCharCode(97 + ((c - 97 + 18) % 26));
      else rot += src.charAt(i);
    }
    const pad = rot.length % 4 === 0 ? rot : rot + '===='.slice(rot.length % 4);
    return atob(pad);
  }

  async function resolveKodikFtor(iframeUrl) {
    const res = await window.KSBridge.fetchText(iframeUrl, {
      headers: { 'User-Agent': MOBILE_UA, 'Referer': 'https://yummyani.me/' },
      timeoutMs: 15000
    });
    if (!res.ok || !res.text) return null;
    const html = res.text;
    const grab = function (re) {
      const m = re.exec(html);
      return m ? m[1] : null;
    };
    const d = grab(/var\s+domain\s*=\s*"([^"]+)"/);
    const dSign = grab(/var\s+d_sign\s*=\s*"([^"]+)"/);
    const pd = grab(/var\s+pd\s*=\s*"([^"]+)"/);
    const pdSign = grab(/var\s+pd_sign\s*=\s*"([^"]+)"/);
    const ref = grab(/var\s+ref\s*=\s*"([^"]+)"/);
    const refSign = grab(/var\s+ref_sign\s*=\s*"([^"]+)"/);
    const vType = grab(/vInfo\.type\s*=\s*'([^']+)'/);
    const vHash = grab(/vInfo\.hash\s*=\s*'([^']+)'/);
    const vId = grab(/vInfo\.id\s*=\s*'([^']+)'/);
    if (!d || !dSign || !pd || !pdSign || !ref || !refSign || !vType || !vHash || !vId) return null;

    let host = 'kodikplayer.com';
    try { host = new URL(iframeUrl).host || host; } catch (_e) {}
    const body = new URLSearchParams({
      d: d, d_sign: dSign, pd: pd, pd_sign: pdSign, ref: ref, ref_sign: refSign,
      bad_user: 'false', cdn_is_working: 'true', type: vType, hash: vHash, id: vId
    }).toString();

    const ftor = await window.KSBridge.fetchJson('https://' + host + '/ftor', {
      method: 'POST',
      headers: {
        'User-Agent': MOBILE_UA,
        'Referer': iframeUrl,
        'Origin': 'https://' + host,
        'X-Requested-With': 'XMLHttpRequest',
        'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8'
      },
      body: body,
      timeoutMs: 15000
    });
    if (!ftor.ok || !ftor.data || !ftor.data.links) return null;
    const links = ftor.data.links;
    const qs = Object.keys(links).sort(function (a, b) { return (Number(b) || 0) - (Number(a) || 0); });
    const qualities = [];
    const seenUrls = new Set();
    for (let i = 0; i < qs.length; i++) {
      const qKey = qs[i];
      const arr = links[qKey];
      if (!Array.isArray(arr) || !arr[0] || !arr[0].src) continue;
      try {
        const decoded = rot18Base64Decode(arr[0].src).trim();
        if (!decoded) continue;
        const fullUrl = decoded.indexOf('//') === 0 ? 'https:' + decoded : decoded;
        if (seenUrls.has(fullUrl)) continue;
        seenUrls.add(fullUrl);
        qualities.push({ label: qKey + 'p', height: Number(qKey) || 0, url: fullUrl });
      } catch (_e) {}
    }
    return qualities.length ? { url: qualities[0].url, qualities: qualities } : null;
  }

  async function fetchYummyEpisodePlan(item) {
    const animeId = await findYummyAnimeId(item, 1);
    if (!animeId) return null;
    const videos = await getYummyVideos(animeId);
    if (!videos || !videos.length) return null;
    const epSet = new Set();
    videos.forEach(function (v) {
      const data = v && v.data;
      if (!data || String(data.player || '').toLowerCase().indexOf('kodik') < 0) return;
      const n = Number(v.number);
      if (n > 0 && Number.isInteger(n)) epSet.add(n);
    });
    if (!epSet.size) return null;
    const epNums = Array.from(epSet).sort(function (a, b) { return a - b; });
    return {
      kind: 'yummy',
      releaseId: animeId,
      hasRealTitles: false,
      seasons: [{
        season: 1,
        episodes: epNums.map(function (n) { return { season: 1, episode: n, title: 'Серия ' + n }; })
      }]
    };
  }

  async function findYummyAnimeId(item, season) {
    const queries = [item.title, item.originalTitle].map(cleanStr).filter(Boolean);
    for (let qi = 0; qi < queries.length; qi++) {
      const r = await window.KSBridge.fetchJson('https://api.yani.tv/anime?q=' + encodeURIComponent(queries[qi]), {
        headers: { 'User-Agent': MOBILE_UA },
        timeoutMs: 15000
      });
      if (!r.ok || !r.data || !Array.isArray(r.data.response)) continue;
      const nTitle = norm(item.title);
      const nOrig = norm(item.originalTitle);
      const cands = r.data.response.filter(function (a) {
        if (!a || !a.anime_id || !a.title) return false;
        const slug = String(a.anime_url || '').toLowerCase();
        if (slug.indexOf('film') >= 0 || slug.indexOf('movie') >= 0) return false;
        const nt = norm(a.title);
        return nt === nTitle || nt.indexOf(nTitle) >= 0 || (nOrig && nt.indexOf(nOrig) >= 0);
      }).sort(function (a, b) { return (Number(a.year) || 9999) - (Number(b.year) || 9999); });
      if (cands.length) {
        let picked = cands.find(function (a) {
          const nt = norm(a.title);
          return nt.indexOf('перезапись') < 0 && nt.indexOf('глазами') < 0;
        }) || cands[0];
        if (season > 1 && cands.length >= season) {
          picked = cands.find(function (a) { return norm(a.title).indexOf(String(season)) >= 0; }) || cands[season - 1];
        }
        return picked.anime_id;
      }
    }
    return null;
  }

  async function getYummyVideos(animeId) {
    let videos = yaniVideosCache.get(animeId);
    if (videos) return videos;
    const vr = await window.KSBridge.fetchJson('https://api.yani.tv/anime/' + animeId + '/videos', {
      headers: { 'User-Agent': MOBILE_UA },
      timeoutMs: 15000
    });
    if (!vr.ok || !vr.data || !Array.isArray(vr.data.response)) return null;
    videos = vr.data.response;
    yaniVideosCache.set(animeId, videos);
    return videos;
  }

  async function resolveYummyKodik(item, season, episode) {
    const animeId = await findYummyAnimeId(item, season);
    if (!animeId) return null;
    const videos = await getYummyVideos(animeId);
    if (!videos) return null;

    const cands = [];
    const seen = new Set();
    videos.forEach(function (v) {
      const data = v && v.data;
      if (!data || String(data.player || '').toLowerCase().indexOf('kodik') < 0) return;
      if (Number(v.number) !== Number(episode)) return;
      let ifr = cleanStr(v.iframe_url);
      if (!ifr) return;
      if (ifr.indexOf('//') === 0) ifr = 'https:' + ifr;
      if (!/^https?:\/\//i.test(ifr) || seen.has(ifr)) return;
      seen.add(ifr);
      const dub = cleanStr(data.dubbing) || 'Озвучка';
      const dl = norm(dub);
      let prio = 50;
      if (dl.indexOf('дублир') >= 0 || dl.indexOf('дубляж') >= 0) prio += 100;
      else if (dl.indexOf('2x2') >= 0 || dl.indexOf('anilibria') >= 0 || dl.indexOf('anidub') >= 0 || dl.indexOf('студийн') >= 0) prio += 70;
      else if (dl.indexOf('субтитр') >= 0) prio += 20;
      cands.push({ dub: dub, ifr: ifr, prio: prio });
    });
    cands.sort(function (a, b) { return b.prio - a.prio; });
    for (let i = 0; i < Math.min(3, cands.length); i++) {
      try {
        const res = await resolveKodikFtor(cands[i].ifr);
        if (res && res.url) return { url: res.url, qualities: res.qualities || [], sourceName: 'Kodik • ' + cands[i].dub, isHls: true };
      } catch (_e) {}
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  //  Строгий резервный поиск на RuTube (аналог AutoStreamResolver.kt)
  // ---------------------------------------------------------------------------

  const RT_JUNK_KEYWORDS = [
    'rytp', 'пуп', 'реакция', 'реакции', 'реакт', 'react', 'reaction',
    'обзор', 'разбор', 'пересказ', 'краткий пересказ', 'за 10 минут', 'за 5 минут',
    'трейлер', 'тизер', 'trailer', 'teaser', 'промо', 'анонс',
    'нарезка', 'лучшие моменты', 'моменты', 'приколы', 'мемы', 'шортс', 'shorts',
    'мнение', 'критика', 'смотрю', 'смотрим', 'впервые смотрю',
    'эдит', 'edit', 'amv', 'клип', 'опенинг', 'opening', 'эндинг', 'ending',
    'спойлер', 'интервью', 'подкаст', 'теории', 'пасхалки', 'объяснение концовки',
    'стрим', 'stream', 'прохождение', 'геймплей', 'gameplay', 'летсплей', 'letsplay',
    'майнкрафт', 'minecraft', 'роблокс', 'roblox', 'гта', 'gta',
    'видеоигра', 'видеоигры', 'симулятор', 'школьник', 'школьники', 'по мотивам игры',
    'озвучка манги', 'манга', 'manga', 'комикс', 'аудиокнига', 'фанфик', 'пародия',
    'все серии', 'весь сезон', 'полностью сезон', 'подряд', 'марафон', 'сборник',
    'badcomedian', 'деконструкция', 'стоит ли смотреть', 'анализ фильма',
    'киноклуб', 'кинореверсы', 'обсуждение', 'обсуждаем', 'видеоэссе', 'киногрехи', 'ляпы',
    'фан-монтаж', 'переозвучка', 'смешная озвучка', 'новогодний беспредел'
  ];

  const RT_JUNK_META_KEYWORDS = [
    'pandaplay', 'twitch', 'sites.google.com', 'roblox', 'роблокс',
    'minecraft', 'майнкрафт', 'gta', 'гта', 'геймплей', 'gameplay',
    'прохождение', 'летсплей', 'letsplay', 'стрим', 'stream',
    'реакция', 'реакции', 'реакц', 'разбор', 'разбираем', 'обзор',
    'обсуждаем', 'обсуждение', 'подкаст', 'podcast', 'видеоэссе', 'эссе',
    'кинообзор', 'киноразбор', 'деконструкц', 'анализ фильма', 'кинокритик',
    'трейлер', 'тизер', 'анонс', 'нарезка', 'лучшие моменты', 'пародия',
    'донат', 'donate', 'boosty', 'бусти', 'промокод', 'сбер', 'тинькофф',
    'накрутка', 'симулятор', 'видеоигр', 'стример', 'смотрим фильм',
    'в реальной жизни', 'стоит ли', 'объяснение', 'пасхалк', 'концовк',
    'грехи', 'киноляп', 'подписк', 'купить билет', 'rytp', 'пуп'
  ];

  const RT_JUNK_CATEGORIES = [
    'видеоигр', 'игры', 'игровые', 'киберспорт', 'авто', 'красота',
    'еда', 'кулинария', 'ремонт', 'строительство', 'недвижимость',
    'финансы', 'крипт', 'политик', 'новости', 'обучение', 'техника', 'гаджет'
  ];

  const RT_FOREIGN_REMAKE_MARKERS = [
    'русская версия', 'российская версия', 'нтв', 'стс', 'тнт', 'ремейк', 'адаптация'
  ];

  const RT_STOP_WORDS = new Set([
    'в', 'во', 'на', 'с', 'со', 'и', 'к', 'по', 'о', 'об', 'из', 'от', 'за', 'у', 'до', 'не', 'но', 'а',
    'the', 'a', 'an', 'of', 'in', 'on', 'at', 'to', 'for', 'and', 'or',
    'сериал', 'фильм', 'аниме', 'смотреть', 'онлайн', 'hd', '1080', '720'
  ]);

  function rtTokenize(normalized) {
    return String(normalized || '').split(/[^\p{L}\p{N}]+/u).filter(Boolean);
  }

  function rtSignificantTokens(text) {
    const all = rtTokenize(norm(text));
    const filtered = all.filter(function (t) { return t.length >= 2 && !RT_STOP_WORDS.has(t); });
    return filtered.length ? filtered : all;
  }

  function matchRuTubeTitle(videoNormTitle, expectedTitle) {
    const expectedNorm = norm(expectedTitle).trim();
    if (!expectedNorm) return { ok: false, score: 0 };
    if (expectedNorm === '1+1') {
      const matched = videoNormTitle.indexOf('1+1') >= 0 ||
        videoNormTitle.indexOf('1 + 1') >= 0 ||
        videoNormTitle.indexOf('один плюс один') >= 0 ||
        videoNormTitle.indexOf('неприкасаемые') >= 0;
      return { ok: matched, score: matched ? 100 : 0 };
    }
    const videoTokens = rtTokenize(videoNormTitle);
    const expectedTokens = rtSignificantTokens(expectedNorm);
    if (!expectedTokens.length) return { ok: false, score: 0 };

    const expectedAllSet = new Set(rtTokenize(expectedNorm));
    let extraWordCount = 0;
    videoTokens.forEach(function (token) {
      if (RT_STOP_WORDS.has(token)) return;
      const yr = /^\d{4}$/.test(token) ? Number(token) : 0;
      if (yr >= 1900 && yr <= 2099) return;
      if (expectedAllSet.has(token)) return;
      const stemMatch = expectedTokens.some(function (ew) {
        if (ew.length >= 5 && token.length >= 5) {
          const stem = ew.slice(0, Math.max(4, ew.length - 2));
          return token.indexOf(stem) === 0 && Math.abs(token.length - ew.length) <= 2;
        }
        return false;
      });
      if (!stemMatch) extraWordCount++;
    });
    const extraPenalty = Math.min(36, extraWordCount * 6);

    const videoJoined = ' ' + videoTokens.join(' ') + ' ';
    const expectedJoined = ' ' + rtTokenize(expectedNorm).join(' ') + ' ';
    if (videoJoined.indexOf(expectedJoined) >= 0) {
      return { ok: true, score: Math.max(25, 80 + expectedTokens.length * 10 - extraPenalty) };
    }

    let matchedCount = 0;
    expectedTokens.forEach(function (ew) {
      const wordMatched = videoTokens.some(function (token) {
        if (token === ew) return true;
        if (ew.length >= 5 && token.length >= 5) {
          const stem = ew.slice(0, Math.max(4, ew.length - 2));
          return token.indexOf(stem) === 0 && Math.abs(token.length - ew.length) <= 2;
        }
        return false;
      });
      if (wordMatched) matchedCount++;
    });

    const required = expectedTokens.length <= 3 ? expectedTokens.length : Math.ceil(expectedTokens.length * 0.8);
    if (matchedCount < required) return { ok: false, score: 0 };
    return { ok: true, score: Math.max(25, 40 + matchedCount * 15 - extraPenalty) };
  }

  function extractYears(text) {
    const re = /(?<!\d)(19\d{2}|20[0-2]\d)(?!\d)/g;
    const out = [];
    let m;
    while ((m = re.exec(text)) !== null) out.push(Number(m[1]));
    return out;
  }

  function containsEpisodeRange(text) {
    const r1 = /(?<!\d)(\d{1,3})\s*[-–—]\s*(\d{1,3})\s*(?:сери(?:и|й|я)|сер\.?|эпизод(?:ы|ов)?|ep)?/gi;
    const r2 = /(?:серии|серий|эпизоды|episodes)\s*[:#№]?\s*(\d{1,3})\s*[-–—]\s*(\d{1,3})(?!\d)/gi;
    const list = [r1, r2];
    for (let i = 0; i < list.length; i++) {
      let m;
      while ((m = list[i].exec(text)) !== null) {
        const a = Number(m[1]);
        const b = Number(m[2]);
        if (a < b && b < 1900) {
          if (i === 1 || /сери|сер\.|эпизод|ep/i.test(m[0]) || (a <= 30 && b <= 30 && b - a >= 1)) return true;
        }
      }
    }
    return false;
  }

  function extractSeasonAndEpisode(text) {
    const seasons = new Set();
    const episodes = new Set();
    const sxe = /(?<![a-zа-яё0-9])s0*(\d{1,2})\s*[.\-_ ]?\s*e0*(\d{1,4})(?!\d)/gi;
    const xfmt = /(?<!\d)0*(\d{1,2})\s*[xх]\s*0*(\d{1,4})(?!\d)/gi;
    const sBef = /(?<!\d)0*(\d{1,2})\s*(?:сезон(?:а|е|ов)?|сез\.?|season)(?![a-zа-яё0-9])/gi;
    const sAft = /(?<![a-zа-яё0-9])(?:сезон|season)\s*[:#№\-]?\s*0*(\d{1,2})(?!\d)/gi;
    const eBef = /(?<!\d)0*(\d{1,4})\s*[-–—]?\s*(?:сери(?:я|и|ю|й)|сер\.?|эпизод(?:а|е|ов)?|эп\.?|episode|ep\.?)(?![a-zа-яё0-9])/gi;
    const eAft = /(?<![a-zа-яё0-9])(?:серия|серии|эпизод|episode|ep\.?)\s*[:#№\-]?\s*0*(\d{1,4})(?!\d)/gi;

    let m;
    [sxe, xfmt].forEach(function (re) {
      while ((m = re.exec(text)) !== null) {
        const sv = Number(m[1]), ev = Number(m[2]);
        if (sv >= 1 && sv <= 50) seasons.add(sv);
        if (ev >= 1 && ev <= 1899) episodes.add(ev);
      }
    });
    [sBef, sAft].forEach(function (re) {
      while ((m = re.exec(text)) !== null) {
        const sv = Number(m[1]);
        if (sv >= 1 && sv <= 50) seasons.add(sv);
      }
    });
    [eBef, eAft].forEach(function (re) {
      while ((m = re.exec(text)) !== null) {
        const ev = Number(m[1]);
        if (ev >= 1 && ev <= 1899) episodes.add(ev);
      }
    });
    return { seasons: seasons, episodes: episodes };
  }

  function setEqualsSingle(set, val) {
    return set.size === 1 && set.has(val);
  }

  function isJunkRuTubeCandidate(c, item, season, episode) {
    const titleNorm = norm(c.title);
    const metaNorm = norm((c.author || '') + ' ' + (c.category || '') + ' ' + (c.description || ''));
    const catNorm = norm(c.category || '');
    if (RT_JUNK_CATEGORIES.some(function (k) { return catNorm.indexOf(k) >= 0; })) return { ok: false, score: 0 };
    if (RT_JUNK_META_KEYWORDS.some(function (k) { return metaNorm.indexOf(k) >= 0; })) return { ok: false, score: 0 };
    if (RT_JUNK_KEYWORDS.some(function (k) { return titleNorm.indexOf(k) >= 0; })) return { ok: false, score: 0 };
    if (item.isSeries && containsEpisodeRange(titleNorm)) return { ok: false, score: 0 };
    const isForeign = !!(item.originalTitle && /[a-z]/i.test(item.originalTitle));
    if (isForeign && RT_FOREIGN_REMAKE_MARKERS.some(function (k) { return titleNorm.indexOf(k) >= 0; })) return { ok: false, score: 0 };

    const dur = Number(c.duration) || 0;
    const minDur = item.isSeries ? (item.isAnime ? 900 : 1000) : 3600;
    const maxDur = item.isSeries ? (item.isAnime ? 2700 : 5400) : 16000;
    if (dur <= 0 || dur < minDur || dur > maxDur) return { ok: false, score: 0 };

    const ruMatch = matchRuTubeTitle(titleNorm, item.title);
    const origMatch = item.originalTitle ? matchRuTubeTitle(titleNorm, item.originalTitle) : { ok: false, score: 0 };
    if (!ruMatch.ok && !origMatch.ok) return { ok: false, score: 0 };
    let score = Math.max(ruMatch.score, origMatch.score);

    const expectedYear = /^\d{4}/.test(String(item.year || '')) ? Number(String(item.year).slice(0, 4)) : null;
    const years = extractYears(titleNorm);
    if (expectedYear && years.length) {
      if (item.isSeries) {
        if (years.every(function (y) { return y < expectedYear - 1; })) return { ok: false, score: 0 };
        if (season === 1 && years.every(function (y) { return y > expectedYear + 2; })) return { ok: false, score: 0 };
        if (years.some(function (y) { return Math.abs(y - expectedYear) <= 1; })) score += 25;
      } else {
        if (years.indexOf(expectedYear) >= 0) score += 30;
        else if (years.some(function (y) { return Math.abs(y - expectedYear) === 1; })) score += 15;
        else return { ok: false, score: 0 };
      }
    }

    const parsed = extractSeasonAndEpisode(titleNorm);
    if (item.isSeries) {
      if (!setEqualsSingle(parsed.episodes, Number(episode))) return { ok: false, score: 0 };
      score += 100;
      if (parsed.seasons.size > 0) {
        if (!setEqualsSingle(parsed.seasons, Number(season))) return { ok: false, score: 0 };
        score += 60;
      } else {
        if (Number(season) !== 1) return { ok: false, score: 0 };
        score += 15;
      }
    } else {
      if (parsed.episodes.size > 0 || parsed.seasons.size > 0) return { ok: false, score: 0 };
      if (dur > 0 && dur <= 4560 && titleNorm.indexOf('фильм') < 0 && titleNorm.indexOf('hd') < 0) score -= 30;
    }

    if (catNorm.indexOf('фильм') >= 0 || catNorm.indexOf('сериал') >= 0) score += 20;
    return { ok: true, score: score };
  }

  async function resolveRuTubeFallback(item, season, episode) {
    const s = Number(season) || 1;
    const e = Number(episode) || 1;
    const yr = item.year && item.year !== '—' ? String(item.year).slice(0, 4) : '';
    const queries = item.isSeries
      ? [item.title + ' ' + s + ' сезон ' + e + ' серия', s === 1 ? (item.title + ' ' + e + ' серия') : '']
      : [item.title + (yr ? ' ' + yr : '') + ' фильм', item.title + (yr ? ' ' + yr : '')];
    const uniqQueries = [];
    queries.forEach(function (q) { const t = cleanStr(q); if (t && uniqQueries.indexOf(t) < 0) uniqQueries.push(t); });

    const candidates = [];
    const seenIds = new Set();
    for (let qi = 0; qi < uniqQueries.length; qi++) {
      try {
        const sr = await window.KSBridge.fetchJson('https://rutube.ru/api/search/video/?query=' + encodeURIComponent(uniqQueries[qi]) + '&format=json', {
          headers: { 'User-Agent': MOBILE_UA },
          timeoutMs: 10000
        });
        const list = sr.ok && sr.data && Array.isArray(sr.data.results) ? sr.data.results : [];
        list.forEach(function (x) {
          if (!x || !x.id || !x.title || seenIds.has(x.id)) return;
          seenIds.add(x.id);
          const cand = {
            id: x.id,
            title: x.title,
            duration: Number(x.duration) || 0,
            author: x.author && x.author.name ? x.author.name : '',
            category: x.category && x.category.name ? x.category.name : '',
            description: x.description || ''
          };
          const verdict = isJunkRuTubeCandidate(cand, item, s, e);
          if (verdict.ok) candidates.push({ cand: cand, score: verdict.score });
        });
      } catch (_e) {}
    }
    candidates.sort(function (a, b) { return b.score - a.score || b.cand.duration - a.cand.duration; });

    for (let i = 0; i < Math.min(5, candidates.length); i++) {
      const cid = candidates[i].cand.id;
      try {
        const pr = await window.KSBridge.fetchJson('https://rutube.ru/api/play/options/' + cid + '/?format=json&no_404=true', {
          headers: { 'User-Agent': MOBILE_UA, 'Referer': 'https://rutube.ru/' },
          timeoutMs: 8000
        });
        if (!pr.ok || !pr.data) continue;
        const d = pr.data;
        if (d.acl_access && d.acl_access.allowed === false) continue;
        if (d.drm_info) continue;
        if (d.detail) {
          const dt = norm(d.detail.type);
          const dn = norm(d.detail.name);
          if (dt.indexOf('subscription') >= 0 || dn.indexOf('подписк') >= 0 || dn.indexOf('premier') >= 0) continue;
        }
        const bal = d.video_balancer;
        const hls = bal && (bal.m3u8 || bal.hls);
        if (hls && /^https?:\/\//i.test(hls) && await verifyHls(hls)) {
          return { url: hls, sourceName: 'RuTube (HLS)', isHls: true };
        }
      } catch (_e) {}
    }
    return null;
  }

  async function resolveStream(item, season, episode, plan) {
    const kpId = item.kpId || extractKinopoiskIdFromPoster(item.posterURL);
    if (!item.isSeries) {
      if (kpId) {
        const res = await resolveByKinopoisk(kpId, false, 1, 1, item);
        if (res) return res;
      }
      const rt = await resolveRuTubeFallback(item, 1, 1);
      if (rt) return rt;
      throw new Error(kpId ? 'Не удалось загрузить поток для этого фильма. Попробуйте ещё раз.' : 'Для этого фильма не указан источник.');
    }
    const isAnime = item.isAnime || /^(anilibria_|shiki_|builtin_a)/.test(String(item.normalizedKey || ''));
    if (isAnime) {
      // 1. Поток уже есть в плане серий
      const planEp = plan && plan.kind === 'anilibria' ? findEpisode(plan, 1, episode) || findEpisode(plan, season, episode) : null;
      if (planEp && planEp.hls) {
        return { url: planEp.hls, qualities: planEp.qualities || [], sourceName: 'AniLibria (HLS)', isHls: true };
      }
      // 2. Обновляем список серий AniLibria
      let rid = plan && plan.releaseId ? plan.releaseId : null;
      if (!rid) {
        try { rid = await findAniLibriaRelease(item); } catch (_e) { rid = null; }
      }
      if (rid) {
        try {
          const eps = await fetchAniLibriaEpisodes(rid, true);
          const fresh = pickAniEpisode(eps, Number(episode));
          if (fresh && fresh.hls) {
            if (plan && plan.releaseId) {
              plan.seasons = [{
                season: 1,
                episodes: eps.map(function (e) { return { season: 1, episode: e.number, title: e.name, hls: e.hls, qualities: e.qualities || [] }; })
              }];
            }
            return { url: fresh.hls, qualities: fresh.qualities || [], sourceName: 'AniLibria (HLS)', isHls: true };
          }
        } catch (_e) {}
      }
      // 3. Резерв YummyAnime + Kodik HLS (для «Тетрадь смерти» и др. тайтлов вне AniLibria)
      try {
        const yk = await resolveYummyKodik(item, season, episode);
        if (yk) return yk;
      } catch (_e) {}
      if (kpId) {
        const res = await resolveByKinopoisk(kpId, true, season, episode, item);
        if (res) return res;
      }
      throw new Error('Не удалось найти серию ' + episode + '. Проверьте подключение к интернету и попробуйте ещё раз.');
    }
    if (kpId) {
      const res = await resolveByKinopoisk(kpId, true, season, episode, item);
      if (res) return res;
    }
    const rtSeries = await resolveRuTubeFallback(item, season, episode);
    if (rtSeries) return rtSeries;
    throw new Error('Источник видео не найден для этого тайтла.');
  }

  // Предмет из записи истории (например, пришедшей с другого устройства или после перезапуска).
  // Если тайтл есть во встроенном каталоге (по ключу или по названию/году), берём оттуда
  // постер, kpId и метаданные, но сохраняем ключ истории, чтобы не потерять прогресс.
  function itemFromHistory(h) {
    const rawKey = h.normalizedMediaKey || h.contentKey || '';
    const key = rawKey.replace(/_s\d+_e\d+$/i, '');
    const direct = byKey.get(rawKey) || byKey.get(key) || null;
    const cat = direct || findCatalogMatchByMeta(h.title, h.originalTitle, h.year, typeof h.isSeries === 'boolean' ? h.isSeries : null);
    let kpId = cat && cat.kpId ? Number(cat.kpId) : null;
    let m = /^kp_(\d+)$/.exec(key);
    if (!kpId && m) kpId = Number(m[1]);
    if (!kpId) kpId = extractKinopoiskIdFromPoster(h.posterURLString);
    if (!kpId && cat && cat.posterURL) kpId = extractKinopoiskIdFromPoster(cat.posterURL);
    const isAnime = /^(anilibria_|shiki_|builtin_a)/.test(key) || (cat ? !!cat.isAnime : false) || /аниме/i.test((cat && cat.genre) || h.genre || '');
    let aniLibriaId = null;
    m = /^anilibria_(\d+)$/.exec(key);
    if (m) aniLibriaId = Number(m[1]);
    return {
      id: key,
      normalizedKey: key,
      kpId: kpId,
      aniLibriaId: aniLibriaId,
      shikimoriId: cat ? cat.shikimoriId : undefined,
      providerName: (cat && cat.providerName) || h.providerName || '',
      title: (cat && cat.title) || h.title || 'Без названия',
      originalTitle: (cat && cat.originalTitle) || h.originalTitle || '',
      year: (cat && cat.year) || h.year || '—',
      rating: Number((cat && cat.rating) || h.rating) || 7.5,
      genre: (cat && cat.genre) || h.genre || '',
      description: (cat && cat.description) || h.descriptionText || '',
      isSeries: cat ? !!cat.isSeries : !!h.isSeries,
      isAnime: isAnime,
      seasonCounts: cat ? cat.seasonCounts : undefined,
      episodeCount: cat ? cat.episodeCount : undefined,
      posterURL: (cat && (cat.posterURL || cat.backdropURL)) || h.posterURLString || null,
      backdropURL: (cat && (cat.backdropURL || cat.posterURL)) || h.backdropURLString || null,
      pageURL: (cat && cat.pageURL) || ''
    };
  }

  window.KSProviders = {
    catalog: catalog,
    getShelves: getShelves,
    getItem: getItem,
    getRelated: getRelated,
    findCatalogMatchByMeta: findCatalogMatchByMeta,
    searchLocal: searchLocal,
    searchAll: searchAll,
    searchAniLibria: searchAniLibria,
    getEpisodePlan: getEpisodePlan,
    buildFallbackPlan: buildFallbackPlan,
    episodeTitle: episodeTitle,
    firstEpisode: firstEpisode,
    nextEpisode: nextEpisode,
    contentKeyFor: contentKeyFor,
    resolveStream: resolveStream,
    itemFromHistory: itemFromHistory,
    // для отладки/тестов
    _internal: {
      parseDatavexSeasons: parseDatavexSeasons,
      selectDatavexStream: selectDatavexStream,
      extractFallbackStreams: extractFallbackStreams,
      extractDatavexSeasonsJson: extractDatavexSeasonsJson,
      mapAniLibriaRelease: mapAniLibriaRelease,
      decodeEscapes: decodeEscapes,
      findEpisode: findEpisode,
      parseTurboPayload: parseTurboPayload,
      parseTurboQualities: parseTurboQualities,
      parseVeoveoConfig: parseVeoveoConfig,
      matchRuTubeTitle: matchRuTubeTitle,
      extractSeasonAndEpisode: extractSeasonAndEpisode,
      containsEpisodeRange: containsEpisodeRange,
      isJunkRuTubeCandidate: isJunkRuTubeCandidate
    }
  };
})();
