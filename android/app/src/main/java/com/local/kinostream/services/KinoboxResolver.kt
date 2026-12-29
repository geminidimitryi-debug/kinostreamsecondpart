package com.local.kinostream.services

import android.net.Uri
import android.util.Base64
import com.local.kinostream.data.HttpClientProvider
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import java.net.URLEncoder
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

data class KinoboxResolved(
    val link: ResolvedStreamLink,
    val sourceName: String,
    val pageUrl: String,
    val qualities: Map<String, String> = emptyMap(),
    val isHls: Boolean = true,
    val maxHeight: Int = 0
)

/**
 * Основной и резервный резолвер через Kinobox-плееры (fbphdplay.top / api.kinobox.tv):
 * Veoveo (HLS до 1080p с русскими аудиодорожками, все сезоны и серии) и Turbo (MP4 с выбором качества).
 */
object KinoboxResolver {
    private const val DESKTOP_UA =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    private const val CACHE_TTL_MS = 15 * 60 * 1000L

    private val PLAYER_BASES = listOf(
        "https://fbphdplay.top/api/players",
        "https://api.kinobox.tv/api/players"
    )

    private val client: OkHttpClient by lazy {
        HttpClientProvider.client.newBuilder()
            .connectTimeout(2500, TimeUnit.MILLISECONDS)
            .readTimeout(3500, TimeUnit.MILLISECONDS)
            .build()
    }

    @Volatile
    private var playersCooldownUntilMs: Long = 0L

    private data class KbPlayer(val type: String, val iframeUrl: String)
    private data class CachedPlayers(val ts: Long, val players: List<KbPlayer>)
    private data class CachedEpisodes(val ts: Long, val episodes: JSONArray)
    private data class CachedPayload(val ts: Long, val payload: JSONObject)
    private data class TurboQuality(val label: String, val height: Int, val url: String)
    private data class StreamProbe(val isHls: Boolean, val isMp4: Boolean, val maxHeight: Int, val hasRussianAudio: Boolean, val hasOnlyForeignAudio: Boolean)

    private val playersCache = ConcurrentHashMap<Int, CachedPlayers>()
    private val veoveoCache = ConcurrentHashMap<String, CachedEpisodes>()
    private val turboCache = ConcurrentHashMap<String, CachedPayload>()

