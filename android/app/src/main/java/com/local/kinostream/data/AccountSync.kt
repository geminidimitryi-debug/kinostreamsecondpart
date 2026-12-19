package com.local.kinostream.data

import android.content.Context
import android.content.SharedPreferences
import com.local.kinostream.services.SyncConfig
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.math.max

data class SyncUser(
    val id: Int,
    val email: String,
    val name: String
)

data class AccountState(
    val serverUrl: String = "",
    val token: String? = null,
    val user: SyncUser? = null,
    val busy: Boolean = false,
    val codeSentTo: String? = null,
    val debugCode: String? = null,
    val message: String? = null,
    val isError: Boolean = false,
    val isSyncing: Boolean = false,
    val lastSyncAt: Long = 0L
) {
    val isLoggedIn: Boolean get() = !token.isNullOrEmpty()
}

/**
 * Аккаунт и синхронизация истории просмотров с сервером KinoStream (server/server.py на ноутбуке).
 *
 * Протокол: POST /api/auth/register, /api/auth/resend, /api/auth/verify, /api/auth/login,
 * /api/auth/logout, GET /api/me, POST /api/sync (Bearer-токен).
 */
object AccountSync {
    private const val PREFS = "kinostream_account"
    private const val KEY_SERVER = "server_url"
    private const val KEY_TOKEN = "token"
    private const val KEY_USER = "user_json"
    private const val KEY_PENDING_DELETED = "pending_deleted"
    private const val KEY_LAST_SYNC = "last_sync_at"

    private val _state = MutableStateFlow(AccountState())
    val state: StateFlow<AccountState> = _state.asStateFlow()

    private lateinit var prefs: SharedPreferences
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val syncMutex = Mutex()

    @Volatile
    private var lastSyncAttemptAt = 0L

    private val http: OkHttpClient by lazy {
        HttpClientProvider.client.newBuilder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(25, TimeUnit.SECONDS)
            .writeTimeout(20, TimeUnit.SECONDS)
            .build()
    }

    private class ApiException(val code: String, override val message: String, val status: Int = 0) : Exception(message)

    fun init(context: Context) {
        if (::prefs.isInitialized) return
        prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val storedUrl = prefs.getString(KEY_SERVER, null)
        var savedUrl = storedUrl ?: SyncConfig.defaultServerURL
        // Сохранённый «петлевой» адрес (127.x / localhost) с телефона/ТВ не работает —
        // заменяем на встроенный адрес сервера. Лишний /api/health в адресе просто отрезаем.
        if (!storedUrl.isNullOrBlank()) {
            if (SyncConfig.defaultServerURL.isNotEmpty() && isLoopbackUrl(storedUrl)) {
                savedUrl = SyncConfig.defaultServerURL
                prefs.edit().putString(KEY_SERVER, savedUrl).apply()
            } else {
                val normalizedStored = normalizeServerUrl(storedUrl)
                if (normalizedStored.isNotEmpty() && normalizedStored != storedUrl) {
                    savedUrl = normalizedStored
                    prefs.edit().putString(KEY_SERVER, savedUrl).apply()
                }
            }
        }
        val user = prefs.getString(KEY_USER, null)?.let { raw ->
            runCatching { parseUser(JSONObject(raw)) }.getOrNull()
        }
        _state.value = AccountState(
            serverUrl = normalizeServerUrl(savedUrl),
            token = prefs.getString(KEY_TOKEN, null)?.takeIf { it.isNotEmpty() },
            user = user,
            lastSyncAt = prefs.getLong(KEY_LAST_SYNC, 0L)
        )
    }

    private fun isLoopbackUrl(raw: String): Boolean {
        val host = android.net.Uri.parse(normalizeServerUrl(raw)).host?.lowercase() ?: return false
        return host == "localhost" || host == "0.0.0.0" || host == "::1" || host.startsWith("127.")
    }

    private fun normalizeServerUrl(raw: String): String {
        var value = raw.trim()
        // Если вставили полный адрес проверки вида http://IP:8080/api/health — оставляем адрес сервера.
        val apiIdx = value.lowercase().indexOf("/api/health")
        if (apiIdx >= 0) value = value.substring(0, apiIdx)
        value = value.trimEnd('/')
        if (value.isNotEmpty() &&
            !value.lowercase().startsWith("http://") &&
            !value.lowercase().startsWith("https://")
        ) {
            value = "http://$value"
        }
        return value
    }

