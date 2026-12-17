package com.local.kinostream.data

import com.local.kinostream.services.SourcesConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject

enum class MediaSourcePreference(val rawValue: String, val title: String) {
    AUTO("auto", "Авто (VK + RuTube)"),
    VK("vk", "Только VK Видео"),
    RUTUBE("rutube", "Только RuTube");

    companion object {
        fun fromRaw(raw: String?): MediaSourcePreference =
            entries.firstOrNull { it.rawValue == raw } ?: AUTO
    }
}

data class MediaModerationRule(
    val mediaKey: String,
    val preferredSourceRaw: String = "auto",
    val customURLString: String? = null,
    val blockedVideoIdsRaw: String = "",
    val updatedAt: Long = System.currentTimeMillis()
) {
    val preferredSource: MediaSourcePreference
        get() = MediaSourcePreference.fromRaw(preferredSourceRaw)

    val blockedVideoIds: Set<String>
        get() = blockedVideoIdsRaw
            .split(",")
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .toSet()

    fun withBlockedVideoId(id: String): MediaModerationRule {
        val updated = (blockedVideoIds + id).sorted().joinToString(",")
        return copy(blockedVideoIdsRaw = updated, updatedAt = System.currentTimeMillis())
    }
}

enum class ReportReason(val title: String) {
    WRONG_VERSION("Другой фильм / другая версия сериала"),
    WRONG_EPISODE("Не та серия или не тот сезон"),
    REACTION_OR_JUNK("Открылась реакция / обзор / трейлер"),
    PLAYBACK_ERROR("Видео не загружается или удалено"),
    OTHER("Другая проблема")
}

object VideoLinkConverter {
    private val vkRegex = Regex("""video(-?\d+)_(\d+)""")
    private val rutubeRegex = Regex("""rutube\.ru/video/([a-zA-Z0-9]+)""")

    fun normalize(input: String): Pair<String, Boolean>? {
        val trimmed = input.trim()
        if (trimmed.isEmpty()) return null

        val withScheme = if (trimmed.startsWith("http://") || trimmed.startsWith("https://")) {
            trimmed
        } else {
            "https://$trimmed"
        }

        val lower = withScheme.lowercase()
        if (lower.contains(".m3u8") || lower.contains(".mp4")) {
            return withScheme to true
        }

        if ((lower.contains("vk.com/video") || lower.contains("vkvideo.ru/video")) &&
            !lower.contains("video_ext.php")
        ) {
            val match = vkRegex.find(withScheme)
            if (match != null) {
                val oid = match.groupValues[1]
                val id = match.groupValues[2]
                return "https://vk.com/video_ext.php?oid=$oid&id=$id&hd=2&autoplay=1" to false
            }
        }

        if (lower.contains("rutube.ru/video/")) {
            val match = rutubeRegex.find(withScheme)
            if (match != null) {
                val videoId = match.groupValues[1]
                return "https://rutube.ru/play/embed/$videoId/?autoplay=1" to false
            }
        }

        return withScheme to false
    }
}

data class UserReportPayload(
    val mediaTitle: String,
    val originalTitle: String,
    val year: String,
    val isSeries: Boolean,
    val season: Int,
    val episode: Int,
    val voiceover: String,
    val reason: String,
    val comment: String,
    val currentSource: String,
    val badVideoId: String,
    val badVideoTitle: String,
    val badVideoURL: String,
    val timestamp: String
)

object ReportService {
    class ReportException(message: String) : Exception(message)

    suspend fun sendToGitHub(payload: UserReportPayload): String = withContext(Dispatchers.IO) {
        val repo = SourcesConfig.developerGithubRepo.trim()
        val token = SourcesConfig.developerGithubToken.trim()

        if (repo.isEmpty() || token.isEmpty()) {
            throw ReportException(
                "Отправка репортов пока не настроена в сборке (пустой developerGithubRepo/Token в SourcesConfig.kt)."
            )
        }

        val jsonPayload = JSONObject().apply {
            put("badVideoId", payload.badVideoId)
            put("badVideoTitle", payload.badVideoTitle)
            put("badVideoURL", payload.badVideoURL)
            put("comment", payload.comment)
            put("currentSource", payload.currentSource)
            put("episode", payload.episode)
            put("isSeries", payload.isSeries)
            put("mediaTitle", payload.mediaTitle)
            put("originalTitle", payload.originalTitle)
            put("reason", payload.reason)
            put("season", payload.season)
            put("timestamp", payload.timestamp)
            put("voiceover", payload.voiceover)
            put("year", payload.year)
        }.toString(2)

        val epTag = if (payload.isSeries) " С${payload.season} Э${payload.episode}" else ""
        val issueTitle = "[Репорт] ${payload.mediaTitle}$epTag — ${payload.reason}"
        val issueBody = """
            ### Жалоба пользователя из KinoStream (Android)

            * **Тайтл:** ${payload.mediaTitle} (${payload.originalTitle}, ${payload.year})
            * **Серия:** ${if (payload.isSeries) "Сезон ${payload.season}, Серия ${payload.episode}" else "Фильм"}
            * **Озвучка:** ${payload.voiceover}
            * **Причина:** ${payload.reason}
            * **Комментарий:** ${if (payload.comment.isEmpty()) "—" else payload.comment}
            * **Что открылось:** ${if (payload.badVideoTitle.isEmpty()) "Ничего" else payload.badVideoTitle} (${payload.currentSource})
            * **URL:** ${payload.badVideoURL}

            ```json
            $jsonPayload
            ```
        """.trimIndent()

        val bodyJson = JSONObject().apply {
            put("title", issueTitle)
            put("body", issueBody)
            put("labels", JSONArray().put("user-report"))
        }.toString()

        val request = Request.Builder()
            .url("https://api.github.com/repos/$repo/issues")
            .post(bodyJson.toRequestBody("application/json; charset=utf-8".toMediaType()))
            .header("Authorization", "Bearer $token")
            .header("Accept", "application/vnd.github+json")
            .build()

        HttpClientProvider.client.newCall(request).execute().use { response ->
            val respText = response.body?.string().orEmpty()
            if (!response.isSuccessful) {
                throw ReportException("Ошибка отправки (HTTP ${response.code}).")
            }
            val parsed = runCatching { JSONObject(respText) }.getOrNull()
            val number = parsed?.optInt("number", 0) ?: 0
            if (number > 0) "Репорт #$number отправлен. Спасибо!" else "Репорт отправлен. Спасибо!"
        }
    }
}
