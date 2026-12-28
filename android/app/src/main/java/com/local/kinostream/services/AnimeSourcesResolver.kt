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
            val low = "$ru $en".lowercase().replace('ё', 'е')
            if (rel.id == 5158 || ((low.contains("тетрадь смерти") || low.contains("death note")) && rel.typeValue.equals("MOVIE", ignoreCase = true))) {
                return@filter false
            }
            titlesMatch(ru, expectedTitle) ||
                titlesMatch(en, expectedOriginal) ||
                titlesMatch(ru, expectedOriginal) ||
                titlesMatch(en, expectedTitle)
        }
        if (matching.isEmpty()) return null

        val tvReleases = matching
            .filter { it.typeValue.ifEmpty { "TV" }.uppercase() != "MOVIE" }
            .sortedBy { it.year ?: 9999 }

        val pool = if (tvReleases.isEmpty()) return null else tvReleases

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
            val qMap = linkedMapOf<String, String>()
            ep.optNullableString("hls_1080")?.takeIf { it.startsWith("http") }?.let { qMap["1080p"] = it }
            ep.optNullableString("hls_720")?.takeIf { it.startsWith("http") }?.let { qMap["720p"] = it }
            ep.optNullableString("hls_480")?.takeIf { it.startsWith("http") }?.let { qMap["480p"] = it }
            val rawStream = qMap.values.firstOrNull() ?: return@runCatching null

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
                qualityOptions = qMap,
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

    // MARK: - Бесплатный резервный источник аниме (Yani.tv + Kodik прямой HLS)

    private val yaniVideosCache = java.util.concurrent.ConcurrentHashMap<Int, JSONArray>()

    suspend fun resolveYaniKodik(
        title: String,
        originalTitle: String,
        season: Int,
        episode: Int,
        preferredVoiceover: String
    ): List<ResolvedVideo> = withContext(Dispatchers.IO) {
        val client = HttpClientProvider.client.newBuilder()
            .readTimeout(12, TimeUnit.SECONDS)
            .build()

        val queries = listOf(title, originalTitle)
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .distinct()

        var targetAnimeId: Int? = null
        var targetTitle = title

        for (q in queries) {
            val searchUrl = Uri.parse("https://api.yani.tv/anime").buildUpon()
                .appendQueryParameter("q", q)
                .build()
                .toString()
            val body = httpGetWithRetry(client, searchUrl) ?: continue
            val arr = runCatching { JSONObject(body).optJSONArray("response") }.getOrNull() ?: continue
            val candidates = mutableListOf<Triple<Int, Int, String>>() // id, year, name
            for (i in 0 until arr.length()) {
                val a = arr.optJSONObject(i) ?: continue
                val aid = a.optInt("anime_id")
                val t = a.optCleanString("title")
                val yr = if (a.has("year") && !a.isNull("year")) a.optInt("year") else 9999
                val slug = a.optCleanString("anime_url").lowercase()
                if (aid <= 0 || t.isEmpty()) continue
                if (slug.contains("film") || slug.contains("movie")) continue
                if (titlesMatch(t, title) || titlesMatch(t, originalTitle) || normalize(t).contains(normalize(title))) {
                    candidates.add(Triple(aid, yr, t))
                }
            }
            if (candidates.isNotEmpty()) {
                val sorted = candidates.sortedBy { it.second }
                val mainSeasons = sorted.filterNot { (_, _, name) ->
                    val n = normalize(name)
                    n.contains("часть 2") || n.contains("part 2") || n.contains("ova") ||
                        n.contains("пилот") || n.contains("спец") || n.contains("перезапись")
                }.ifEmpty { sorted }
                val picked = if (season > 1) {
                    val explicit = mainSeasons.firstOrNull {
                        Regex("""(?<!\d)$season(?!\d)""").containsMatchIn(normalize(it.third))
                    }
                    val finalMatch = if (season >= 4) {
                        mainSeasons.firstOrNull { normalize(it.third).contains("финал") }
                    } else {
                        null
                    }
                    explicit
                        ?: finalMatch
                        ?: mainSeasons.getOrNull(season - 1)
                        ?: sorted.getOrNull(season - 1)
                        ?: sorted.last()
                } else {
                    mainSeasons.firstOrNull { !Regex("""(?<!\d)[2-9](?!\d)""").containsMatchIn(normalize(it.third)) }
                        ?: mainSeasons.first()
                }
                targetAnimeId = picked.first
                targetTitle = picked.third
                break
            }
        }

        val animeId = targetAnimeId ?: return@withContext emptyList()
        val videos = yaniVideosCache[animeId] ?: run {
            val vBody = httpGetWithRetry(client, "https://api.yani.tv/anime/$animeId/videos") ?: return@withContext emptyList()
            val arr = runCatching { JSONObject(vBody).optJSONArray("response") }.getOrNull() ?: return@withContext emptyList()
            yaniVideosCache[animeId] = arr
            arr
        }

        val prefLow = normalize(preferredVoiceover)
        data class EpCand(val dub: String, val iframe: String, val priority: Int)
        val matches = mutableListOf<EpCand>()
        val seenIframes = mutableSetOf<String>()

        for (i in 0 until videos.length()) {
            val v = videos.optJSONObject(i) ?: continue
            val data = v.optJSONObject("data") ?: continue
            val player = data.optCleanString("player")
            if (!player.contains("Kodik", ignoreCase = true)) continue
            val epNum = v.optCleanString("number").toIntOrNull() ?: continue
            if (epNum != episode) continue
            var ifr = v.optCleanString("iframe_url")
            if (ifr.isEmpty()) continue
            if (ifr.startsWith("//")) ifr = "https:$ifr"
            if (!ifr.startsWith("http") || !seenIframes.add(ifr)) continue
            val dub = data.optCleanString("dubbing").ifEmpty { "Озвучка" }
            val dLow = normalize(dub)
            var prio = 50
            if (prefLow.isNotEmpty() && (dLow.contains(prefLow) || prefLow.contains(dLow))) prio += 200
            if (dLow.contains("дублир") || dLow.contains("дубляж")) prio += 80
            else if (dLow.contains("2x2") || dLow.contains("anilibria") || dLow.contains("anidub") || dLow.contains("студийн")) prio += 60
            else if (dLow.contains("субтитр")) prio += 20
            matches.add(EpCand(dub, ifr, prio))
        }

        val out = mutableListOf<ResolvedVideo>()
        for ((idx, cand) in matches.sortedByDescending { it.priority }.take(4).withIndex()) {
            val qMap = extractKodikQualities(client, cand.iframe)
            val m3u8 = qMap.values.firstOrNull() ?: continue
            out.add(
                ResolvedVideo(
                    id = "yani_${animeId}_${episode}_$idx",
                    sourceName = "Kodik • ${cand.dub}",
                    title = "$targetTitle • $episode серия (${cand.dub})",
                    durationSeconds = 1440,
                    embedURL = cand.iframe,
                    directStreamURL = m3u8,
                    streamHeaders = mapOf("User-Agent" to HttpClientProvider.MOBILE_USER_AGENT),
                    qualityOptions = qMap,
                    score = 340 - idx
                )
            )
            if (out.size >= 2) break
        }
        out
    }

    private fun extractKodikQualities(client: okhttp3.OkHttpClient, iframeUrl: String): LinkedHashMap<String, String> {
        val result = linkedMapOf<String, String>()
        val html = runCatching {
            val req = Request.Builder()
                .url(iframeUrl)
                .header("User-Agent", HttpClientProvider.MOBILE_USER_AGENT)
                .header("Referer", "https://yummyani.me/")
                .build()
            client.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@use null
                resp.body?.string()
            }
        }.getOrNull() ?: return result

        fun grabVar(name: String): String? =
            Regex("var\\s+$name\\s*=\\s*\"([^\"]+)\"").find(html)?.groupValues?.get(1)

        val d = grabVar("domain") ?: return result
        val dSign = grabVar("d_sign") ?: return result
        val pd = grabVar("pd") ?: return result
        val pdSign = grabVar("pd_sign") ?: return result
        val ref = grabVar("ref") ?: return result
        val refSign = grabVar("ref_sign") ?: return result
        val vType = Regex("""vInfo\.type\s*=\s*'([^']+)'""").find(html)?.groupValues?.get(1) ?: return result
        val vHash = Regex("""vInfo\.hash\s*=\s*'([^']+)'""").find(html)?.groupValues?.get(1) ?: return result
        val vId = Regex("""vInfo\.id\s*=\s*'([^']+)'""").find(html)?.groupValues?.get(1) ?: return result

        val host = runCatching { Uri.parse(iframeUrl).host }.getOrNull() ?: "kodikplayer.com"
        val form = okhttp3.FormBody.Builder()
            .add("d", d)
            .add("d_sign", dSign)
            .add("pd", pd)
            .add("pd_sign", pdSign)
            .add("ref", ref)
            .add("ref_sign", refSign)
            .add("bad_user", "false")
            .add("cdn_is_working", "true")
            .add("type", vType)
            .add("hash", vHash)
            .add("id", vId)
            .build()

        val ftorJson = runCatching {
            val req = Request.Builder()
                .url("https://$host/ftor")
                .post(form)
                .header("User-Agent", HttpClientProvider.MOBILE_USER_AGENT)
                .header("Referer", iframeUrl)
                .header("Origin", "https://$host")
                .header("X-Requested-With", "XMLHttpRequest")
                .build()
            client.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@use null
                JSONObject(resp.body?.string().orEmpty())
            }
        }.getOrNull() ?: return result

        val links = ftorJson.optJSONObject("links") ?: return result
        val seenUrls = mutableSetOf<String>()
        for (qKey in links.keys().asSequence().sortedByDescending { it.toIntOrNull() ?: 0 }) {
            val arr = links.optJSONArray(qKey) ?: continue
            val src = arr.optJSONObject(0)?.optCleanString("src").orEmpty()
            if (src.isEmpty()) continue

            val rotated = buildString {
                for (ch in src) {
                    when (ch) {
                        in 'A'..'Z' -> append('A' + ((ch - 'A' + 18) % 26))
                        in 'a'..'z' -> append('a' + ((ch - 'a' + 18) % 26))
                        else -> append(ch)
                    }
                }
            }
            val decoded = runCatching {
                val padded = rotated + "=".repeat((4 - rotated.length % 4) % 4)
                String(android.util.Base64.decode(padded, android.util.Base64.DEFAULT), Charsets.UTF_8)
            }.getOrNull()?.trim().orEmpty()
            if (decoded.isEmpty()) continue
            val fullUrl = if (decoded.startsWith("//")) "https:$decoded" else if (decoded.startsWith("http")) decoded else continue
            if (seenUrls.add(fullUrl)) {
                result["${qKey}p"] = fullUrl
            }
        }
        return result
    }
}