    fun updateServerUrl(raw: String) {
        if (!::prefs.isInitialized) return
        val normalized = normalizeServerUrl(raw)
        if (normalized != _state.value.serverUrl) {
            _state.update { it.copy(serverUrl = normalized) }
        }
        prefs.edit().putString(KEY_SERVER, normalized).apply()
    }

    private fun parseUser(o: JSONObject): SyncUser = SyncUser(
        id = o.optInt("id", 0),
        email = o.optString("email", ""),
        name = o.optString("name", "")
    )

    // MARK: - HTTP

    private fun execute(method: String, path: String, body: JSONObject? = null, auth: Boolean = false): JSONObject {
        val base = normalizeServerUrl(_state.value.serverUrl)
        if (base.isEmpty()) {
            throw ApiException("no_server", "Укажите адрес сервера синхронизации (например, http://192.168.1.50:8080)")
        }
        val builder = Request.Builder().url(base + path).header("Accept", "application/json")
        val jsonType = "application/json; charset=utf-8".toMediaType()
        when (method) {
            "GET" -> builder.get()
            else -> builder.post((body ?: JSONObject()).toString().toRequestBody(jsonType))
        }
        if (auth) {
            val token = _state.value.token
            if (token.isNullOrEmpty()) throw ApiException("unauthorized", "Требуется вход в аккаунт", 401)
            builder.header("Authorization", "Bearer $token")
        }
        val response = try {
            http.newCall(builder.build()).execute()
        } catch (e: IOException) {
            throw ApiException(
                "network",
                "Нет связи с сервером ($base). Проверьте, что сервер запущен и адрес указан верно."
            )
        }
        response.use { resp ->
            val text = resp.body?.string().orEmpty()
            val json = runCatching { JSONObject(text) }.getOrElse { JSONObject() }
            if (!resp.isSuccessful) {
                val code = json.optString("error").takeIf { it.isNotEmpty() && it != "null" } ?: "http_${resp.code}"
                val msg = json.optString("message").takeIf { it.isNotEmpty() && it != "null" } ?: "Ошибка сервера (${resp.code})"
                throw ApiException(code, msg, resp.code)
            }
            return json
        }
    }

    private fun optNullableString(o: JSONObject, name: String): String? =
        o.optString(name, "").takeIf { it.isNotEmpty() && it != "null" }

    // MARK: - Регистрация и вход

    suspend fun register(email: String, password: String, name: String) = withContext(Dispatchers.IO) {
        if (!::prefs.isInitialized) return@withContext
        val cleanEmail = email.trim().lowercase()
        _state.update { it.copy(busy = true, message = null, isError = false) }
        try {
            val json = execute(
                "POST", "/api/auth/register",
                JSONObject().apply {
                    put("email", cleanEmail)
                    put("password", password)
                    put("name", name.trim())
                }
            )
            val debug = optNullableString(json, "debugCode")
            val sentTo = optNullableString(json, "email") ?: cleanEmail
            _state.update {
                it.copy(
                    busy = false,
                    codeSentTo = sentTo,
                    debugCode = debug,
                    message = if (debug != null) {
                        "Почта на сервере не настроена — код показан на экране."
                    } else {
                        "Код подтверждения отправлен на $sentTo. Проверьте почту."
                    },
                    isError = false
                )
            }
        } catch (e: ApiException) {
            _state.update { it.copy(busy = false, message = e.message, isError = true) }
        } catch (e: Exception) {
            _state.update { it.copy(busy = false, message = "Ошибка: ${e.message ?: "неизвестная"}", isError = true) }
        }
    }

    suspend fun resendCode(email: String) = withContext(Dispatchers.IO) {
        if (!::prefs.isInitialized) return@withContext
        val cleanEmail = email.trim().lowercase()
        _state.update { it.copy(busy = true, message = null, isError = false) }
        try {
            val json = execute("POST", "/api/auth/resend", JSONObject().apply { put("email", cleanEmail) })
            val debug = optNullableString(json, "debugCode")
            val sentTo = optNullableString(json, "email") ?: cleanEmail
            _state.update {
                it.copy(
                    busy = false,
                    codeSentTo = sentTo,
                    debugCode = debug,
                    message = if (debug != null) {
                        "Код показан на экране (почта не настроена)."
                    } else {
                        "Код отправлен повторно на $sentTo."
                    },
                    isError = false
                )
            }
        } catch (e: ApiException) {
            _state.update { it.copy(busy = false, message = e.message, isError = true) }
        }
    }

