import Foundation
import SwiftData
import Combine

// MARK: - Конфигурация синхронизации

enum SyncConfig {
    /// Адрес сервера синхронизации KinoStream (ноутбук с запущенным `server/server.py`).
    ///
    /// Сюда можно вписать адрес по умолчанию, например: "http://192.168.1.50:8080"
    /// (подробная инструкция — в файле `server/README.md`).
    /// Адрес также можно менять прямо в приложении: Настройки → Аккаунт и синхронизация.
    /// Если оставить пустую строку, приложение попросит ввести адрес сервера.
    static let defaultServerURL = "http://192.168.0.19:8080"

    /// Данные почты Яндекс НЕ хранятся в приложении — они вписываются в `server/config.json`
    /// на ноутбуке (поля `smtp.username` и `smtp.password`).
    static let emailHint = "Коды подтверждения отправляет сервер на ноутбуке через Яндекс Почту."
}

// MARK: - Модели ответов сервера

struct SyncUser: Codable, Equatable {
    let id: Int
    let email: String
    let name: String
}

struct SyncServerError: LocalizedError {
    let code: String
    let message: String
    let statusCode: Int

    var errorDescription: String? { message }
    var isNotVerified: Bool { code == "not_verified" }
    var isUnauthorized: Bool { statusCode == 401 || code == "unauthorized" }
}

private struct SyncRegisterResponse: Decodable {
    let status: String
    let email: String
    let ttlMinutes: Int?
    let debugCode: String?
}

private struct SyncAuthResponse: Decodable {
    let token: String
    let user: SyncUser
}

private struct SyncMeResponse: Decodable {
    let user: SyncUser
}

struct SyncItemDTO: Codable {
    var contentKey: String
    var normalizedMediaKey: String?
    var title: String?
    var originalTitle: String?
    var year: String?
    var rating: Double?
    var genre: String?
    var descriptionText: String?
    var posterURLString: String?
    var backdropURLString: String?
    var isSeries: Bool?
    var season: Int?
    var episode: Int?
    var lastPositionSeconds: Double?
    var totalDurationSeconds: Double?
    var providerName: String?
    var voiceoverName: String?
    var lastWatchedAt: Int64?
    var updatedAt: Int64?
}

private struct SyncDeletedDTO: Decodable {
    let contentKey: String
    let deletedAt: Int64
}

private struct SyncResponse: Decodable {
    let items: [SyncItemDTO]
    let deleted: [SyncDeletedDTO]
    let serverTime: Int64?
}

private struct SyncErrorBody: Decodable {
    let error: String?
    let message: String?
}

// MARK: - Аккаунт и синхронизация

final class AccountSync: ObservableObject {
    static let shared = AccountSync()

    private enum Keys {
        static let serverURL = "kp_sync_server_url"
        static let token = "kp_sync_token"
        static let user = "kp_sync_user"
        static let pendingDeletions = "kp_sync_pending_deletions"
        static let lastSyncAt = "kp_sync_last_at"
    }

    @Published var serverURL: String
    @Published private(set) var token: String?
    @Published private(set) var user: SyncUser?
    @Published private(set) var codeSentTo: String?
    @Published private(set) var debugCode: String?
    @Published private(set) var isBusy = false
    @Published private(set) var isSyncing = false
    @Published var statusMessage: String?
    @Published private(set) var lastSyncAt: Date?

    private let defaults = UserDefaults.standard
    private var pendingDeletions: [String: Int64] = [:]
    private var syncTask: Task<Void, Never>?
    private var syncQueued = false

    var isLoggedIn: Bool { token != nil }

