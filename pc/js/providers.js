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
  [catalog.movies, catalog.series, catalog.anime].forEach(function (list) {
    (list || []).forEach(function (item) {
      byKey.set(item.normalizedKey, item);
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

  // ---------------------------------------------------------------------------
  //  datavex (Kinopoisk ID → HLS)
  // ---------------------------------------------------------------------------

  const embedCache = new Map(); // url -> { ts, html }
  const datavexSeasonsCache = new Map(); // kpId -> { ts, data }

  function datavexEmbedUrl(kpId, isSeries, season, episode) {
    let url = CFG.DATA_VEX_BASE + kpId + '?theme=2';
    if (isSeries) url += '&season=' + encodeURIComponent(season) + '&episode=' + encodeURIComponent(episode);
    return url + '&sharing=false&fullscreenTitleOnly=true&noPreview=true';
  }

  async function fetchDatavexHtml(kpId, isSeries, season, episode) {
    const url = datavexEmbedUrl(kpId, isSeries, season, episode);
    const cached = embedCache.get(url);
    if (cached && Date.now() - cached.ts < 4 * 60 * 1000) return cached.html;

    let lastStatus = 0;
    for (let attempt = 0; attempt < 3; attempt++) {
      const res = await window.KSBridge.fetchText(url, {
        headers: {
          'User-Agent': MOBILE_UA,
          'Accept-Language': 'ru-RU,ru;q=0.9,en;q=0.8',
          'Referer': url
        },
        timeoutMs: 20000
      });
      lastStatus = res.status;
      if (res.ok && res.text && res.text.length > 500) {
        embedCache.set(url, { ts: Date.now(), html: res.text });
        return res.text;
      }
      const retryable = res.status === 0 || res.status === 422 || res.status === 429 || res.status === 408 || res.status >= 500;
      if (!retryable) break;
      if (attempt < 2) await sleep(300 * (attempt + 1));
    }
    throw new Error('Сервер видео (datavex) не ответил' + (lastStatus ? ' (код ' + lastStatus + ')' : '') + '. Попробуйте ещё раз.');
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
    if (!sObj || !Array.isArray(sObj.episodes)) return null;
    const eObj = sObj.episodes.find(function (e) {
      return e && (Number(e.episode) === Number(episode) || String(e.episode) === String(episode));
    });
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
      seen.add(cleaned);
      found.push(cleaned);
    }
    const m3u8Re = /https?:\/\/[^"'\s<>\\]+?\.m3u8(?:\?[^"'\s<>\\]*)?/gi;
    let m;
    while ((m = m3u8Re.exec(text)) !== null) add(m[0]);
    const mp4Re = /https?:\/\/[^"'\s<>\\]+?\.mp4(?=["'\s<>\\,]|$)/gi;
    while ((m = mp4Re.exec(text)) !== null) add(m[0]);
    // Сначала HLS, потом mp4
    const hls = found.filter(function (u) { return /\.m3u8(\?|$)/i.test(u); });
    const mp4 = found.filter(function (u) { return /\.mp4(\?|$)/i.test(u); });
    return hls.concat(mp4);
  }

  async function verifyHls(url) {
    const res = await window.KSBridge.fetchText(url, {
      headers: { 'User-Agent': MOBILE_UA, 'Accept': '*/*' },
      timeoutMs: 12000
    });
    return res.ok && /#EXTM3U/i.test(res.text.slice(0, 3000));
  }

  async function resolveDatavex(kpId, isSeries, season, episode) {
    const html = await fetchDatavexHtml(kpId, isSeries, season, episode);
    const seasons = parseDatavexSeasons(html);
    if (seasons) {
      const url = selectDatavexStream(seasons, season, episode);
      if (url) return { url: url, sourceName: 'Прямой поток (HLS)', isHls: true };
      if (isSeries) {
        throw new Error('В источнике нет серии ' + episode + ' (сезон ' + season + '). Возможно, серия ещё не вышла.');
      }
    }
    const candidates = extractFallbackStreams(html);
    // Для фильмов: первый m3u8 в HTML — master-плейлист
    for (let i = 0; i < Math.min(candidates.length, 5); i++) {
      const cand = candidates[i];
      if (/\.m3u8(\?|$)/i.test(cand)) {
        const ok = await verifyHls(cand);
        if (ok) return { url: cand, sourceName: 'Прямой поток (HLS)', isHls: true };
      } else if (/\.mp4(\?|$)/i.test(cand)) {
        return { url: cand, sourceName: 'Прямой поток (MP4)', isHls: false };
      }
    }
    throw new Error('Не удалось найти видеопоток для этого тайтла.');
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
        seasons: [{ season: 1, episodes: rangeEpisodes(1, animeEpisodeCount(item)) }]
      };
    }
    // Сериал (Kinopoisk / datavex)
    if (item.kpId) {
      const seasons = await fetchDatavexSeasons(item.kpId);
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
        seasons: [{ season: 1, episodes: rangeEpisodes(1, animeEpisodeCount(item)) }]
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

  async function resolveRuTubeFallback(item, season, episode) {
    const q = item.isSeries
      ? (item.title + ' ' + season + ' сезон ' + episode + ' серия')
      : (item.title + (item.year && item.year !== '—' ? ' ' + item.year : ''));
    const sr = await window.KSBridge.fetchJson('https://rutube.ru/api/search/video/?query=' + encodeURIComponent(q), {
      headers: { 'User-Agent': MOBILE_UA },
      timeoutMs: 12000
    });
    if (!sr.ok || !sr.data || !Array.isArray(sr.data.results)) return null;
    const minDur = item.isSeries ? 1000 : 3600;
    const nt = norm(item.title);
    const hits = sr.data.results.filter(function (x) {
      if (!x || !x.id || Number(x.duration) < minDur) return false;
      const vt = norm(x.title || '');
      if (vt.indexOf('трейлер') >= 0 || vt.indexOf('обзор') >= 0) return false;
      return vt.indexOf(nt.split(' ')[0]) >= 0;
    });
    for (let i = 0; i < Math.min(3, hits.length); i++) {
      const pr = await window.KSBridge.fetchJson('https://rutube.ru/api/play/options/' + hits[i].id + '/?format=json&no_404=true', {
        headers: { 'User-Agent': MOBILE_UA, 'Referer': 'https://rutube.ru/' },
        timeoutMs: 10000
      });
      const bal = pr.ok && pr.data && pr.data.video_balancer;
      const hls = bal && (bal.m3u8 || bal.hls);
      if (hls && /^https?:\/\//i.test(hls)) {
        return { url: hls, sourceName: 'RuTube (HLS)', isHls: true };
      }
    }
    return null;
  }

  async function resolveStream(item, season, episode, plan) {
    if (!item.isSeries) {
      if (item.kpId) {
        try { return await resolveDatavex(item.kpId, false, 1, 1); } catch (_e) {}
      }
      const rt = await resolveRuTubeFallback(item, 1, 1);
      if (rt) return rt;
      throw new Error(item.kpId ? 'Не удалось загрузить поток для этого фильма. Попробуйте ещё раз.' : 'Для этого фильма не указан источник.');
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
      const animeKp = item.kpId || extractKinopoiskIdFromPoster(item.posterURL);
      if (animeKp) {
        try { return await resolveDatavex(animeKp, true, season, episode); } catch (_e) {}
      }
      throw new Error('Не удалось найти серию ' + episode + '. Проверьте подключение к интернету и попробуйте ещё раз.');
    }
    if (item.kpId) {
      try { return await resolveDatavex(item.kpId, true, season, episode); } catch (_e) {}
    }
    const rtSeries = await resolveRuTubeFallback(item, season, episode);
    if (rtSeries) return rtSeries;
    throw new Error('Источник видео не найден для этого тайтла.');
  }

  // Предмет из записи истории (например, пришедшей с другого устройства или после перезапуска).
  function itemFromHistory(h) {
    const key = h.normalizedMediaKey || h.contentKey || '';
    let kpId = null;
    let m = /^kp_(\d+)$/.exec(key);
    if (m) kpId = Number(m[1]);
    if (!kpId) kpId = extractKinopoiskIdFromPoster(h.posterURLString);
    const isAnime = /^(anilibria_|shiki_|builtin_a)/.test(key) || /аниме/i.test(h.genre || '');
    let aniLibriaId = null;
    m = /^anilibria_(\d+)$/.exec(key);
    if (m) aniLibriaId = Number(m[1]);
    return {
      id: key,
      normalizedKey: key,
      kpId: kpId,
      aniLibriaId: aniLibriaId,
      providerName: h.providerName || '',
      title: h.title || 'Без названия',
      originalTitle: h.originalTitle || '',
      year: h.year || '—',
      rating: Number(h.rating) || 7.5,
      genre: h.genre || '',
      description: h.descriptionText || '',
      isSeries: !!h.isSeries,
      isAnime: isAnime,
      posterURL: h.posterURLString || null,
      backdropURL: h.backdropURLString || null,
      pageURL: ''
    };
  }

  window.KSProviders = {
    catalog: catalog,
    getShelves: getShelves,
    getItem: getItem,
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
      findEpisode: findEpisode
    }
  };
})();