    private fun applyAuth(json: JSONObject) {
        val token = json.optString("token", "")
        val userJson = json.optJSONObject("user")
        val user = userJson?.let { parseUser(it) }
        prefs.edit()
            .putString(KEY_TOKEN, token)
            .putString(KEY_USER, userJson?.toString() ?: "")
            .apply()
        _state.update {
            it.copy(
                token = token,
                user = user,
                codeSentTo = null,
                debugCode = null,
                message = "Вход выполнен. Синхронизация запущена.",
                isError = false
            )
        }
    }

    suspend fun verify(email: String, code: String) = withContext(Dispatchers.IO) {
        if (!::prefs.isInitialized) return@withContext
        val cleanEmail = email.trim().lowercase()
        _state.update { it.copy(busy = true, message = null, isError = false) }
        try {
            val json = execute(
                "POST", "/api/auth/verify",
                JSONObject().apply {
                    put("email", cleanEmail)
                    put("code", code.trim())
                }
            )
            applyAuth(json)
            _state.update { it.copy(busy = false) }
            scheduleSync()
        } catch (e: ApiException) {
            _state.update { it.copy(busy = false, message = e.message, isError = true) }
        } catch (e: Exception) {
            _state.update { it.copy(busy = false, message = "Ошибка: ${e.message ?: "неизвестная"}", isError = true) }
        }
    }

    suspend fun login(email: String, password: String) = withContext(Dispatchers.IO) {
        if (!::prefs.isInitialized) return@withContext
        val cleanEmail = email.trim().lowercase()
        _state.update { it.copy(busy = true, message = null, isError = false) }
        try {
            val json = execute(
                "POST", "/api/auth/login",
                JSONObject().apply {
                    put("email", cleanEmail)
                    put("password", password)
                }
            )
            applyAuth(json)
            _state.update { it.copy(busy = false) }
            scheduleSync()
        } catch (e: ApiException) {
            if (e.code == "not_verified") {
                // Email ещё не подтверждён — отправляем код повторно и просим ввести его.
                val resp = runCatching {
                    execute("POST", "/api/auth/resend", JSONObject().apply { put("email", cleanEmail) })
                }.getOrNull()
                val debug = resp?.let { optNullableString(it, "debugCode") }
                val sentTo = resp?.let { optNullableString(it, "email") } ?: cleanEmail
                _state.update {
                    it.copy(
                        busy = false,
                        codeSentTo = sentTo,
                        debugCode = debug,
                        message = if (debug != null) {
                            "Подтвердите email. Код показан на экране (почта не настроена)."
                        } else {
                            "Email не подтверждён. Новый код отправлен на почту — введите его."
                        },
                        isError = false
                    )
                }
            } else {
                _state.update { it.copy(busy = false, message = e.message, isError = true) }
            }
        } catch (e: Exception) {
            _state.update { it.copy(busy = false, message = "Ошибка: ${e.message ?: "неизвестная"}", isError = true) }
        }
    }

    suspend fun logout() = withContext(Dispatchers.IO) {
        if (!::prefs.isInitialized) return@withContext
        runCatching { execute("POST", "/api/auth/logout", auth = true) }
        prefs.edit().remove(KEY_TOKEN).remove(KEY_USER).apply()
        _state.update {
            it.copy(
                token = null,
                user = null,
                codeSentTo = null,
                debugCode = null,
                busy = false,
                isSyncing = false,
                message = "Вы вышли из аккаунта. История на этом устройстве сохранена.",
                isError = false
            )
        }
    }

    // MARK: - Очередь удалений