    private init() {
        var initialURL = defaults.string(forKey: Keys.serverURL) ?? SyncConfig.defaultServerURL
        // Сохранённый «петлевой» адрес (127.x / localhost) с iPhone не работает —
        // заменяем на встроенный адрес сервера. Лишний /api/health в адресе просто отрезаем.
        var needsSaveURL = false
        if !initialURL.isEmpty && !SyncConfig.defaultServerURL.isEmpty && Self.isLoopbackURL(initialURL) {
            initialURL = SyncConfig.defaultServerURL
            needsSaveURL = true
        } else {
            let normalizedStored = Self.normalizeServerURL(initialURL)
            if !normalizedStored.isEmpty && normalizedStored != initialURL {
                initialURL = normalizedStored
                needsSaveURL = true
            }
        }
        serverURL = Self.normalizeServerURL(initialURL)
        token = defaults.string(forKey: Keys.token)
        if let data = defaults.data(forKey: Keys.user),
           let decoded = try? JSONDecoder().decode(SyncUser.self, from: data) {
            user = decoded
        }
        if let ts = defaults.object(forKey: Keys.lastSyncAt) as? Double, ts > 0 {
            lastSyncAt = Date(timeIntervalSince1970: ts)
        }
        if let data = defaults.data(forKey: Keys.pendingDeletions),
           let decoded = try? JSONDecoder().decode([String: Int64].self, from: data) {
            pendingDeletions = decoded
        }
        if let saved = defaults.string(forKey: Keys.serverURL), !saved.isEmpty {
            serverURL = Self.normalizeServerURL(saved)
        }
        if needsSaveURL {
            defaults.set(serverURL, forKey: Keys.serverURL)
        }
    }

    // MARK: Настройки сервера

    func setServerURL(_ raw: String) {
        let normalized = Self.normalizeServerURL(raw)
        if normalized != serverURL {
            serverURL = normalized
        }
        defaults.set(normalized, forKey: Keys.serverURL)
    }

    static func isLoopbackURL(_ raw: String) -> Bool {
        guard let host = URLComponents(string: normalizeServerURL(raw))?.host?.lowercased() else { return false }
        return host == "localhost" || host == "0.0.0.0" || host == "::1" || host.hasPrefix("127.")
    }

