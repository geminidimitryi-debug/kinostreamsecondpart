package com.local.kinostream.services

import android.net.Uri
import com.local.kinostream.data.HttpClientProvider
import com.local.kinostream.data.PlayerSettings
import com.local.kinostream.data.optCleanString
import com.local.kinostream.data.optNullableString
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.ceil

object AnimeSourcesResolver {

    suspend fun resolveAniLibria(
        title: String,
        originalTitle: String,
        season: Int,
        episode: Int
    ): ResolvedVideo? = withContext(Dispatchers.IO) {
        val queries = listOf(title, originalTitle)
            .map { it.trim() }
            .filter { it.isNotEmpty() }

        for (query in queries) {
            val found = searchAniLibria(
                query = query,
                expectedTitle = title,
                expectedOriginal = originalTitle,
                season = season,
                episode = episode
            )
            if (found != null) return@withContext found
        }
        null
    }

    suspend fun resolveKodik(
        shikimoriId: String?,
        title: String,
        season: Int,
        episode: Int,
        preferredVoiceover: String
    ): List<ResolvedVideo> = withContext(Dispatchers.IO) {
        val token = PlayerSettings.effectiveKodikToken
        if (token.isEmpty()) return@withContext emptyList()

        val uriBuilder = Uri.parse("https://kodikapi.com/search").buildUpon()
            .appendQueryParameter("token", token)
            .appendQueryParameter("with_episodes", "true")
        if (!shikimoriId.isNullOrEmpty()) {
            uriBuilder.appendQueryParameter("shikimori_id", shikimoriId)
        } else {
            uriBuilder.appendQueryParameter("title", title)
            uriBuilder.appendQueryParameter("types", "anime-serial,anime")
        }

        val req = Request.Builder()
            .url(uriBuilder.build().toString())
            .build()

        runCatching {
            val client = HttpClientProvider.client.newBuilder()
                .readTimeout(10, TimeUnit.SECONDS)
                .build()
            client.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@use emptyList()
                val body = resp.body?.string().orEmpty()
                val root = JSONObject(body)
                val results = root.optJSONArray("results") ?: return@use emptyList()
                val preferredNorm = preferredVoiceover.lowercase()
                val videos = mutableListOf<ResolvedVideo>()

                for (i in 0 until results.length()) {
                    val item = results.optJSONObject(i) ?: continue
                    val id = item.optCleanString("id")
                    val itemTitle = item.optCleanString("title")
                    val studio = item.optJSONObject("translation")?.optNullableString("title") ?: "Kodik"
                    var linkStr = item.optCleanString("link")

                    val seasonsObj = item.optJSONObject("seasons")
                    val seasonEps = seasonsObj?.optJSONObject(season.toString())?.optJSONObject("episodes")
                    val epLink = seasonEps?.optCleanString(episode.toString()).orEmpty()
                    if (epLink.isNotEmpty()) {
                        linkStr = epLink
                    } else if (season == 1 && seasonsObj != null) {
                        val firstKey = seasonsObj.keys().asSequence().firstOrNull()
                        val firstEps = firstKey?.let { seasonsObj.optJSONObject(it)?.optJSONObject("episodes") }
                        val firstEpLink = firstEps?.optCleanString(episode.toString()).orEmpty()
                        if (firstEpLink.isNotEmpty()) {
                            linkStr = firstEpLink
                        }
                    } else if (season > 1) {
                        continue
                    }

                    if (linkStr.startsWith("//")) linkStr = "https:$linkStr"
                    if (!linkStr.startsWith("http")) continue

                    var score = 200
                    val studioLow = studio.lowercase()
                    if (preferredNorm.isNotEmpty() &&
                        (studioLow.contains(preferredNorm) || preferredNorm.contains(studioLow))
                    ) {
                        score += 120
                    }

                    videos.add(
                        ResolvedVideo(
                            id = "kodik_${id}_${season}_$episode",
                            sourceName = "Kodik • $studio",
                            title = "$itemTitle ($studio) — $episode серия",
                            durationSeconds = 1440,
                            embedURL = linkStr,
                            directStreamURL = null,
                            score = score
                        )
                    )
                }
                videos.sortedByDescending { it.score }
            }
        }.getOrElse { emptyList() }
    }

    private data class ReleaseSummary(
        val id: Int,
        val year: Int?,
        val typeValue: String,
        val mainName: String,
        val englishName: String
    )

    /// GET с повтором при 429/5xx — AniLibria периодически ограничивает частоту запросов.
    private fun httpGetWithRetry(client: okhttp3.OkHttpClient, url: String): String? {
        for (attempt in 0 until 3) {
            val req = Request.Builder()
                .url(url)
                .header("User-Agent", HttpClientProvider.MOBILE_USER_AGENT)
                .header("Accept", "application/json")
                .build()
            val pair = runCatching {
                client.newCall(req).execute().use { resp ->
                    val code = resp.code
                    val body = if (code in 200..299) resp.body?.string().orEmpty() else ""
                    code to body
                }
            }.getOrNull()
            if (pair != null) {
                val (code, body) = pair
                if (code in 200..299 && body.isNotEmpty()) return body
                val retryable = code == 429 || code == 408 || code in 500..599
                if (!retryable) return null
            }
            if (attempt < 2) {
                try {
                    Thread.sleep(350L * (attempt + 1))
                } catch (_: InterruptedException) {
                    return null
                }
            }
        }
        return null
    }

    private fun searchAniLibria(
        query: String,
        expectedTitle: String,
        expectedOriginal: String,
        season: Int,
        episode: Int
    ): ResolvedVideo? {
        val searchUrl = Uri.parse("https://anilibria.top/api/v1/app/search/releases").buildUpon()
            .appendQueryParameter("query", query)
            .build()
            .toString()

        val client = HttpClientProvider.client.newBuilder()
            .readTimeout(10, TimeUnit.SECONDS)
            .build()

        val releases: List<ReleaseSummary> = runCatching {
            val body = httpGetWithRetry(client, searchUrl)?.trim().orEmpty()
            if (!body.startsWith("[")) return@runCatching emptyList<ReleaseSummary>()
            val arr = JSONArray(body)
            (0 until arr.length()).mapNotNull { idx ->
                val o = arr.optJSONObject(idx) ?: return@mapNotNull null
                val nameObj = o.optJSONObject("name")
                val yearVal = if (o.has("year") && !o.isNull("year")) o.optInt("year") else null
                ReleaseSummary(
                    id = o.optInt("id"),
                    year = yearVal,
                    typeValue = o.optJSONObject("type")?.optCleanString("value").orEmpty(),
                    mainName = nameObj?.optCleanString("main").orEmpty(),
                    englishName = nameObj?.optCleanString("english").orEmpty()
                )
            }
        }.getOrElse { return null }

        if (releases.isEmpty()) return null

        val matching = releases.filter { rel ->
            val ru = rel.mainName
            val en = rel.englishName
            titlesMatch(ru, expectedTitle) ||
                titlesMatch(en, expectedOriginal) ||
                titlesMatch(ru, expectedOriginal) ||
                titlesMatch(en, expectedTitle)
        }
        if (matching.isEmpty()) return null

        val tvReleases = matching
            .filter { it.typeValue.ifEmpty { "TV" }.uppercase() != "MOVIE" }
            .sortedBy { it.year ?: 9999 }

        val pool = if (tvReleases.isEmpty()) matching else tvReleases

        val chosen = if (season == 1) {
            pool.firstOrNull { rel ->
                val full = normalize("${rel.mainName} ${rel.englishName}")
                !full.contains("2 сезон") && !full.contains("3 сезон") && !full.contains("4 сезон") &&
                    !full.contains("season 2") && !full.contains("season 3") && !full.contains("season 4")
            } ?: pool.firstOrNull()
        } else {
            val explicit = pool.firstOrNull { rel ->
                val full = normalize("${rel.mainName} ${rel.englishName}")
                full.contains("$season сезон") ||
                    full.contains("сезон $season") ||
                    full.contains("season $season") ||
                    full.contains(" $season")
            }
            explicit ?: if (pool.size >= season) pool[season - 1] else null
        } ?: return null

        val detailUrl = "https://anilibria.top/api/v1/anime/releases/${chosen.id}"
        val detailBody = httpGetWithRetry(client, detailUrl) ?: return null
        return runCatching {
            val detail = JSONObject(detailBody)
            val eps = detail.optJSONArray("episodes") ?: return@runCatching null
            var targetEp: JSONObject? = null
            for (i in 0 until eps.length()) {
                val ep = eps.optJSONObject(i) ?: continue
                val ord = if (ep.has("ordinal") && !ep.isNull("ordinal")) ep.optDouble("ordinal").toInt() else null
                val sort = if (ep.has("sort_order") && !ep.isNull("sort_order")) ep.optInt("sort_order") else null
                if (ord == episode || sort == episode) {
                    targetEp = ep
                    break
                }
            }
            val ep = targetEp ?: return@runCatching null
            val rawStream = ep.optNullableString("hls_1080")
                ?: ep.optNullableString("hls_720")
                ?: ep.optNullableString("hls_480")
                ?: return@runCatching null

            if (!rawStream.startsWith("http")) return@runCatching null

            val releaseTitle = detail.optJSONObject("name")?.optNullableString("main") ?: query
            val epNameRaw = ep.optCleanString("name")
            val epName = if (epNameRaw.isNotEmpty()) " — $epNameRaw" else ""
            val dur = if (ep.has("duration") && !ep.isNull("duration")) ep.optInt("duration") else 1440

            ResolvedVideo(
                id = "anilibria_${detail.optInt("id")}_$episode",
                sourceName = "AniLibria (HLS)",
                title = "$releaseTitle • $episode серия$epName",
                durationSeconds = dur,
                embedURL = rawStream,
                directStreamURL = rawStream,
                streamHeaders = mapOf("User-Agent" to HttpClientProvider.MOBILE_USER_AGENT),
                score = 350
            )
        }.getOrNull()
    }

    private fun normalize(text: String): String =
        text.lowercase().replace('ё', 'е')

    private val stopWords = setOf("в", "на", "и", "с", "о", "по", "the", "a", "an", "of", "no", "tv", "сезон", "season")
    private val nonAlnumRegex = Regex("""[^\p{L}\p{N}]+""")

    private fun tokens(text: String): List<String> =
        normalize(text).split(nonAlnumRegex).filter { it.length >= 2 && !stopWords.contains(it) }

    private fun titlesMatch(candidate: String, expected: String): Boolean {
        val candTokens = tokens(candidate)
        val expTokens = tokens(expected)
        if (candTokens.isEmpty() || expTokens.isEmpty()) return false

        var matched = 0
        for (word in expTokens) {
            val found = candTokens.any { tok ->
                if (tok == word) return@any true
                if (word.length >= 5 && tok.length >= 5) {
                    val stem = word.substring(0, word.length - 2)
                    if (tok.startsWith(stem) && abs(tok.length - word.length) <= 2) return@any true
                }
                false
            }
            if (found) matched++
        }

        val required = if (expTokens.size <= 3) expTokens.size else ceil(expTokens.size * 0.8).toInt()
        return matched >= required
    }
}
