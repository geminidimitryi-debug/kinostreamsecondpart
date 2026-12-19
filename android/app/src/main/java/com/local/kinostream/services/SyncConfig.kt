package com.local.kinostream.services

/**
 * Настройки синхронизации KinoStream для Android / Android TV.
 */
object SyncConfig {
    /**
     * Адрес сервера синхронизации KinoStream (ноутбук с запущенным `server/server.py`).
     *
     * Встроен в приложение: поле ввода адреса в настройках убрано, приложение всегда
     * подключается по этому адресу. Публичный HTTPS-адрес через Tailscale Funnel
     * работает из любой сети (нужны включённый ноутбук, сервер и Tailscale Funnel).
     */
    const val defaultServerURL: String = "https://desktop-goem5ab.tail20214e.ts.net"

    /**
     * Данные почты Яндекс НЕ хранятся в приложении — они вписываются в `server/config.json`
     * на ноутбуке (поля `smtp.username` и `smtp.password`).
     */
    const val emailHint: String = "Коды подтверждения отправляет сервер на ноутбуке через Яндекс Почту."
}
