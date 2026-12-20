// Настройки KinoStream для ПК.
(function () {
  'use strict';

  window.KSConfig = {
    // =========================================================================
    //  АДРЕС СЕРВЕРА СИНХРОНИЗАЦИИ (ноутбук с запущенным server/server.py)
    // =========================================================================
    //  Адрес встроен в приложение (поле ввода в настройках убрано): приложение всегда
    //  подключается по нему. Публичный HTTPS-адрес через Tailscale Funnel работает
    //  из любой сети (нужны включённый ноутбук, сервер и Tailscale Funnel).
    //  Инструкция по запуску сервера — в файле server/README.md.
    SYNC_DEFAULT_SERVER_URL: 'https://desktop-goem5ab.tail20214e.ts.net',

    // =========================================================================
    //  ПОЧТА ЯНДЕКС (для кодов подтверждения)
    // =========================================================================
    //  Данные почты НЕ хранятся в приложении — они вписываются в server/config.json
    //  на ноутбуке: поля "smtp.username" (логин@yandex.ru) и "smtp.password"
    //  (пароль приложения Яндекса), а также "smtp.from_email".
    EMAIL_HINT: 'Коды подтверждения отправляет сервер на ноутбуке через Яндекс Почту (server/config.json).',

    // Источники видео
    DATA_VEX_BASE: 'https://api.kinogram.best/embed/kp/',
    COLLAPS_BASES: [
      'https://api.kinogram.best/embed/kp/',
      'https://api.nextembed.ws/embed/kp/',
      'https://api.ortified.ws/embed/kp/',
      'https://api.datavex.ws/embed/kp/'
    ],
    KINOBOX_BASES: [
      'https://fbphdplay.top/api/players',
      'https://api.kinobox.tv/api/players'
    ],
    ANILIBRIA_API: 'https://anilibria.top/api/v1',
    ANILIBRIA_IMAGE_BASE: 'https://anilibria.top',

    // Плеер
    AUTO_NEXT_KEY: 'ks_autoplay_next',
    SYNC_THROTTLE_MS: 3500
  };
})();
