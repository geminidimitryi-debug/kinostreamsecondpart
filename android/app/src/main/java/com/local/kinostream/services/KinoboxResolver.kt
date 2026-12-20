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
    val isHls: Boolean = true
)

/**
 * Резервный резолвер через Kinobox-плееры (fbphdplay.top / api.kinobox.tv):
 * Veoveo (HLS, все сезоны и серии) и Turbo (MP4 с выбором качества).
 * Используется, когда прямой datavex/Collaps embed недоступен.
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
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(15, TimeUnit.SECONDS)
            .build()
    }

    private data class KbPlayer(val type: String, val iframeUrl: String)
    private data class CachedPlayers(val ts: Long, val players: List<KbPlayer>)
    private data class CachedEpisodes(val ts: Long, val episodes: JSONArray)
    private data class CachedPayload(val ts: Long, val payload: JSONObject)
    private data class TurboQuality(val label: String, val height: Int, val url: String)

    private val playersCache = ConcurrentHashMap<Int, CachedPlayers>()
    private val veoveoCache = ConcurrentHashMap<String, CachedEpisodes>()
    private val turboCache = ConcurrentHashMap<String, CachedPayload>()

    private val envBaseRegex = Regex("""window\.ENV_BASE_URL\s*=\s*['"]([^'"]+)['"]""", RegexOption.IGNORE_CASE)
    private val singleQuotedRegex = Regex("""'([^'\\]*(?:\\.[^'\\]*)*)'""")
    private val trailingCommaRegex = Regex(""",\s*}""")
    private val turboNoiseRegex = Regex("""//[^=]{3,16}=""")
    private val turboQualityRegex = Regex("""\[(\d{3,4})p\]([^,\[]+)""", RegexOption.IGNORE_CASE)
    private val orSplitRegex = Regex("""\s+or\s+""", RegexOption.IGNORE_CASE)
    private val digitsRegex = Regex("""(\d+)""")
    private val sxeTitleRegex = Regex("""^S\d+E\d+\s*-\s*(.+)$""", RegexOption.IGNORE_CASE)

    private fun httpGet(url: String, headers: Map<String, String> = emptyMap()): Pair<Int, String>? {
        return runCatching {
            val builder = Request.Builder().url(url).header("User-Agent", DESKTOP_UA)
            headers.forEach { (key, value) ->
                if (key.isNotBlank() && value.isNotBlank()) builder.header(key, value)
            }
            client.newCall(builder.build()).execute().use { resp ->
                resp.code to (resp.body?.string() ?: "")
            }
        }.getOrNull()
    }

    private fun now(): Long = System.currentTimeMillis()

    private fun fetchPlayers(kpId: Int): List<KbPlayer> {
        playersCache[kpId]?.let { cached ->
            if (now() - cached.ts < CACHE_TTL_MS) return cached.players
        }
        for (base in PLAYER_BASES) {
            val sep = if (base.contains("?")) "&" else "?"
            val res = httpGet(
                base + sep + "kinopoisk=" + kpId,
                mapOf("Accept" to "application/json", "Referer" to "https://fbphdplay.top/")
            ) ?: continue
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
                playersCache[kpId] = CachedPlayers(now(), out)
                return out
            }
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
        val res = httpGet(iframeUrl, mapOf("Referer" to "https://fbphdplay.top/")) ?: return null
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
        val epRes = httpGet(epUrl, headers) ?: return null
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
        if (low == "original" || low == "оригинал" || low == "default") {
            return if (isForeign) 25 else 90
        }
        var score = 0
        if (Regex("""\bдубляж\b|\bдублир|\(ru\)\s*dub|\bdub\b|пифагор|мосфильм|невафильм|rhs|red head sound""", RegexOption.IGNORE_CASE).containsMatchIn(low)) {
            score += 200
        } else if (Regex("""\bmvo\b|многогол|lostfilm|tvshows|hdrezka|newstudio|jaskier|кубик""", RegexOption.IGNORE_CASE).containsMatchIn(low)) {
            score += 160
        } else if (Regex("""\bdvo\b|двухгол|авторск|\bvo\b|одноголос""", RegexOption.IGNORE_CASE).containsMatchIn(low)) {
            score += 120
        }
        if (Regex("""\(ru\)|\(rus\)|\bрус\b|[а-яё]""", RegexOption.IGNORE_CASE).containsMatchIn(s)) score += 60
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

    private fun verifyHls(url: String): Boolean {
        val headers = StreamLinkResolver.defaultHeaders(url)
        val res = httpGet(url, headers) ?: return false
        if (res.first !in 200..299 && res.first != 206) return false
        val body = res.second.trimStart()
        return body.startsWith("#EXTM3U") || body.contains("#EXTM3U")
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
        val list = mutableListOf<Triple<String, String, Int>>()
        for (i in 0 until variants.length()) {
            val v = variants.optJSONObject(i) ?: continue
            var url = v.optString("filepath").trim()
            if (url.isEmpty()) url = v.optString("m3u8MasterFilePath").trim()
            if (!url.startsWith("http://") && !url.startsWith("https://")) continue
            val title = v.optString("title").trim()
            list.add(Triple(title, url, scoreRussianTrackName(title, isForeign)))
        }
        list.sortByDescending { it.third }
        for (item in list.take(3)) {
            if (verifyHls(item.second)) {
                val headers = StreamLinkResolver.defaultHeaders(item.second)
                return KinoboxResolved(
                    link = ResolvedStreamLink(item.second, headers),
                    sourceName = "Veoveo (HLS)",
                    pageUrl = iframeUrl,
                    isHls = true
                )
            }
        }
        return null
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
        val res = httpGet(iframeUrl, mapOf("Referer" to "https://fbphdplay.top/")) ?: return null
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
            sourceName = "Turbo (MP4)",
            pageUrl = iframeUrl,
            qualities = qMap,
            isHls = false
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

    suspend fun resolve(
        kpId: Int,
        isSeries: Boolean,
        season: Int,
        episode: Int,
        originalTitle: String = ""
    ): KinoboxResolved? = withContext(Dispatchers.IO) {
        val players = fetchPlayers(kpId)
        if (players.isEmpty()) return@withContext null
        val isForeign = originalTitle.any { it in 'a'..'z' || it in 'A'..'Z' }

        val veoveo = players.firstOrNull { it.type.contains("veoveo", ignoreCase = true) }
        if (veoveo != null) {
            val res = runCatching {
                resolveVeoveo(veoveo.iframeUrl, isSeries, season, episode, isForeign)
            }.getOrNull()
            if (res != null) return@withContext res
        }
        val turbo = players.firstOrNull { it.type.contains("turbo", ignoreCase = true) }
        if (turbo != null) {
            val res = runCatching {
                resolveTurbo(turbo.iframeUrl, isSeries, season, episode, isForeign)
            }.getOrNull()
            if (res != null) return@withContext res
        }
        null
    }
}