    @Synchronized
    private fun loadPendingDeleted(): Map<String, Long> {
        if (!::prefs.isInitialized) return emptyMap()
        val raw = prefs.getString(KEY_PENDING_DELETED, null) ?: return emptyMap()
        return runCatching {
            val o = JSONObject(raw)
            val result = mutableMapOf<String, Long>()
            val keys = o.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                val v = o.optLong(k, 0L)
                if (v > 0L) result[k] = v
            }
            result
        }.getOrDefault(emptyMap())
    }

    @Synchronized
    private fun savePendingDeleted(map: Map<String, Long>) {
        if (!::prefs.isInitialized) return
        val o = JSONObject()
        for ((k, v) in map) o.put(k, v)
        prefs.edit().putString(KEY_PENDING_DELETED, o.toString()).apply()
    }

    /** Запомнить удаление записи истории и отправить его на сервер. */
    fun recordDeletion(contentKey: String) {
        if (!::prefs.isInitialized) return
        val pending = loadPendingDeleted().toMutableMap()
        pending[contentKey] = System.currentTimeMillis()
        savePendingDeleted(pending)
        if (!_state.value.token.isNullOrEmpty() && _state.value.serverUrl.isNotEmpty()) {
            scheduleSync()
        }
    }

    // MARK: - Синхронизация

    /**
     * Плановая отправка прогресса во время просмотра: не чаще одного раза в ~3.5 секунды,
     * лишние вызовы схлопываются в один sync.
     */
    fun scheduleSync() {
        if (!::prefs.isInitialized) return
        if (_state.value.token.isNullOrEmpty() || _state.value.serverUrl.isEmpty()) return
        val requestedAt = System.currentTimeMillis()
        scope.launch {
            syncMutex.withLock {
                if (lastSyncAttemptAt > requestedAt) return@withLock
                val wait = 3500L - (System.currentTimeMillis() - lastSyncAttemptAt)
                if (wait > 0) {
                    delay(wait)
                    if (lastSyncAttemptAt > requestedAt) return@withLock
                }
                lastSyncAttemptAt = System.currentTimeMillis()
                runCatching { syncNowLocked(silent = true) }
            }
        }
    }

    /** Ручная / запускная синхронизация (кнопка «Синхронизировать сейчас», старт приложения). */
    suspend fun syncNow(silent: Boolean = false) = withContext(Dispatchers.IO) {
        if (!::prefs.isInitialized) return@withContext
        if (_state.value.token.isNullOrEmpty() || _state.value.serverUrl.isEmpty()) return@withContext
        syncMutex.withLock {
            lastSyncAttemptAt = System.currentTimeMillis()
            syncNowLocked(silent)
        }
    }

    private fun syncNowLocked(silent: Boolean) {
        if (_state.value.token.isNullOrEmpty() || _state.value.serverUrl.isEmpty()) return
        _state.update {
            if (silent) it.copy(isSyncing = true) else it.copy(isSyncing = true, message = "Синхронизация…", isError = false)
        }
        try {
            val local = KinoDatabase.history.value
            val localByKey = local.associateBy { it.contentKey }
            val pending = loadPendingDeleted()
            val deletedArray = JSONArray()
            val sent = mutableMapOf<String, Long>()
            for ((key, deletedAt) in pending) {
                val localItem = localByKey[key]
                if (localItem != null && localItem.lastWatchedAt > deletedAt) continue // пересмотрено после удаления
                deletedArray.put(JSONObject().apply {
                    put("contentKey", key)
                    put("deletedAt", deletedAt)
                })
                sent[key] = deletedAt
            }
            val itemsArray = JSONArray()
            for (item in local) itemsArray.put(itemToJson(item))
            val body = JSONObject().apply {
                put("items", itemsArray)
                put("deleted", deletedArray)
            }

            val resp = execute("POST", "/api/sync", body, auth = true)

            // Применяем ответ сервера: более свежие записи и удаления с других устройств.
            val serverItems = resp.optJSONArray("items") ?: JSONArray()
            for (i in 0 until serverItems.length()) {
                val o = serverItems.optJSONObject(i) ?: continue
                val key = o.optString("contentKey", "")
                if (key.isEmpty()) continue
                val serverUpdated = o.optLong("updatedAt", o.optLong("lastWatchedAt", 0L))
                val existing = KinoDatabase.history.value.firstOrNull { it.contentKey == key }
                if (existing == null || serverUpdated > existing.lastWatchedAt) {
                    KinoDatabase.upsertHistory(jsonToItem(o))
                }
            }
            val serverDeleted = resp.optJSONArray("deleted") ?: JSONArray()
            for (i in 0 until serverDeleted.length()) {
                val o = serverDeleted.optJSONObject(i) ?: continue
                val key = o.optString("contentKey", "")
                val deletedAt = o.optLong("deletedAt", 0L)
                val existing = KinoDatabase.history.value.firstOrNull { it.contentKey == key } ?: continue
                if (existing.lastWatchedAt <= deletedAt) {
                    KinoDatabase.deleteHistory(key)
                }
            }

            // Чистим доставленные удаления (и устаревшие, если запись пересмотрена).
            val stillPending = loadPendingDeleted().toMutableMap()
            for ((key, sentAt) in sent) {
                if (stillPending[key] == sentAt) stillPending.remove(key)
            }
            val localNow = KinoDatabase.history.value.associateBy { it.contentKey }
            for ((key, deletedAt) in stillPending.toList()) {
                val localItem = localNow[key]
                if (localItem != null && localItem.lastWatchedAt > deletedAt) {
                    stillPending.remove(key)
                }
            }
            savePendingDeleted(stillPending)

            val now = System.currentTimeMillis()
            prefs.edit().putLong(KEY_LAST_SYNC, now).apply()
            _state.update {
                it.copy(
                    isSyncing = false,
                    lastSyncAt = now,
                    message = "Синхронизировано: ${serverItems.length()} записей",
                    isError = false
                )
            }
        } catch (e: ApiException) {
            if (e.status == 401 || e.code == "unauthorized") {
                prefs.edit().remove(KEY_TOKEN).remove(KEY_USER).apply()
                _state.update {
                    it.copy(
                        isSyncing = false,
                        token = null,
                        user = null,
                        message = "Сессия истекла — войдите заново.",
                        isError = true
                    )
                }
            } else if (!silent) {
                _state.update { it.copy(isSyncing = false, message = "Ошибка синхронизации: ${e.message}", isError = true) }
            } else {
                _state.update { it.copy(isSyncing = false) }
            }
        } catch (e: Exception) {
            if (!silent) {
                _state.update {
                    it.copy(
                        isSyncing = false,
                        message = "Ошибка синхронизации: ${e.message ?: "неизвестная ошибка"}",
                        isError = true
                    )
                }
            } else {
                _state.update { it.copy(isSyncing = false) }
            }
        }
    }

    // MARK: - Преобразование записей

    private fun itemToJson(item: WatchHistoryItem): JSONObject = JSONObject().apply {
        put("contentKey", item.contentKey)
        put("normalizedMediaKey", item.normalizedMediaKey)
        put("title", item.title)
        put("originalTitle", item.originalTitle)
        put("year", item.year)
        put("rating", item.rating)
        put("genre", item.genre)
        put("descriptionText", item.descriptionText)
        put("posterURLString", item.posterURLString ?: JSONObject.NULL)
        put("backdropURLString", item.backdropURLString ?: JSONObject.NULL)
        put("isSeries", item.isSeries)
        put("season", item.season)
        put("episode", item.episode)
        put("lastPositionSeconds", item.lastPositionSeconds)
        put("totalDurationSeconds", item.totalDurationSeconds)
        put("providerName", item.providerName)
        put("voiceoverName", item.voiceoverName)
        put("lastWatchedAt", item.lastWatchedAt)
        put("updatedAt", item.lastWatchedAt)
    }

    private fun jsonToItem(o: JSONObject): WatchHistoryItem {
        fun str(name: String, fallback: String = ""): String {
            val v = o.optString(name, "")
            return if (v.isEmpty() || v == "null") fallback else v
        }
        val key = o.optString("contentKey", "")
        val rawTs = o.optLong("lastWatchedAt", o.optLong("updatedAt", 0L))
        val ts = if (rawTs > 0L) rawTs else System.currentTimeMillis()
        val rating = o.optDouble("rating", 7.5).let { if (it.isNaN()) 7.5 else it }
        val position = o.optDouble("lastPositionSeconds", 0.0).let { if (it.isNaN()) 0.0 else max(0.0, it) }
        val duration = o.optDouble("totalDurationSeconds", 0.0).let { if (it.isNaN()) 0.0 else max(0.0, it) }
        return WatchHistoryItem(
            contentKey = key,
            normalizedMediaKey = str("normalizedMediaKey", key),
            title = str("title", "Без названия"),
            originalTitle = str("originalTitle"),
            year = str("year", "—"),
            rating = rating,
            genre = str("genre"),
            descriptionText = str("descriptionText"),
            posterURLString = str("posterURLString").takeIf { it.isNotEmpty() },
            backdropURLString = str("backdropURLString").takeIf { it.isNotEmpty() },
            isSeries = o.optBoolean("isSeries", false),
            season = max(1, o.optInt("season", 1)),
            episode = max(1, o.optInt("episode", 1)),
            lastPositionSeconds = position,
            totalDurationSeconds = duration,
            providerName = str("providerName"),
            voiceoverName = str("voiceoverName"),
            lastWatchedAt = ts
        )
    }
}
