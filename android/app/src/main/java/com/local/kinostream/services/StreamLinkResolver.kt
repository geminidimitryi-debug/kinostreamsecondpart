package com.local.kinostream.services

import android.net.Uri
import com.local.kinostream.data.HttpClientProvider
import com.local.kinostream.data.PlayerSettings
import com.local.kinostream.data.optCleanString
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.FormBody
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import java.net.URL
import java.nio.charset.Charset
import java.util.concurrent.TimeUnit

data class ResolvedStreamLink(
    val url: String,
    val headers: Map<String, String>
)

object StreamLinkResolver {
    private const val MOBILE_USER_AGENT = HttpClientProvider.MOBILE_USER_AGENT

    private val rutubeIdPatterns = listOf(
        Regex("""/(?:video|play/embed|shorts|live)/([0-9a-fA-F]{32})""", RegexOption.IGNORE_CASE),
        Regex("""/(?:video|play/embed|shorts)/([0-9a-zA-Z_-]{16,})""", RegexOption.IGNORE_CASE)
    )
    private val vkVideoPattern = Regex("""video(-?\d+)_(\d+)""", RegexOption.IGNORE_CASE)
    private val streamPatterns = listOf(
        Regex("""https?://[^"'\s<>\\]+?\.(?:m3u8|mp4)(?:\?[^"'\s<>\\]*)?(?=["'\s<>\\]|$)""", RegexOption.IGNORE_CASE) to 0,
        Regex("""(?<!:)//[^"'\s<>\\]+?\.(?:m3u8|mp4)(?:\?[^"'\s<>\\]*)?(?=["'\s<>\\]|$)""", RegexOption.IGNORE_CASE) to 0,
        Regex("""["'](/[^"'\s<>\\]+?\.(?:m3u8|mp4)(?:\?[^"'\s<>\\]*)?)["']""", RegexOption.IGNORE_CASE) to 1
    )
    private val iframeTagRegex = Regex("""<iframe\b[^>]*>""", RegexOption.IGNORE_CASE)
    private val iframeAttrRegex = Regex("""(?:src|data-src|data-url|data-lazy-src)\s*=\s*["']([^"']+)["']""", RegexOption.IGNORE_CASE)
    private val jsonIframeRegex = Regex("\"(?:iframe_url|iframe|embed_url|player_url)\"\\s*:\\s*\"([^\"]+)\"", RegexOption.IGNORE_CASE)

    suspend fun resolve(url: String, season: Int = 1, episode: Int = 1): ResolvedStreamLink? =
        withContext(Dispatchers.IO) {
            if (isLikelyDirectStream(url)) {
                return@withContext ResolvedStreamLink(url = url, headers = defaultHeaders(url))
            }

            extractRuTubeID(url)?.let { rutubeId ->
                resolveRuTube(rutubeId)?.let { return@withContext it }
            }

            extractVKVideo(url)?.let { (oid, videoId) ->
                resolveVK(oid, videoId)?.let { return@withContext it }
            }

            if (isDatavexEmbed(url)) {
                resolveDatavex(url, season, episode, referer = null)?.let { return@withContext it }
            }

            resolveGeneric(pageURL = url, depth = 0, visited = mutableSetOf(), season = season, episode = episode)
        }

    // MARK: - RuTube

    private fun resolveRuTube(videoId: String): ResolvedStreamLink? {
        val apiUrl = "https://rutube.ru/api/play/options/$videoId/?format=json&no_404=true"
        val req = Request.Builder()
            .url(apiUrl)
            .header("User-Agent", MOBILE_USER_AGENT)
            .header("Referer", "https://rutube.ru/")
            .build()

        val client = HttpClientProvider.client.newBuilder()
            .readTimeout(8, TimeUnit.SECONDS)
            .build()

        val balancer = runCatching {
            client.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@use null
                val root = JSONObject(resp.body?.string().orEmpty())
                root.optJSONObject("video_balancer")
            }
        }.getOrNull() ?: return null

        val headers = mapOf(
            "User-Agent" to MOBILE_USER_AGENT,
            "Referer" to "https://rutube.ru/"
        )

        val candidates = listOf(balancer.optString("m3u8"), balancer.optString("hls"))
            .filter { it.startsWith("http") }