    private val envBaseRegex = Regex("""window\.ENV_BASE_URL\s*=\s*['"]([^'"]+)['"]""", RegexOption.IGNORE_CASE)
    private val singleQuotedRegex = Regex("""'([^'\\]*(?:\\.[^'\\]*)*)'""")
    private val trailingCommaRegex = Regex(""",\s*\}""")
    private val turboNoiseRegex = Regex("""//[^=]{3,16}=""")
    private val turboQualityRegex = Regex("""\[(\d{3,4})p\]([^,\[\]]+)""", RegexOption.IGNORE_CASE)
    private val orSplitRegex = Regex("""\s+or\s+""", RegexOption.IGNORE_CASE)
    private val digitsRegex = Regex("""(\d+)""")
    private val resolutionRegex = Regex("""RESOLUTION=\d+x(\d+)""", RegexOption.IGNORE_CASE)
    private val audioNameRegex = Regex("""TYPE=AUDIO[^\n]*NAME="([^"]+)"""", RegexOption.IGNORE_CASE)

    private fun httpGet(url: String, headers: Map<String, String> = emptyMap(), maxBytes: Long = 2_000_000L): Pair<Int, String>? {
        return runCatching {
            val builder = Request.Builder().url(url).header("User-Agent", DESKTOP_UA)
            headers.forEach { (key, value) ->
                if (key.isNotBlank() && value.isNotBlank()) builder.header(key, value)
            }
            client.newCall(builder.build()).execute().use { resp ->
                val src = resp.body?.source() ?: return@use resp.code to ""
                val buf = okio.Buffer()
                while (buf.size < maxBytes) {
                    val read = src.read(buf, minOf(8192L, maxBytes - buf.size))
                    if (read == -1L) break
                }
                resp.code to String(buf.readByteArray(), Charsets.UTF_8)
            }
        }.getOrNull()
    }

    private fun now(): Long = System.currentTimeMillis()

    private fun fetchPlayers(kpId: Int): List<KbPlayer> {
        playersCache[kpId]?.let { cached ->
            if (now() - cached.ts < CACHE_TTL_MS) return cached.players
        }
        // Если оба домена Kinobox (fbphdplay.top / api.kinobox.tv) недавно не отвечали —
        // не ждём таймаут на каждом открытии фильма.
        if (now() < playersCooldownUntilMs) return emptyList()
        var allNetworkFailed = true
        for (base in PLAYER_BASES) {
            val sep = if (base.contains("?")) "&" else "?"
            val res = httpGet(
                base + sep + "kinopoisk=" + kpId,
                mapOf("Accept" to "application/json", "Referer" to "https://fbphdplay.top/"),
                maxBytes = 512_000L
            ) ?: continue
            allNetworkFailed = false
            if (res.first !in 200..299) continue
            val arr = runCatching { JSONObject(res.second).optJSONArray("data") }.getOrNull() ?: continue
            val out = mutableListOf<KbPlayer>()
            for (i in 0 until arr.length()) {
                val p = arr.optJSONObject(i) ?: continue
                val url = p.optString("iframeUrl").trim()
                if (url.startsWith("http://") || url.startsWith("https://")) {
                    out.add(KbPlayer(p.optString("type"), url))
                }
            }
            if (out.isNotEmpty()) {
                playersCooldownUntilMs = 0L
                playersCache[kpId] = CachedPlayers(now(), out)
                return out
            }
        }
        if (allNetworkFailed) {
            playersCooldownUntilMs = now() + 180_000L
        } else {
            playersCooldownUntilMs = now() + 60_000L
        }
        return emptyList()
    }

    private fun sliceBalancedBraces(text: String, fromIdx: Int): String? {
        val start = text.indexOf('{', fromIdx)
        if (start < 0) return null
        var depth = 0
        var inStr = false
        var qChar = '\u0000'
        var esc = false
        for (i in start until text.length) {
            val ch = text[i]
            if (inStr) {
                if (esc) esc = false
                else if (ch == '\\') esc = true
                else if (ch == qChar) inStr = false
            } else if (ch == '"' || ch == '\'') {
                inStr = true
                qChar = ch
            } else if (ch == '{') {
                depth++
            } else if (ch == '}') {
                depth--
                if (depth == 0) return text.substring(start, i + 1)
            }
        }
        return null
    }

    private fun parseVeoveoConfig(html: String): Pair<String, Map<String, String>>? {
        val baseMatch = envBaseRegex.find(html) ?: return null
        val base = baseMatch.groupValues[1].trimEnd('/')
        if (base.isEmpty()) return null
        val headers = mutableMapOf<String, String>()
        val headersAt = html.indexOf("window.REQUEST_HEADERS")
        if (headersAt >= 0) {
            val raw = sliceBalancedBraces(html, headersAt)
            if (raw != null) {
                var parsed: JSONObject? = null
                runCatching { parsed = JSONObject(raw) }
                if (parsed == null) {
                    val jsonified = singleQuotedRegex.replace(raw) { m ->
                        "\"" + m.groupValues[1].replace("\"", "\\\"") + "\""
                    }.replace(trailingCommaRegex, "}")
                    runCatching { parsed = JSONObject(jsonified) }
                }
                parsed?.let { obj ->
                    val keys = obj.keys()
                    while (keys.hasNext()) {
                        val k = keys.next()
                        val v = obj.opt(k)
                        if (v is String) headers[k] = v
                    }
                }
            }
        }
        return base to headers
    }

    private fun fetchVeoveoEpisodes(iframeUrl: String): JSONArray? {
        veoveoCache[iframeUrl]?.let { cached ->
            if (now() - cached.ts < CACHE_TTL_MS) return cached.episodes
        }
        val res = httpGet(iframeUrl, mapOf("Referer" to "https://fbphdplay.top/"), maxBytes = 1_000_000L) ?: return null
        if (res.first !in 200..299 || res.second.isEmpty()) return null
        val cfg = parseVeoveoConfig(res.second) ?: return null

        var movieId = ""
        var origin = "https://kurolesya.link"
        runCatching { Uri.parse(iframeUrl) }.getOrNull()?.let { uri ->
            movieId = uri.getQueryParameter("movie_id").orEmpty()
            val scheme = uri.scheme
            val host = uri.host
            if (!scheme.isNullOrEmpty() && !host.isNullOrEmpty()) origin = "$scheme://$host"
        }
        if (movieId.isEmpty()) return null

        val headers = HashMap<String, String>()
        headers.putAll(cfg.second)
        headers["Accept"] = "application/json"
        headers["Referer"] = "$origin/"
        headers["Origin"] = origin
        val epUrl = cfg.first + "/catalog-api/episodes?content-id=" + URLEncoder.encode(movieId, "UTF-8")
        val epRes = httpGet(epUrl, headers, maxBytes = 4_000_000L) ?: return null
        if (epRes.first !in 200..299) return null
        val arr = runCatching { JSONArray(epRes.second) }.getOrNull() ?: return null
        if (arr.length() == 0) return null
        veoveoCache[iframeUrl] = CachedEpisodes(now(), arr)
        return arr
    }

    private fun scoreRussianTrackName(name: String, isForeign: Boolean): Int {
        val s = name.trim()
        if (s.isEmpty()) return 0
        val low = s.lowercase()
        if (Regex("""\((?:ukr|ua)\)|\bукр\b|\bбагатог""", RegexOption.IGNORE_CASE).containsMatchIn(s)) return -200
        if (Regex("""\((?:de|pt|es|fr|it|jp|ja|en|eng)\)""", RegexOption.IGNORE_CASE).containsMatchIn(s)) return -250
        if (Regex("""оригинал\s*\(eng\)""", RegexOption.IGNORE_CASE).containsMatchIn(low)) return -250
        // В Veoveo мастер-плейлист со всеми русскими озвучками часто называется «Оригинал»
        // (внутри #EXT-X-MEDIA:TYPE=AUDIO лежат «01. Дубляж (RUS)», «LostFilm (RUS)» и т.д.).
        if (low == "original" || low == "оригинал" || low == "default") {
            return if (isForeign) 150 else 160
        }
        var score = 0
        if (Regex("""\bдубляж\b|\bдублир|\(ru\)\s*dub|\bdub\b|пифагор|мосфильм|невафильм|rhs|red head sound""", RegexOption.IGNORE_CASE).containsMatchIn(low)) {
            score += 200
        } else if (Regex("""\bmvo\b|многогол|lostfilm|tvshows|hdrezka|newstudio|jaskier|кубик""", RegexOption.IGNORE_CASE).containsMatchIn(low)) {
            score += 170
        } else if (Regex("""\bdvo\b|двухгол|авторск|\bvo\b|одноголос""", RegexOption.IGNORE_CASE).containsMatchIn(low)) {
            score += 120
        }
        if (Regex("""\(ru\)|\(rus\)|\bрус\b|[а-яё]""", RegexOption.IGNORE_CASE).containsMatchIn(s)) score += 60
        if (low.contains("dvdrip") || low.contains("ts") || low.contains("camrip")) score -= 60
        return score
    }

    private fun selectVeoveoEpisode(episodes: JSONArray, isSeries: Boolean, season: Int, episode: Int): JSONObject? {
        if (episodes.length() == 0) return null
        if (!isSeries) return episodes.optJSONObject(0)
        val s = if (season > 0) season else 1
        val e = if (episode > 0) episode else 1

        fun seasonOf(ep: JSONObject): Int {
            val sn = ep.optJSONObject("season")?.optInt("order", 0) ?: 0
            return if (sn > 0) sn else 1
        }

        for (i in 0 until episodes.length()) {
            val ep = episodes.optJSONObject(i) ?: continue
            if (seasonOf(ep) == s && ep.optInt("order", 0) == e) return ep
        }
        if (e > 1) {
            val bySeason = sortedMapOf<Int, MutableList<JSONObject>>()
            for (i in 0 until episodes.length()) {
                val ep = episodes.optJSONObject(i) ?: continue
                bySeason.getOrPut(seasonOf(ep)) { mutableListOf() }.add(ep)
            }
            var prior = 0
            for ((sn, list) in bySeason) {
                if (sn < s) prior += list.size
            }
            val curList = (bySeason[s] ?: emptyList()).sortedBy { it.optInt("order", 0) }
            val rel = e - prior
            if (rel in 1..curList.size) {
                return curList.firstOrNull { it.optInt("order", 0) == rel } ?: curList[rel - 1]
            }
        }
        return null
    }

    /**
     * Безопасная проверка потока: читает НЕ БОЛЕЕ 64 КБ с заголовком Range.
     * Раньше resp.body?.string() скачивал целиком 1.6 ГБ MP4 и ронял приложение с OOM!
     */
    private fun probeStream(url: String): StreamProbe? {
        val headers = StreamLinkResolver.defaultHeaders(url)
        return runCatching {
            val builder = Request.Builder().url(url).header("Range", "bytes=0-65535")
            headers.forEach { (k, v) -> builder.header(k, v) }
            val probeClient = client.newBuilder().readTimeout(8, TimeUnit.SECONDS).build()
            probeClient.newCall(builder.build()).execute().use { resp ->
                if (resp.code !in 200..299 && resp.code != 206) return@use null
                val ct = resp.header("Content-Type").orEmpty().lowercase()
                val src = resp.body?.source() ?: return@use null
                val maxBytes = 65536L
                val buf = okio.Buffer()
                while (buf.size < maxBytes) {
                    val read = src.read(buf, minOf(8192L, maxBytes - buf.size))
                    if (read == -1L) break
                }
                val bytes = buf.readByteArray()
                val isMp4Magic = bytes.size >= 8 &&
                    bytes[4] == 'f'.code.toByte() &&
                    bytes[5] == 't'.code.toByte() &&
                    bytes[6] == 'y'.code.toByte() &&
                    bytes[7] == 'p'.code.toByte()
                if (isMp4Magic || ct.contains("video/mp4")) {
                    return@use StreamProbe(isHls = false, isMp4 = true, maxHeight = 0, hasRussianAudio = true, hasOnlyForeignAudio = false)
                }
                val text = String(bytes, Charsets.UTF_8)
                if (!text.contains("#EXTM3U")) return@use null
                val maxH = resolutionRegex.findAll(text).mapNotNull { it.groupValues[1].toIntOrNull() }.maxOrNull() ?: 0
                val audioNames = audioNameRegex.findAll(text).map { it.groupValues[1] }.toList()
                val hasRu = audioNames.any { n ->
                    val low = n.lowercase()
                    low.contains("(rus)") || low.contains("(ru)") || low.contains("рус") ||
                        low.contains("дубляж") || low.contains("многогол") || low.contains("авторск")
                }
                val onlyForeign = audioNames.isNotEmpty() && !hasRu
                StreamProbe(isHls = true, isMp4 = false, maxHeight = maxH, hasRussianAudio = hasRu, hasOnlyForeignAudio = onlyForeign)
            }
        }.getOrNull()
    }

    private suspend fun resolveVeoveo(
        iframeUrl: String,
        isSeries: Boolean,
        season: Int,
        episode: Int,
        isForeign: Boolean
    ): KinoboxResolved? {
        val episodes = fetchVeoveoEpisodes(iframeUrl) ?: return null
        val ep = selectVeoveoEpisode(episodes, isSeries, season, episode) ?: return null
        val variants = ep.optJSONArray("episodeVariants") ?: return null
        data class Cand(val title: String, val url: String, val nameScore: Int, val qualityHint: String)
        val list = mutableListOf<Cand>()
        val seenUrls = mutableSetOf<String>()
        for (i in 0 until variants.length()) {
            val v = variants.optJSONObject(i) ?: continue
            var url = v.optString("filepath").trim()
            if (url.isEmpty()) url = v.optString("m3u8MasterFilePath").trim()
            if (!url.startsWith("http://") && !url.startsWith("https://")) continue
            if (!seenUrls.add(url)) continue
            val title = v.optString("title").trim()
            val qHint = v.optString("streamQuality").trim().lowercase()
            var score = scoreRussianTrackName(title, isForeign)
            if (url.lowercase().contains("m3u8")) score += 30
            if (qHint.contains("1080") || qHint.contains("fhd") || qHint.contains("bdremux") || qHint.contains("bdrip")) score += 20
            if (qHint.contains("dvdrip") || qHint.contains("cam")) score -= 40
            list.add(Cand(title, url, score, qHint))
        }
        list.sortByDescending { it.nameScore }

        var best: KinoboxResolved? = null
        var bestRank = Int.MIN_VALUE
        for (item in list.take(6)) {
            val probe = probeStream(item.url) ?: continue
            if (probe.hasOnlyForeignAudio && isForeign) continue
            val headers = StreamLinkResolver.defaultHeaders(item.url)
            val rank = when {
                probe.isHls && probe.maxHeight >= 1000 -> 1000 + probe.maxHeight
                probe.isHls && probe.maxHeight >= 700 -> 700 + probe.maxHeight
                probe.isHls && probe.maxHeight > 0 -> 400 + probe.maxHeight
                probe.isHls -> 500
                probe.isMp4 -> 350
                else -> 100
            } + (if (probe.hasRussianAudio) 80 else 0) + item.nameScore.coerceIn(-100, 100) / 4

            if (rank > bestRank) {
                bestRank = rank
                val qLabel = if (probe.maxHeight >= 1000) " 1080p" else if (probe.maxHeight >= 700) " 720p" else ""
                best = KinoboxResolved(
                    link = ResolvedStreamLink(item.url, headers),
                    sourceName = if (probe.isHls) "Veoveo (HLS$qLabel)" else "Veoveo (MP4)",
                    pageUrl = iframeUrl,
                    isHls = probe.isHls,
                    maxHeight = probe.maxHeight
                )
                // Если уже нашли 1080p HLS с русской озвучкой — дальше не ждём.
                if (probe.isHls && probe.maxHeight >= 1000 && (!isForeign || probe.hasRussianAudio)) {
                    break
                }
            }
        }
        return best
    }

    private fun parseTurboPayload(html: String): JSONObject? {
        if (html.isEmpty()) return null
        val idx = html.indexOf("new Player(")
        if (idx < 0) return null
        val q = html.getOrNull(idx + 11) ?: return null
        if (q != '"' && q != '\'') return null
        val end = html.indexOf(q, idx + 12)
        if (end < 0) return null
        val enc = html.substring(idx + 12, end)
        val eyIdx = enc.indexOf("eyJ")
        if (eyIdx < 0) return null
        var cleaned = enc.substring(eyIdx).replace(turboNoiseRegex, "")
        cleaned = cleaned.filter { it.isLetterOrDigit() || it == '+' || it == '/' || it == '=' || it == '-' || it == '_' }
        while (cleaned.length % 4 != 0) cleaned += "="
        return runCatching {
            val bytes = Base64.decode(cleaned, Base64.DEFAULT)
            JSONObject(String(bytes, Charsets.UTF_8))
        }.getOrNull()
    }

    private fun parseTurboQualities(fileStr: String): List<TurboQuality> {
        val raw = fileStr.trim()
        if (raw.isEmpty()) return emptyList()
        val qualities = mutableListOf<TurboQuality>()
        val seen = mutableSetOf<String>()
        for (m in turboQualityRegex.findAll(raw)) {
            val h = m.groupValues[1].toIntOrNull() ?: 0
            val part = m.groupValues[2].split(orSplitRegex)[0].trim()
            if (!part.startsWith("http://") && !part.startsWith("https://")) continue
            if (!seen.add(part)) continue
            qualities.add(TurboQuality("${h}p", h, part))
        }
        if (qualities.isEmpty() && (raw.startsWith("http://") || raw.startsWith("https://"))) {
            val first = raw.split(',', ' ', '\n', '\r').firstOrNull { it.trim().startsWith("http") }?.trim().orEmpty()
            if (first.startsWith("http://") || first.startsWith("https://")) {
                qualities.add(TurboQuality("HD", 720, first))
            }
        }
        return qualities.sortedByDescending { it.height }
    }

    private fun fetchTurboPayload(iframeUrl: String): JSONObject? {
        turboCache[iframeUrl]?.let { cached ->
            if (now() - cached.ts < CACHE_TTL_MS) return cached.payload
        }
        val res = httpGet(iframeUrl, mapOf("Referer" to "https://fbphdplay.top/"), maxBytes = 2_000_000L) ?: return null
        if (res.first !in 200..299 || res.second.isEmpty()) return null
        val obj = parseTurboPayload(res.second) ?: return null
        if (!obj.has("file")) return null
        turboCache[iframeUrl] = CachedPayload(now(), obj)
        return obj
    }

    private fun parseNumberFromLabel(label: String, fallback: Int): Int {
        return digitsRegex.find(label)?.groupValues?.get(1)?.toIntOrNull() ?: fallback
    }

    private fun pickBestTurboFile(entries: JSONArray, isForeign: Boolean): List<TurboQuality>? {
        if (entries.length() == 0) return null
        var best: List<TurboQuality>? = null
        var bestScore = Int.MIN_VALUE
        for (i in 0 until entries.length()) {
            val entry = entries.optJSONObject(i) ?: continue
            val q = parseTurboQualities(entry.optString("file"))
            if (q.isEmpty()) continue
            val score = scoreRussianTrackName(entry.optString("title"), isForeign)
            if (score > bestScore) {
                bestScore = score
                best = q
            }
        }
        return best
    }

    private fun turboResult(iframeUrl: String, qualities: List<TurboQuality>): KinoboxResolved? {
        val top = qualities.firstOrNull() ?: return null
        val headers = StreamLinkResolver.defaultHeaders(top.url)
        val qMap = LinkedHashMap<String, String>()
        qualities.forEach { qMap[it.label] = it.url }
        return KinoboxResolved(
            link = ResolvedStreamLink(top.url, headers),
            sourceName = "Turbo (MP4 ${top.label})",
            pageUrl = iframeUrl,
            qualities = qMap,
            isHls = false,
            maxHeight = top.height
        )
    }

    private fun resolveTurbo(
        iframeUrl: String,
        isSeries: Boolean,
        season: Int,
        episode: Int,
        isForeign: Boolean
    ): KinoboxResolved? {
        val payload = fetchTurboPayload(iframeUrl) ?: return null
        val f = payload.opt("file") ?: return null

        if (f is String) {
            if (isSeries) return null
            return turboResult(iframeUrl, parseTurboQualities(f))
        }
        if (f !is JSONArray || f.length() == 0) return null

        val first = f.optJSONObject(0)
        if (!isSeries || first == null || first.optJSONArray("folder") == null) {
            val picked = pickBestTurboFile(f, isForeign) ?: return null
            return turboResult(iframeUrl, picked)
        }

        val s = if (season > 0) season else 1
        val e = if (episode > 0) episode else 1

        var sObj: JSONObject? = null
        for (i in 0 until f.length()) {
            val sec = f.optJSONObject(i) ?: continue
            if (parseNumberFromLabel(sec.optString("title"), i + 1) == s) {
                sObj = sec
                break
            }
        }
        val sFolder = sObj?.optJSONArray("folder")
        if (sObj == null || sFolder == null || sFolder.length() == 0) return null

        var epObj: JSONObject? = null
        for (i in 0 until sFolder.length()) {
            val ep = sFolder.optJSONObject(i) ?: continue
            if (parseNumberFromLabel(ep.optString("title"), i + 1) == e) {
                epObj = ep
                break
            }
        }
        if (epObj == null && e > 1) {
            var prior = 0
            for (i in 0 until f.length()) {
                val sec = f.optJSONObject(i) ?: continue
                val sn = parseNumberFromLabel(sec.optString("title"), i + 1)
                if (sn < s) prior += sec.optJSONArray("folder")?.length() ?: 0
            }
            val rel = e - prior
            if (rel in 1..sFolder.length()) epObj = sFolder.optJSONObject(rel - 1)
        }
        val target = epObj ?: return null

        val epFile = target.opt("file")
        if (epFile is String) {
            return turboResult(iframeUrl, parseTurboQualities(epFile))
        }
        val epFolder = target.optJSONArray("folder")
        if (epFolder != null) {
            val picked = pickBestTurboFile(epFolder, isForeign) ?: return null
            return turboResult(iframeUrl, picked)
        }
        return null
    }

    suspend fun resolveAll(
        kpId: Int,
        isSeries: Boolean,
        season: Int,
        episode: Int,
        originalTitle: String = ""
    ): List<KinoboxResolved> = withContext(Dispatchers.IO) {
        val players = fetchPlayers(kpId)
        if (players.isEmpty()) return@withContext emptyList()
        val isForeign = originalTitle.any { it in 'a'..'z' || it in 'A'..'Z' }
        val results = mutableListOf<KinoboxResolved>()

        val veoveo = players.firstOrNull { it.type.contains("veoveo", ignoreCase = true) }
        if (veoveo != null) {
            val res = runCatching {
                resolveVeoveo(veoveo.iframeUrl, isSeries, season, episode, isForeign)
            }.getOrNull()
            if (res != null) results.add(res)
        }
        val turbo = players.firstOrNull { it.type.contains("turbo", ignoreCase = true) }
        if (turbo != null) {
            val res = runCatching {
                resolveTurbo(turbo.iframeUrl, isSeries, season, episode, isForeign)
            }.getOrNull()
            if (res != null) results.add(res)
        }
        results.sortedByDescending { (if (it.isHls) 10000 else 0) + it.maxHeight }
    }

    suspend fun resolve(
        kpId: Int,
        isSeries: Boolean,
        season: Int,
        episode: Int,
        originalTitle: String = ""
    ): KinoboxResolved? = resolveAll(kpId, isSeries, season, episode, originalTitle).firstOrNull()
}