    static func normalizeServerURL(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Если вставили полный адрес проверки вида http://IP:8080/api/health — оставляем адрес сервера.
        if let range = value.range(of: "/api/health", options: [.caseInsensitive]) {
            value = String(value[..<range.lowerBound])
        }
        while value.hasSuffix("/") { value.removeLast() }
        if !value.isEmpty && !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://") {
            value = "http://" + value
        }
        return value
    }

    private var baseURL: String {
        Self.normalizeServerURL(defaults.string(forKey: Keys.serverURL) ?? serverURL)
    }

    private func requireBaseURL() throws -> String {
        let url = baseURL
        if url.isEmpty {
            throw SyncServerError(code: "no_server", message: "Укажите адрес сервера синхронизации (например, http://192.168.1.50:8080)", statusCode: 0)
        }
        return url
    }

    // MARK: HTTP

    private func request<T: Decodable>(
        _ method: String,
        _ path: String,
        body: [String: Any]? = nil,
        auth: Bool = false,
        timeout: TimeInterval = 25
    ) async throws -> T {
        let base = try requireBaseURL()
        guard let url = URL(string: base + path) else {
            throw SyncServerError(code: "bad_server", message: "Некорректный адрес сервера: \(base)", statusCode: 0)
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
        } else if method != "GET" {
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data("{}".utf8)
        }
        if auth, let token {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw SyncServerError(code: "network", message: "Нет связи с сервером (\(base)). Проверьте, что сервер запущен и адрес указан верно.", statusCode: 0)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if !(200...299).contains(status) {
            let parsed = try? JSONDecoder().decode(SyncErrorBody.self, from: data)
            throw SyncServerError(
                code: parsed?.error ?? "http_\(status)",
                message: parsed?.message ?? "Ошибка сервера (\(status))",
                statusCode: status
            )
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw SyncServerError(code: "bad_response", message: "Сервер вернул неожиданный ответ", statusCode: status)
        }
    }

    // MARK: Регистрация / вход

    @MainActor
    func register(email: String, password: String, name: String) async throws {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        isBusy = true
        defer { isBusy = false }
        let resp: SyncRegisterResponse = try await request(
            "POST", "/api/auth/register",
            body: ["email": cleanEmail, "password": password, "name": name.trimmingCharacters(in: .whitespacesAndNewlines)]
        )
        codeSentTo = resp.email
        debugCode = resp.debugCode
        if resp.debugCode != nil {
            statusMessage = "Почта на сервере не настроена — код показан на экране."
        } else {
            statusMessage = "Код подтверждения отправлен на \(resp.email). Проверьте почту."
        }
    }

    @MainActor
    func resendCode(email: String) async throws {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        isBusy = true
        defer { isBusy = false }
        let resp: SyncRegisterResponse = try await request("POST", "/api/auth/resend", body: ["email": cleanEmail])
        codeSentTo = resp.email
        debugCode = resp.debugCode
        statusMessage = resp.debugCode != nil ? "Код показан на экране (почта не настроена)." : "Код отправлен повторно на \(resp.email)."
    }

    @MainActor
    func verify(email: String, code: String) async throws {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        isBusy = true
        defer { isBusy = false }
        let resp: SyncAuthResponse = try await request(
            "POST", "/api/auth/verify",
            body: ["email": cleanEmail, "code": cleanCode]
        )
        applyAuth(resp)
        codeSentTo = nil
        debugCode = nil
        statusMessage = "Вход выполнен. Запускаем синхронизацию…"
        syncTask?.cancel()
        syncTask = nil
        syncQueued = false
    }

    @MainActor
    func login(email: String, password: String) async throws {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        isBusy = true
        defer { isBusy = false }
        do {
            let resp: SyncAuthResponse = try await request(
                "POST", "/api/auth/login",
                body: ["email": cleanEmail, "password": password]
            )
            applyAuth(resp)
            codeSentTo = nil
            debugCode = nil
            statusMessage = "Вход выполнен. Запускаем синхронизацию…"
            syncTask?.cancel()
            syncTask = nil
            syncQueued = false
        } catch let err as SyncServerError where err.isNotVerified {
            // Email ещё не подтверждён — отправляем код повторно и просим ввести его.
            let resp: SyncRegisterResponse? = try? await request("POST", "/api/auth/resend", body: ["email": cleanEmail])
            codeSentTo = resp?.email ?? cleanEmail
            debugCode = resp?.debugCode
            statusMessage = resp?.debugCode != nil
                ? "Подтвердите email. Код показан на экране (почта не настроена)."
                : "Email не подтверждён. Новый код отправлен на почту — введите его."
            throw SyncServerError(code: "code_required", message: "Введите код из письма", statusCode: 403)
        }
    }

    @MainActor
    func logout() async {
        if token != nil {
            struct EmptyResponse: Decodable {}
            do {
                let _: EmptyResponse = try await request("POST", "/api/auth/logout", auth: true)
            } catch {
                // Игнорируем сетевые ошибки при выходе — локально сессию всё равно сбрасываем.
            }
        }
        token = nil
        user = nil
        codeSentTo = nil
        debugCode = nil
        defaults.removeObject(forKey: Keys.token)
        defaults.removeObject(forKey: Keys.user)
        syncTask?.cancel()
        syncTask = nil
        syncQueued = false
        statusMessage = "Вы вышли из аккаунта. История на этом устройстве сохранена."
    }

    @MainActor
    private func applyAuth(_ resp: SyncAuthResponse) {
        token = resp.token
        user = resp.user
        defaults.set(resp.token, forKey: Keys.token)
        if let data = try? JSONEncoder().encode(resp.user) {
            defaults.set(data, forKey: Keys.user)
        }
    }

    @MainActor
    private func handleUnauthorized() {
        token = nil
        user = nil
        defaults.removeObject(forKey: Keys.token)
        defaults.removeObject(forKey: Keys.user)
        statusMessage = "Сессия истекла — войдите заново."
    }

    // MARK: Синхронизация истории

    /// Автоматическая синхронизация при запуске приложения / открытии раздела «Моё».
    @MainActor
    func autoSync(modelContext: ModelContext) async {
        guard token != nil, !baseURL.isEmpty, !isSyncing else { return }
        do {
            let me: SyncMeResponse = try await request("GET", "/api/me", auth: true)
            if user != me.user {
                user = me.user
                if let data = try? JSONEncoder().encode(me.user) {
                    defaults.set(data, forKey: Keys.user)
                }
            }
            await syncNow(modelContext: modelContext, silent: true)
        } catch let err as SyncServerError where err.isUnauthorized {
            handleUnauthorized()
        } catch {
            // Сервер недоступен (например, ноутбук выключен) — работаем локально, без навязчивых ошибок.
        }
    }

    /// Плановая отправка прогресса во время просмотра (с задержкой и троттлингом).
    @MainActor
    func scheduleSync(modelContext: ModelContext) {
        guard token != nil, !baseURL.isEmpty else { return }
        if syncTask != nil {
            syncQueued = true
            return
        }
        syncTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            while !Task.isCancelled {
                self.syncQueued = false
                if self.isSyncing {
                    self.syncQueued = true
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    continue
                }
                await self.syncNow(modelContext: modelContext, silent: true)
                if !self.syncQueued { break }
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
            self.syncTask = nil
        }
    }

    /// Запомнить удаление записи истории и отправить его на сервер.
    @MainActor
    func recordDeletion(contentKey: String, modelContext: ModelContext) {
        pendingDeletions[contentKey] = Self.nowMs()
        persistPendingDeletions()
        Task { @MainActor [weak self] in
            await self?.syncNow(modelContext: modelContext, silent: true)
        }
    }

    /// Полная синхронизация: отправляет локальные записи и удаления, применяет ответ сервера.
    @MainActor
    func syncNow(modelContext: ModelContext, silent: Bool = false) async {
        guard token != nil, !baseURL.isEmpty else { return }
        if isSyncing {
            syncQueued = true
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        if !silent { statusMessage = "Синхронизация…" }

        do {
            let localItems = (try? modelContext.fetch(FetchDescriptor<WatchHistoryItem>())) ?? []
            var localByKey: [String: WatchHistoryItem] = [:]
            for item in localItems { localByKey[item.contentKey] = item }

            // 1. Удаления, которые ещё не доставлены на сервер.
            var deletedPayload: [[String: Any]] = []
            var sentTombstones: [String: Int64] = [:]
            for (key, deletedAt) in pendingDeletions {
                if let localItem = localByKey[key] {
                    let localMs = Self.ms(localItem.lastWatchedAt)
                    if localMs > deletedAt { continue } // запись пересмотрена после удаления
                }
                deletedPayload.append(["contentKey": key, "deletedAt": deletedAt])
                sentTombstones[key] = deletedAt
            }

            // 2. Локальные записи истории.
            let itemsPayload = localItems.map { Self.payload(from: $0) }
            let body: [String: Any] = ["items": itemsPayload, "deleted": deletedPayload]

            let resp: SyncResponse = try await request("POST", "/api/sync", body: body, auth: true)

            // 3. Применяем ответ сервера (более свежие записи и удаления с других устройств).
            var changed = false
            for dto in resp.items {
                let serverMs = dto.updatedAt ?? dto.lastWatchedAt ?? 0
                if let existing = localByKey[dto.contentKey] {
                    if serverMs > Self.ms(existing.lastWatchedAt) {
                        Self.apply(dto, to: existing)
                        changed = true
                    }
                } else {
                    modelContext.insert(Self.makeItem(from: dto))
                    changed = true
                }
            }
            for tomb in resp.deleted {
                if let existing = localByKey[tomb.contentKey], Self.ms(existing.lastWatchedAt) <= tomb.deletedAt {
                    modelContext.delete(existing)
                    changed = true
                }
            }
            if changed {
                try? modelContext.save()
            }

            // 4. Чистим доставленные удаления (и устаревшие, если запись пересмотрена).
            for (key, sentAt) in sentTombstones where pendingDeletions[key] == sentAt {
                pendingDeletions.removeValue(forKey: key)
            }
            for (key, deletedAt) in pendingDeletions {
                if let localItem = localByKey[key], Self.ms(localItem.lastWatchedAt) > deletedAt {
                    pendingDeletions.removeValue(forKey: key)
                }
            }
            persistPendingDeletions()

            lastSyncAt = Date()
            defaults.set(lastSyncAt!.timeIntervalSince1970, forKey: Keys.lastSyncAt)
            statusMessage = "Синхронизировано: \(resp.items.count) записей"
        } catch let err as SyncServerError where err.isUnauthorized {
            handleUnauthorized()
        } catch let err as SyncServerError {
            if !silent || statusMessage == "Синхронизация…" {
                statusMessage = "Ошибка синхронизации: \(err.message)"
            }
        } catch {
            if !silent || statusMessage == "Синхронизация…" {
                statusMessage = "Ошибка синхронизации: \(error.localizedDescription)"
            }
        }
    }

    @MainActor
    private func persistPendingDeletions() {
        if let data = try? JSONEncoder().encode(pendingDeletions) {
            defaults.set(data, forKey: Keys.pendingDeletions)
        }
    }

    // MARK: Преобразование записей

    static func nowMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
    }

    static func ms(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000.0).rounded())
    }

    private static func payload(from item: WatchHistoryItem) -> [String: Any] {
        let ts = ms(item.lastWatchedAt)
        var d: [String: Any] = [
            "contentKey": item.contentKey,
            "normalizedMediaKey": item.normalizedMediaKey,
            "title": item.title,
            "originalTitle": item.originalTitle,
            "year": item.year,
            "rating": item.rating,
            "genre": item.genre,
            "descriptionText": item.descriptionText,
            "isSeries": item.isSeries,
            "season": item.season,
            "episode": item.episode,
            "lastPositionSeconds": item.lastPositionSeconds,
            "totalDurationSeconds": item.totalDurationSeconds,
            "providerName": item.providerName,
            "voiceoverName": item.voiceoverName,
            "lastWatchedAt": ts,
            "updatedAt": ts
        ]
        if let poster = item.posterURLString { d["posterURLString"] = poster }
        if let backdrop = item.backdropURLString { d["backdropURLString"] = backdrop }
        return d
    }

    private static func apply(_ dto: SyncItemDTO, to item: WatchHistoryItem) {
        if let v = dto.normalizedMediaKey, !v.isEmpty { item.normalizedMediaKey = v }
        if let v = dto.title, !v.isEmpty { item.title = v }
        if let v = dto.originalTitle { item.originalTitle = v }
        if let v = dto.year, !v.isEmpty { item.year = v }
        if let v = dto.rating { item.rating = v }
        if let v = dto.genre { item.genre = v }
        if let v = dto.descriptionText { item.descriptionText = v }
        if let v = dto.posterURLString { item.posterURLString = v }
        if let v = dto.backdropURLString { item.backdropURLString = v }
        if let v = dto.isSeries { item.isSeries = v }
        if let v = dto.season { item.season = max(1, v) }
        if let v = dto.episode { item.episode = max(1, v) }
        if let v = dto.lastPositionSeconds { item.lastPositionSeconds = max(0, v) }
        if let v = dto.totalDurationSeconds { item.totalDurationSeconds = max(0, v) }
        if let v = dto.providerName { item.providerName = v }
        if let v = dto.voiceoverName { item.voiceoverName = v }
        let ts = dto.lastWatchedAt ?? dto.updatedAt
        if let ts { item.lastWatchedAt = Date(timeIntervalSince1970: Double(ts) / 1000.0) }
    }

    private static func makeItem(from dto: SyncItemDTO) -> WatchHistoryItem {
        let ts = dto.lastWatchedAt ?? dto.updatedAt ?? nowMs()
        return WatchHistoryItem(
            contentKey: dto.contentKey,
            normalizedMediaKey: dto.normalizedMediaKey?.isEmpty == false ? (dto.normalizedMediaKey ?? dto.contentKey) : dto.contentKey,
            title: dto.title?.isEmpty == false ? (dto.title ?? "Без названия") : "Без названия",
            originalTitle: dto.originalTitle ?? "",
            year: dto.year?.isEmpty == false ? (dto.year ?? "—") : "—",
            rating: dto.rating ?? 7.5,
            genre: dto.genre ?? "",
            descriptionText: dto.descriptionText ?? "",
            posterURLString: dto.posterURLString,
            backdropURLString: dto.backdropURLString,
            isSeries: dto.isSeries ?? false,
            season: max(1, dto.season ?? 1),
            episode: max(1, dto.episode ?? 1),
            lastPositionSeconds: max(0, dto.lastPositionSeconds ?? 0),
            totalDurationSeconds: max(0, dto.totalDurationSeconds ?? 0),
            providerName: dto.providerName ?? "",
            voiceoverName: dto.voiceoverName ?? "",
            lastWatchedAt: Date(timeIntervalSince1970: Double(ts) / 1000.0)
        )
    }
}
