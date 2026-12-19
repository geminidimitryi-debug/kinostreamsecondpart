# KinoStream для ПК (Windows)

Полноценная версия KinoStream для компьютера: тот же каталог, что в iOS/Android (105 фильмов,
33 сериала, 16 аниме + поиск аниме через AniLibria), плеер HLS, история просмотров с сохранением
таймкода остановки и синхронизация с Android / Android TV / iOS через сервер `server/server.py`.

Сделано на **Electron** (HTML + CSS + JavaScript без сборщика), источник видео — datavex (Kinopoisk ID)
и AniLibria API.

---

## Что умеет

* **Главное** — полки «Фильмы», «Сериалы», «Аниме» (те же подборки, что в мобильных приложениях).
* **Поиск** — по встроенному каталогу и через AniLibria (онлайн-поиск аниме).
* **Карточка тайтла** — описание, рейтинг, для сериалов — выбор сезона и серии (реальные списки серий
  и названия из datavex / AniLibria), прогресс по сериям.
* **Плеер** — HLS через hls.js, продолжение с места остановки, прогресс-бар с буфером, громкость,
  полноэкранный режим, «Пропустить интро» (+85 с), «Следующая серия» и автопереход в конце серии.
  Горячие клавиши: `Пробел` — пауза, `←`/`→` — ±10 с, `↑`/`↓` — громкость, `M` — звук, `F` — весь экран,
  `Esc` — закрыть плеер/карточку.
* **Моё** — история просмотров: сезон/серия, процент и таймкод остановки, «Продолжить», удаление.
* **Настройки** — регистрация по почте с кодом, вход, синхронизация, выход, переключатель
  автоперехода серий. Адрес сервера встроен в приложение.
* **Синхронизация** — тот же протокол, что в iOS/Android: прогресс уходит на сервер во время
  просмотра (не чаще раза в ~3,5 с) и при удалении, подтягивается при запуске и открытии «Моё».
  Конфликты решаются по времени последнего просмотра, удаления синхронизируются через «надгробия».

---

## Адрес сервера и данные почты

| Что | Где |
|---|---|
| **Публичный адрес сервера** (встроен в приложения) | `https://desktop-goem5ab.tail20214e.ts.net` — через Tailscale Funnel на ноутбуке, работает из любой сети. В коде: ПК `pc/js/config.js` → `SYNC_DEFAULT_SERVER_URL`, iOS `KinoStream/Services/AccountSync.swift` → `SyncConfig.defaultServerURL`, Android `android/.../services/SyncConfig.kt` → `defaultServerURL`. Поле ввода адреса из настроек убрано: приложение всегда использует встроенный адрес, а старый сохранённый локальный адрес заменяется автоматически. |
| **Почта Яндекса** для кодов подтверждения | `server/config.json` на ноутбуке: `smtp.username`, `smtp.password`, `smtp.from_email`. Подробно — `server/README.md`. В самом ПК-приложении почтовые данные не хранятся. |

Пока почта на сервере не настроена, сервер работает в отладочном режиме и показывает код
подтверждения прямо на экране приложения и в консоли сервера — синхронизацию можно проверить сразу.

Запуск сервера: `server/start_server.bat` (Windows) или `python server.py` в папке `server`.
Проверка: `https://desktop-goem5ab.tail20214e.ts.net/api/health` (на ноутбуке также
`http://127.0.0.1:8080/api/health`).

---

## Сборка

Сборка выполняется автоматически в **GitHub Actions** (workflow `.github/workflows/build-pc.yml`):

1. Откройте вкладку **Actions** репозитория → **Build PC (Windows)** → последний успешный запуск.
2. Скачайте артефакт **`KinoStream-PC-Windows`** (`KinoStream-PC-win32-x64.zip`).
3. Распакуйте архив и запустите **`KinoStream.exe`**.
   Приложение без цифровой подписи, поэтому Windows SmartScreen может показать предупреждение:
   «Подробнее» → «Выполнить в любом случае».

Локальная сборка (нужен Node.js 20+ и интернет):

```powershell
cd pc
npm install
npm run package      # результат: pc/dist/KinoStream-win32-x64/KinoStream.exe
```

Запуск без упаковки (для разработки):

```powershell
cd pc
npm install
npm start
```

---

## Структура

```
pc/
├── main.js              главный процесс Electron: окно, IPC-прокси запросов, User-Agent мобильного Safari
├── preload.js           безопасный мост window.ks (fetchText, appInfo, openExternal)
├── index.html           разметка: шапка, Главное, Поиск, Моё, Настройки, карточка тайтла, плеер
├── styles.css           тёмная тема (стекло только на интерактивных элементах, плеере и панелях)
├── js/config.js         настройки: SYNC_DEFAULT_SERVER_URL, адреса источников, ключи localStorage
├── js/bridge.js         fetch через IPC Electron (без CORS) или window.fetch в браузере
├── js/providers.js      каталог, поиск, AniLibria API, datavex (Kinopoisk ID → HLS), план серий
├── js/sync.js           аккаунт, история в localStorage, синхронизация с сервером
├── js/app.js            интерфейс, карточка тайтла, плеер hls.js
├── data/catalog.js      каталог из Android-версии (генерируется tools/generate_catalog.py из MediaProvider.kt)
├── data/catalog.json    тот же каталог в JSON
├── vendor/hls.min.js    hls.js 1.5.20 (локально, без интернета)
├── fonts/               Inter 400–800 (woff2, кириллица + латиница, лицензия SIL OFL) — аналог SF Pro
└── tools/generate_catalog.py  генератор каталога из MediaProvider.kt
```

### Технические детали

* **Шрифт.** Единый шрифт во всём приложении (включая поля ввода и кнопки): сначала установленный
  `SF Pro Display / SF Pro Text / SF Pro`, затем встроенный `Inter` (свободный аналог SF Pro, файлы
  в `pc/fonts`, интернет не нужен), на macOS — системный SF Pro через `-apple-system`
  (`html[data-platform="darwin"]`). Размеры и насыщенности сведены к единой шкале
  (13 / 14 / 15 / 17 / 18 / 20 / 30 px; 400 / 600 / 700), цифры таймкодов и рейтингов табличные.

* **User-Agent.** Окно Electron использует User-Agent мобильного Safari (iPhone), как и Android-версия:
  CDN datavex (`cdnr.interkh.com`) отдаёт сегменты HLS только с мобильным User-Agent, с обычным
  UA Chromium отвечает `410 Gone`. Это задано в `main.js` (`MOBILE_UA`).
* **CORS.** Запросы к AniLibria, datavex и серверу синхронизации идут через IPC-прокси главного
  процесса (`ks:fetch`), а воспроизведение — с `webSecurity: false`, поэтому ограничения CORS не мешают.
* **Хранилище.** История и настройки — в `localStorage` (ключи `ks_history_v1`, `ks_sync_token`,
  `ks_sync_user`, `ks_sync_server_url`, `ks_sync_pending_deleted`, `ks_sync_last_at`, `ks_autoplay_next`).
* **Обновление каталога.** Если в Android-версии поменялся `MediaProvider.kt`:
  `python tools/generate_catalog.py` (из папки `pc`).