        for (raw in candidates) {
            if (verifyHLS(raw, headers)) {
                return ResolvedStreamLink(raw, headers)
            }
        }
        return null
    }

    private fun extractRuTubeID(urlStr: String): String? {
        val host = runCatching { Uri.parse(urlStr).host?.lowercase().orEmpty() }.getOrDefault("")
        if (!host.contains("rutube.ru") && !host.contains("rutube")) return null
        for (pattern in rutubeIdPatterns) {
            val match = pattern.find(urlStr) ?: continue
            val id = match.groupValues[1]
            if (!id.equals("play", true) && !id.equals("embed", true)) {
                return id
            }
        }
        return null
    }

    // MARK: - VK Видео

    private fun extractVKVideo(urlStr: String): Pair<String, String>? {
        val uri = runCatching { Uri.parse(urlStr) }.getOrNull() ?: return null
        val host = uri.host?.lowercase().orEmpty()
        if (!host.contains("vk.com") && !host.contains("vkvideo.ru") && !host.contains("vk.ru")) return null

        val oidParam = uri.getQueryParameter("oid")
        val idParam = uri.getQueryParameter("id")
        if (oidParam != null && idParam != null && isNumericID(oidParam, true) && isNumericID(idParam, false)) {
            return oidParam to idParam
        }

        val match = vkVideoPattern.find(urlStr)
        if (match != null) {
            return match.groupValues[1] to match.groupValues[2]
        }
        return null
    }

    private fun isNumericID(value: String, allowMinus: Boolean): Boolean {
        val digits = if (allowMinus && value.startsWith("-")) value.drop(1) else value
        return digits.isNotEmpty() && digits.all { it.isDigit() }
    }

    private fun resolveVK(oid: String, videoId: String): ResolvedStreamLink? {
        val headers = mapOf(
            "User-Agent" to MOBILE_USER_AGENT,
            "Referer" to "https://vk.com/"
        )

        val token = PlayerSettings.effectiveVKToken
        if (token.isNotEmpty()) {
            resolveVKViaAPI(oid, videoId, token)?.let { apiUrl ->
                return ResolvedStreamLink(apiUrl, headers)
            }
        }

        val embedString = "https://vk.com/video_ext.php?oid=$oid&id=$videoId&hd=2&autoplay=1"
        val endpoint = "https://vk.com/al_video.php?act=show"
        val body = FormBody.Builder()
            .add("act", "show")
            .add("al", "1")
            .add("video", "${oid}_$videoId")
            .add("module", "direct")
            .add("is_rtsp", "0")
            .build()

        val req = Request.Builder()
            .url(endpoint)
            .post(body)
            .header("User-Agent", MOBILE_USER_AGENT)
            .header("X-Requested-With", "XMLHttpRequest")
            .header("Origin", "https://vk.com")
            .header("Referer", embedString)
            .build()

        val rawText = runCatching {
            HttpClientProvider.client.newCall(req).execute().use { resp ->
                val bytes = resp.body?.bytes() ?: return@use ""
                decodeBody(bytes, resp.header("Content-Type"))
            }
        }.getOrDefault("")

        if (rawText.isEmpty()) return null
        val text = decodeEscapes(rawText)
        val candidates = extractStreamURLs(text, embedString)

        for (candidate in candidates) {
            if (candidate.lowercase().contains("m3u8") && verifyHLS(candidate, headers)) {
                return ResolvedStreamLink(candidate, headers)
            }
        }
        for (candidate in candidates.take(4)) {
            if (verifyStream(candidate, headers)) {
                return ResolvedStreamLink(candidate, headers)
            }
        }
        return null
    }

    private fun resolveVKViaAPI(oid: String, videoId: String, token: String): String? {
        val url = Uri.parse("https://api.vk.com/method/video.get").buildUpon()
            .appendQueryParameter("videos", "${oid}_$videoId")
            .appendQueryParameter("access_token", token)
            .appendQueryParameter("v", "5.199")
            .build()
            .toString()

        return runCatching {
            HttpClientProvider.client.newCall(Request.Builder().url(url).build()).execute().use { resp ->
                val root = JSONObject(resp.body?.string().orEmpty())
                val items = root.optJSONObject("response")?.optJSONArray("items") ?: return@use null
                val first = items.optJSONObject(0) ?: return@use null
                val files = first.optJSONObject("files") ?: return@use null
                val preferredKeys = listOf("hls", "mp4_1080", "mp4_720", "mp4_480", "mp4_360", "mp4_240", "external")
                for (key in preferredKeys) {
                    val value = files.optString(key)
                    if (value.startsWith("http://") || value.startsWith("https://")) {
                        return@use value
                    }
                }
                null
            }
        }.getOrNull()
    }

    // MARK: - Универсальный разбор страницы сайта

    private fun resolveGeneric(
        pageURL: String,
        depth: Int,
        visited: MutableSet<String>,
        referer: String? = null,
        season: Int = 1,
        episode: Int = 1
    ): ResolvedStreamLink? {
        if (depth > 3 || visited.size >= 10 || !visited.add(pageURL)) return null

        val parsedUri = runCatching { Uri.parse(pageURL) }.getOrNull()
        val refererValue = referer ?: "${parsedUri?.scheme ?: "https"}://${parsedUri?.host.orEmpty()}/"

        val req = Request.Builder()
            .url(pageURL)
            .header("User-Agent", MOBILE_USER_AGENT)
            .header("Accept-Language", "ru-RU,ru;q=0.9,en;q=0.8")
            .header("Referer", refererValue)
            .build()

        val (rawBytes, contentType) = runCatching {
            HttpClientProvider.client.newCall(req).execute().use { resp ->
                val ct = resp.header("Content-Type").orEmpty().lowercase()
                val source = resp.body?.source() ?: return@use null
                val buffer = okio.Buffer()
                var total = 0L
                while (total < 2_500_000L) {
                    val read = source.read(buffer, 8192L)
                    if (read == -1L) break
                    total += read
                }
                buffer.readByteArray() to ct
            }
        }.getOrNull() ?: return null

        if (contentType.contains("mpegurl") || contentType.contains("video/") || contentType.contains("octet-stream")) {
            return ResolvedStreamLink(pageURL, defaultHeaders(pageURL))
        }

        val html = decodeBody(rawBytes, contentType)
        val trimmed = html.trim()
        if (trimmed.startsWith("#EXTM3U")) {
            return ResolvedStreamLink(pageURL, defaultHeaders(pageURL))
        }

        val candidates = extractStreamURLs(html, pageURL)
        for (candidate in candidates.take(6)) {
            val headers = headersForStream(candidate, pageURL)
            if (verifyStream(candidate, headers)) {
                return ResolvedStreamLink(candidate, headers)
            }
        }

        val iframes = extractIframeURLs(html, pageURL)
        for (iframe in iframes.take(5)) {
            if (isAdHost(iframe)) continue
            extractRuTubeID(iframe)?.let { rtId ->
                resolveRuTube(rtId)?.let { return it }
                return@let
            }?.also { }
            if (extractRuTubeID(iframe) != null) continue

            extractVKVideo(iframe)?.let { (oid, vid) ->
                resolveVK(oid, vid)?.let { return it }
            }
            if (extractVKVideo(iframe) != null) continue

            if (isDatavexEmbed(iframe)) {
                resolveDatavex(iframe, season, episode, referer = pageURL)?.let { return it }
                continue
            }

            resolveGeneric(iframe, depth + 1, visited, referer = pageURL, season = season, episode = episode)
                ?.let { return it }
        }

        return null
    }

    // MARK: - Collaps / Datavex embed (с рабочими зеркалами)

    val COLLAPS_BASES = listOf(
        "https://api.nextembed.ws/embed/kp/",
        "https://api.ortified.ws/embed/kp/",
        "https://api.datavex.ws/embed/kp/",
        "https://api.kinogram.best/embed/kp/"
    )

    data class CollapsResolved(
        val link: ResolvedStreamLink,
        val embedUrl: String
    )

    private sealed class CollapsFetchResult {
        data class Success(val link: ResolvedStreamLink, val embedUrl: String) : CollapsFetchResult()
        data class UnverifiedStream(val link: ResolvedStreamLink, val embedUrl: String) : CollapsFetchResult()
        data object NotFound : CollapsFetchResult()
        data object RateLimited : CollapsFetchResult()
        data class TransientError(val reason: String) : CollapsFetchResult()
    }

    @Volatile
    private var collapsCooldownUntilMs: Long = 0L

    @Volatile
    var lastDebug: String = ""
        private set

    data class CollapsEpisodeMeta(val number: Int, val title: String, val durationMinutes: Int)
    data class CollapsSeasonMeta(val season: Int, val episodes: List<CollapsEpisodeMeta>)

    private val collapsSeasonsCache = java.util.concurrent.ConcurrentHashMap<Int, Pair<Long, List<CollapsSeasonMeta>>>()

    /**
     * Загружает актуальный список сезонов и серий прямо с зеркал Collaps
     * (api.nextembed.ws / api.ortified.ws / api.datavex.ws) ПАРАЛЛЕЛЬНО (первый ответ побеждает),
     * с кэшем на 5 минут, чтобы карточка открывалась мгновенно.
     */
    suspend fun fetchCollapsSeasons(kpId: Int): List<CollapsSeasonMeta> = withContext(Dispatchers.IO) {
        val now = System.currentTimeMillis()
        collapsSeasonsCache[kpId]?.let { (ts, cached) ->
            if (now - ts < 5 * 60 * 1000L) return@withContext cached
        }

        val client = HttpClientProvider.client.newBuilder()
            .connectTimeout(3, TimeUnit.SECONDS)
            .readTimeout(4, TimeUnit.SECONDS)
            .build()

        val result = coroutineScope {
            val ch = Channel<List<CollapsSeasonMeta>>(capacity = Channel.UNLIMITED)
            val jobs = COLLAPS_BASES.map { base ->
                launch {
                    val embedURL = "${base}$kpId?theme=2&season=1&episode=1&sharing=false&fullscreenTitleOnly=true&noPreview=true"
                    val html = runCatching {
                        val req = Request.Builder()
                            .url(embedURL)
                            .header("User-Agent", HttpClientProvider.MOBILE_USER_AGENT)
                            .header("Referer", "https://kinopoisk.ru/")
                            .build()
                        client.newCall(req).execute().use { resp ->
                            if (!resp.isSuccessful) return@use null
                            resp.body?.string()
                        }
                    }.getOrNull()
                    val parsed = if (html != null) parseCollapsSeasonsJson(html) else emptyList()
                    ch.trySend(parsed)
                }
            }
            var best: List<CollapsSeasonMeta> = emptyList()
            repeat(jobs.size) {
                val res = ch.receive()
                if (res.isNotEmpty()) {
                    best = res
                    jobs.forEach { it.cancel() }
                    return@coroutineScope best
                }
            }
            best
        }
        if (result.isNotEmpty()) {
            collapsSeasonsCache[kpId] = now to result
        }
        result
    }

    private fun parseCollapsSeasonsJson(html: String): List<CollapsSeasonMeta> {
        val marker = html.indexOf("seasons:")
        if (marker < 0) return emptyList()
        val arrStart = html.indexOf('[', marker)
        if (arrStart < 0) return emptyList()

        var depth = 0
        var inStr = false
        var escaped = false
        var end = -1
        for (i in arrStart until html.length) {
            val ch = html[i]
            if (inStr) {
                if (escaped) {
                    escaped = false
                } else if (ch == '\\') {
                    escaped = true
                } else if (ch == '"') {
                    inStr = false
                }
            } else {
                when (ch) {
                    '"' -> inStr = true
                    '[' -> depth++
                    ']' -> {
                        depth--
                        if (depth == 0) {
                            end = i
                            break
                        }
                    }
                }
            }
        }
        if (end < 0) return emptyList()

        val jsonArr = runCatching { JSONArray(html.substring(arrStart, end + 1)) }.getOrNull() ?: return emptyList()
        val out = mutableListOf<CollapsSeasonMeta>()
        for (i in 0 until jsonArr.length()) {
            val sObj = jsonArr.optJSONObject(i) ?: continue
            val seasonNum = sObj.optInt("season", 0)
            if (seasonNum <= 0) continue
            val epsArr = sObj.optJSONArray("episodes") ?: continue
            val eps = mutableListOf<CollapsEpisodeMeta>()
            for (j in 0 until epsArr.length()) {
                val eObj = epsArr.optJSONObject(j) ?: continue
                val epNum = eObj.optCleanString("episode").toIntOrNull() ?: eObj.optInt("episode", 0)
                if (epNum <= 0) continue
                val durSec = eObj.optInt("duration", 0)
                val durMin = if (durSec >= 60) (durSec / 60) else 50
                val rawTitle = eObj.optCleanString("title")
                val epTitle = if (rawTitle.isNotEmpty() && !rawTitle.contains("0 серия")) {
                    rawTitle
                } else {
                    "Серия $epNum"
                }
                eps.add(CollapsEpisodeMeta(epNum, epTitle, durMin))
            }
            if (eps.isNotEmpty()) {
                out.add(CollapsSeasonMeta(seasonNum, eps.sortedBy { it.number }.distinctBy { it.number }))
            }
        }
        return out.sortedBy { it.season }
    }

    suspend fun resolveCollaps(
        kpId: Int,
        isSeries: Boolean,
        season: Int,
        episode: Int
    ): CollapsResolved? = withContext(Dispatchers.IO) {
        if (System.currentTimeMillis() < collapsCooldownUntilMs) {
            lastDebug = "collaps:cooldown"
            return@withContext null
        }

        // Опрашиваем все зеркала Collaps ПАРАЛЛЕЛЬНО — первый рабочий поток побеждает за ~1 секунду
        // вместо последовательного ожидания таймаутов на каждом зеркале.
        coroutineScope {
            val ch = Channel<Pair<String, CollapsFetchResult>>(capacity = Channel.UNLIMITED)
            val jobs = COLLAPS_BASES.map { base ->
                launch {
                    val host = runCatching { Uri.parse(base).host.orEmpty() }.getOrDefault(base)
                    val embedURL = if (isSeries) {
                        "${base}$kpId?theme=2&season=$season&episode=$episode&sharing=false&fullscreenTitleOnly=true&noPreview=true"
                    } else {
                        "${base}$kpId?theme=2&sharing=false&fullscreenTitleOnly=true&noPreview=true"
                    }
                    val res = resolveDatavexWithStatus(embedURL, season, episode, referer = null)
                    ch.trySend(host to res)
                }
            }

            val trace = mutableListOf<String>()
            var allRateLimited = true
            var sawRateLimit = false
            var unverifiedFallback: CollapsResolved? = null

            repeat(jobs.size) {
                val (host, res) = ch.receive()
                when (res) {
                    is CollapsFetchResult.Success -> {
                        collapsCooldownUntilMs = 0L
                        trace.add("$host:ok")
                        lastDebug = trace.joinToString(",")
                        jobs.forEach { it.cancel() }
                        return@coroutineScope CollapsResolved(res.link, res.embedUrl)
                    }
                    is CollapsFetchResult.UnverifiedStream -> {
                        trace.add("$host:unver")
                        if (unverifiedFallback == null) {
                            unverifiedFallback = CollapsResolved(res.link, res.embedUrl)
                        }
                        allRateLimited = false
                    }
                    CollapsFetchResult.NotFound -> {
                        trace.add("$host:404")
                        allRateLimited = false
                    }
                    CollapsFetchResult.RateLimited -> {
                        trace.add("$host:422/429")
                        sawRateLimit = true
                    }
                    is CollapsFetchResult.TransientError -> {
                        trace.add("$host:${res.reason}")
                        allRateLimited = false
                    }
                }
            }

            if (unverifiedFallback != null) {
                collapsCooldownUntilMs = 0L
                lastDebug = trace.joinToString(",")
                return@coroutineScope unverifiedFallback
            }
            if (sawRateLimit && allRateLimited) {
                collapsCooldownUntilMs = System.currentTimeMillis() + 60_000L
            }
            lastDebug = trace.joinToString(",")
            null
        }
    }

    private fun isDatavexEmbed(urlStr: String): Boolean {
        val uri = runCatching { Uri.parse(urlStr) }.getOrNull() ?: return false
        val host = uri.host?.lowercase().orEmpty()
        val path = uri.path?.lowercase().orEmpty()
        if (!path.contains("/embed/")) return false
        return host.contains("datavex")
            || host.contains("nextembed")
            || host.contains("ortified")
            || host.contains("kinogram")
    }

    private fun resolveDatavex(
        embedURL: String,
        season: Int,
        episode: Int,
        referer: String?
    ): ResolvedStreamLink? {
        return when (val res = resolveDatavexWithStatus(embedURL, season, episode, referer)) {
            is CollapsFetchResult.Success -> res.link
            else -> null
        }
    }

    private fun resolveDatavexWithStatus(
        embedURL: String,
        season: Int,
        episode: Int,
        referer: String?
    ): CollapsFetchResult {
        var targetSeason = season
        var targetEpisode = episode

        runCatching { Uri.parse(embedURL) }.getOrNull()?.let { uri ->
            uri.getQueryParameter("season")?.toIntOrNull()?.takeIf { it > 0 }?.let { targetSeason = it }
            uri.getQueryParameter("episode")?.toIntOrNull()?.takeIf { it > 0 }?.let { targetEpisode = it }
        }

        val req = Request.Builder()
            .url(embedURL)
            .header("User-Agent", MOBILE_USER_AGENT)
            .header("Accept-Language", "ru-RU,ru;q=0.9,en;q=0.8")
            .header("Referer", referer ?: embedURL)
            .build()

        var netErr = ""
        val result = runCatching {
            HttpClientProvider.client.newBuilder()
                .connectTimeout(3, TimeUnit.SECONDS)
                .readTimeout(5, TimeUnit.SECONDS)
                .build()
                .newCall(req).execute().use { resp ->
                    val code = resp.code
                    if (code !in 200..299) return@use code to ""
                    val bytes = resp.body?.bytes() ?: return@use code to ""
                    code to decodeBody(bytes, resp.header("Content-Type"))
                }
        }.onFailure { netErr = it::class.java.simpleName + ":" + (it.message?.take(40) ?: "") }
            .getOrNull() ?: return CollapsFetchResult.TransientError(netErr.ifEmpty { "net" })

        val (code, raw) = result
        if (code == 404) return CollapsFetchResult.NotFound
        if (code == 422 || code == 429) return CollapsFetchResult.RateLimited
        if (code !in 200..299 || raw.isEmpty()) return CollapsFetchResult.TransientError("http$code")

        val seasonsJSON = extractDatavexSeasonsJSON(raw)
        if (seasonsJSON != null) {
            val streamURL = selectDatavexStream(seasonsJSON, targetSeason, targetEpisode)
                ?: return CollapsFetchResult.NotFound
            val link = makeVerifiedDatavexLink(streamURL, embedURL)
            if (link != null) return CollapsFetchResult.Success(link, embedURL)
            return CollapsFetchResult.UnverifiedStream(
                ResolvedStreamLink(streamURL, headersForStream(streamURL, embedURL)),
                embedURL
            )
        }

        val candidates = extractStreamURLs(raw, embedURL)
        for (candidate in candidates.take(4)) {
            makeVerifiedDatavexLink(candidate, embedURL)?.let {
                return CollapsFetchResult.Success(it, embedURL)
            }
        }
        val firstM3u8 = candidates.firstOrNull { it.lowercase().contains("m3u8") } ?: candidates.firstOrNull()
        if (firstM3u8 != null) {
            return CollapsFetchResult.UnverifiedStream(
                ResolvedStreamLink(firstM3u8, headersForStream(firstM3u8, embedURL)),
                embedURL
            )
        }
        return CollapsFetchResult.NotFound
    }

    private fun extractDatavexSeasonsJSON(html: String): String? {
        val playlistIdx = html.indexOf("playlist:")
        if (playlistIdx < 0) return null
        val seasonsIdx = html.indexOf("seasons:", playlistIdx)
        if (seasonsIdx < 0) return null
        val openBracket = html.indexOf('[', seasonsIdx)
        if (openBracket < 0) return null

        var depth = 0
        var inString = false
        var escaped = false
        for (i in openBracket until html.length) {
            val ch = html[i]
            if (inString) {
                if (escaped) {
                    escaped = false
                } else if (ch == '\\') {
                    escaped = true
                } else if (ch == '"') {
                    inString = false
                }
            } else if (ch == '"') {
                inString = true
            } else if (ch == '[') {
                depth++
            } else if (ch == ']') {
                depth--
                if (depth == 0) {
                    return html.substring(openBracket, i + 1)
                }
            }
        }
        return null
    }

    private fun selectDatavexStream(seasonsJson: String, season: Int, episode: Int): String? {
        return runCatching {
            val arr = JSONArray(seasonsJson)
            var matchedSeason: JSONObject? = null
            for (i in 0 until arr.length()) {
                val sObj = arr.optJSONObject(i) ?: continue
                if (sObj.optInt("season", -1) == season || sObj.optString("season") == season.toString()) {
                    matchedSeason = sObj
                    break
                }
            }
            val episodes = matchedSeason?.optJSONArray("episodes") ?: return@runCatching null
            var matchedEpisode: JSONObject? = null
            for (i in 0 until episodes.length()) {
                val eObj = episodes.optJSONObject(i) ?: continue
                if (eObj.optInt("episode", -1) == episode || eObj.optString("episode") == episode.toString()) {
                    matchedEpisode = eObj
                    break
                }
            }
            // Поддержка сквозной нумерации серий (например, «Кухня» 2 сезон: 21..40).
            if (matchedEpisode == null && episode >= 1 && episodes.length() > 0) {
                val list = mutableListOf<JSONObject>()
                for (i in 0 until episodes.length()) {
                    episodes.optJSONObject(i)?.let { list.add(it) }
                }
                list.sortBy { it.optInt("episode", 0) }
                val firstEp = list.firstOrNull()?.optInt("episode", 0) ?: 0
                if (firstEp > 1 && episode <= list.size) {
                    matchedEpisode = list[episode - 1]
                }
            }
            val hls = matchedEpisode?.optString("hls").orEmpty()
            val cleaned = decodeEscapes(hls).trim()
            if (cleaned.startsWith("http://") || cleaned.startsWith("https://")) cleaned else null
        }.getOrNull()
    }

    private fun makeVerifiedDatavexLink(streamURL: String, pageURL: String): ResolvedStreamLink? {
        val primaryHeaders = headersForStream(streamURL, pageURL)
        if (verifyStream(streamURL, primaryHeaders)) {
            return ResolvedStreamLink(streamURL, primaryHeaders)
        }
        return null
    }

    // MARK: - Извлечение URL и проверка потоков

    private fun extractStreamURLs(raw: String, baseURL: String): List<String> {
        val text = decodeEscapes(raw)
        val results = mutableListOf<String>()
        val seen = linkedSetOf<String>()

        fun append(value: String) {
            val cleaned = value.trim { it in " \t\r\n\"'<>()[]{},;" }
            if (cleaned.isEmpty() || cleaned.startsWith("blob:") || cleaned.startsWith("data:")) return
            val resolved = resolveRawURL(cleaned, baseURL) ?: return
            if (seen.add(resolved)) {
                results.add(resolved)
            }
        }

        for ((regex, group) in streamPatterns) {
            for (match in regex.findAll(text)) {
                append(match.groupValues[group])
            }
        }

        return results
            .filter { !isJunkStreamURL(it.lowercase()) }
            .sortedByDescending { streamRank(it) }
    }

    private fun extractIframeURLs(raw: String, baseURL: String): List<String> {
        val text = decodeEscapes(raw)
        val results = mutableListOf<String>()
        val seen = linkedSetOf<String>()

        fun append(value: String) {
            val url = resolveRawURL(value, baseURL) ?: return
            if (seen.add(url)) results.add(url)
        }

        for (tagMatch in iframeTagRegex.findAll(text)) {
            val tag = tagMatch.value
            for (attrMatch in iframeAttrRegex.findAll(tag)) {
                append(attrMatch.groupValues[1])
            }
        }

        for (jsonMatch in jsonIframeRegex.findAll(text)) {
            append(jsonMatch.groupValues[1])
        }

        return results.sortedByDescending { iframeRank(it) }
    }

    private fun resolveRawURL(raw: String, baseURL: String): String? {
        val cleaned = decodeEscapes(raw).trim()
        if (cleaned.isEmpty()) return null
        val lower = cleaned.lowercase()
        if (lower.startsWith("about:") || lower.startsWith("javascript:") || lower.startsWith("data:")) return null
        if (lower.startsWith("//")) return "https:$cleaned"
        if (lower.startsWith("http://") || lower.startsWith("https://")) return cleaned
        return runCatching {
            val resolved = URL(URL(baseURL), cleaned).toString()
            if (resolved.startsWith("http://") || resolved.startsWith("https://")) resolved else null
        }.getOrNull()
    }

    private fun isLikelyDirectStream(url: String): Boolean {
        val path = runCatching { Uri.parse(url).path?.lowercase().orEmpty() }.getOrDefault(url.lowercase())
        return path.contains(".m3u8") || path.contains(".mp4")
    }

    private fun isJunkStreamURL(lowercased: String): Boolean {
        val junk = listOf(
            "trailer", "teaser", "promo", "preview", "thumb", "banner", "vast", "vpaid",
            "preroll", "doubleclick", "googlesyndication", "an.yandex", "adfox", "adserver",
            "/ads/", "/ad/", "ad_", "_ad.", "watermark"
        )
        return junk.any { lowercased.contains(it) }
    }

    private fun streamRank(url: String): Int {
        val s = url.lowercase()
        var score = 0
        if (s.contains("m3u8")) score += 100
        if (s.contains(".mp4")) score += 30
        if (s.contains("master") || s.contains("index")) score += 20
        if (s.contains("1080") || s.contains("720")) score += 5
        return score
    }

    private fun iframeRank(url: String): Int {
        val s = url.lowercase()
        var score = 0
        val keywords = listOf(
            "player", "embed", "video", "kodik", "alloha", "collaps",
            "videocdn", "hdvb", "bazon", "voidboost", "ashdi", "cdnmovies"
        )
        for (kw in keywords) {
            if (s.contains(kw)) score += 10
        }
        return score
    }

    private fun isAdHost(url: String): Boolean {
        val uri = runCatching { Uri.parse(url) }.getOrNull()
        val host = uri?.host?.lowercase().orEmpty()
        val bad = listOf(
            "google", "googlesyndication", "doubleclick", "yandex", "adfox", "adservice",
            "telegram", "disqus", "facebook", "twitter", "metrica"
        )
        if (bad.any { host.contains(it) }) return true
        val path = uri?.path?.lowercase().orEmpty()
        val ext = path.substringAfterLast('.', "")
        return ext in setOf("js", "css", "png", "jpg", "jpeg", "gif", "webp", "svg", "ico", "woff", "woff2")
    }

    fun defaultHeaders(url: String): Map<String, String> {
        val host = runCatching { Uri.parse(url).host?.lowercase().orEmpty() }.getOrDefault("")
        if (host.contains("rutube.ru") || host.contains("rutubelist.ru")) {
            return mapOf("User-Agent" to MOBILE_USER_AGENT, "Referer" to "https://rutube.ru/")
        }
        if (host.contains("vk.com") || host.contains("vkvideo.ru") || host.contains("vk.ru") ||
            host.contains("okcdn.ru") || host.contains("vk-cdn.net") || host.contains("userapi.com")
        ) {
            return mapOf("User-Agent" to MOBILE_USER_AGENT, "Referer" to "https://vk.com/")
        }
        return mapOf("User-Agent" to MOBILE_USER_AGENT)
    }

    private fun headersForStream(streamURL: String, pageURL: String): Map<String, String> {
        val host = runCatching { Uri.parse(streamURL).host?.lowercase().orEmpty() }.getOrDefault("")
        if (host.contains("rutube.ru") || host.contains("rutubelist.ru") ||
            host.contains("vk.com") || host.contains("vkvideo.ru") || host.contains("vk.ru") ||
            host.contains("okcdn.ru") || host.contains("vk-cdn.net") || host.contains("userapi.com")
        ) {
            return defaultHeaders(streamURL)
        }
        return mapOf(
            "User-Agent" to MOBILE_USER_AGENT,
            "Referer" to pageURL
        )
    }

    private fun fetchProbe(url: String, headers: Map<String, String>, range: Boolean): Triple<ByteArray, Int, String>? {
        val builder = Request.Builder().url(url)
        for ((k, v) in headers) {
            builder.header(k, v)
        }
        if (range) {
            builder.header("Range", "bytes=0-4095")
        }
        val client = HttpClientProvider.client.newBuilder()
            .connectTimeout(2500, TimeUnit.MILLISECONDS)
            .readTimeout(3000, TimeUnit.MILLISECONDS)
            .build()

        return runCatching {
            client.newCall(builder.build()).execute().use { resp ->
                val ct = resp.header("Content-Type").orEmpty().lowercase()
                val source = resp.body?.source() ?: return@use Triple(ByteArray(0), resp.code, ct)
                val buffer = okio.Buffer()
                while (buffer.size < 4096L) {
                    val read = source.read(buffer, 4096L - buffer.size)
                    if (read == -1L) break
                }
                Triple(buffer.readByteArray(), resp.code, ct)
            }
        }.getOrNull()
    }

    private fun verifyHLS(url: String, headers: Map<String, String>): Boolean {
        val (data, code, _) = fetchProbe(url, headers, range = true) ?: return false
        if (code == 416) {
            val (fullData, fullCode, _) = fetchProbe(url, headers, range = false) ?: return false
            if (fullCode in 200..299) {
                return String(fullData, Charsets.UTF_8).contains("#EXTM3U")
            }
        }
        if (code !in 200..299 && code != 206) return false
        return String(data, Charsets.UTF_8).contains("#EXTM3U")
    }

    private fun verifyStream(url: String, headers: Map<String, String>): Boolean {
        if (url.lowercase().contains("m3u8")) {
            return verifyHLS(url, headers)
        }
        val (data, code, mime) = fetchProbe(url, headers, range = true) ?: return false
        if (code !in 200..299 && code != 206 && code != 416) return false
        if (mime.contains("mpegurl")) {
            return String(data, Charsets.UTF_8).contains("#EXTM3U")
        }
        if (mime.contains("text/html")) return false
        if (code == 416) return url.lowercase().substringBefore('?').endsWith(".mp4")
        return mime.contains("video/") || mime.contains("octet-stream") || code == 206 || data.size > 512
    }

    private fun decodeBody(bytes: ByteArray, contentType: String?): String {
        val ct = contentType.orEmpty().lowercase()
        return if (ct.contains("1251")) {
            String(bytes, Charset.forName("windows-1251"))
        } else {
            String(bytes, Charsets.UTF_8)
        }
    }

    private fun decodeEscapes(input: String): String {
        var text = input
        val replacements = listOf(
            "\\/" to "/",
            "\\u0026" to "&",
            "\\u002F" to "/",
            "\\u002f" to "/",
            "\\u003A" to ":",
            "\\u003a" to ":",
            "\\u003D" to "=",
            "\\u003d" to "=",
            "&amp;" to "&",
            "&#038;" to "&",
            "&#38;" to "&",
            "&#x26;" to "&",
            "&#x2F;" to "/",
            "&#x2f;" to "/",
            "&#47;" to "/",
            "&quot;" to "\""
        )
        for ((target, replacement) in replacements) {
            text = text.replace(target, replacement)
        }
        return text
    }
}
