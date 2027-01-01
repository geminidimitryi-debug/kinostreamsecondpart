package com.local.kinostream.services

import android.net.Uri
import com.local.kinostream.data.HttpClientProvider
import com.local.kinostream.data.MediaSourcePreference
import com.local.kinostream.data.PlayerSettings
import com.local.kinostream.data.optCleanString
import com.local.kinostream.data.optNullableString
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.Request
import org.json.JSONObject
import java.nio.charset.Charset
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.ceil

data class ResolvedVideo(
    val id: String,
    val sourceName: String,
    val title: String,
    val durationSeconds: Int,
    val embedURL: String,
    val directStreamURL: String?,
    val streamHeaders: Map<String, String>? = null,
    val qualityOptions: Map<String, String> = emptyMap(),
    val score: Int
) {
    val formattedDuration: String
        get() {
            val mins = durationSeconds / 60
            return if (mins >= 60) "${mins / 60}ч ${mins % 60}м" else "$mins мин"
        }
}

object AutoStreamResolver {
    private val junkKeywords = listOf(
        "реакция", "реакции", "реакт", "react", "reaction",
        "обзор", "разбор", "пересказ", "краткий пересказ", "за 10 минут", "за 5 минут",
        "трейлер", "тизер", "trailer", "teaser", "промо", "анонс",
        "нарезка", "лучшие моменты", "моменты", "приколы", "мемы", "шортс", "shorts",
        "мнение", "критика", "смотрю", "смотрим", "впервые смотрю",
        "эдит", "edit", "amv", "клип", "опенинг", "opening", "эндинг", "ending",
        "спойлер", "интервью", "подкаст", "теории", "пасхалки", "объяснение концовки",
        "стрим", "stream", "прохождение", "геймплей", "gameplay", "летсплей", "letsplay",
        "майнкрафт", "minecraft", "роблокс", "roblox", "гта", "gta", "rp", "рп",
        "видеоигра", "видеоигры", "симулятор", "школьник", "школьники", "по мотивам игры",
        "озвучка манги", "манга", "manga", "комикс", "аудиокнига", "фанфик", "пародия",
        "все серии", "весь сезон", "полностью сезон", "подряд", "марафон", "сборник",
        "badcomedian", "деконструкция", "стоит ли смотреть", "анализ фильма",
        "киноклуб", "кинореверсы", "обсуждение", "обсуждаем", "видеоэссе", "киногрехи", "ляпы",
        "rytp", "пуп", "новогодний беспредел"
    )

    private val foreignRemakeMarkers = listOf(
        "русская версия", "российская версия", "нтв", "стс", "тнт", "ремейк", "адаптация"
    )

    private val junkMetadataKeywords = listOf(
        "pandaplay", "twitch", "sites.google.com", "roblox", "роблокс",
        "minecraft", "майнкрафт", "gta", "гта", "геймплей", "gameplay",
        "прохождение", "летсплей", "letsplay", "стрим", "stream",
        "реакция", "реакции", "реакц", "разбор", "разбираем", "обзор",
        "обсуждаем", "обсуждение", "подкаст", "podcast", "видеоэссе", "эссе",
        "кинообзор", "киноразбор", "деконструкц", "анализ фильма", "кинокритик",
        "трейлер", "тизер", "анонс", "нарезка", "лучшие моменты", "пародия",
        "донат", "donate", "boosty", "бусти", "промокод", "сбер", "тинькофф",
        "накрутка", "симулятор", "видеоигр", "стример", "смотрим фильм",
        "в реальной жизни", "стоит ли", "объяснение", "пасхалк", "концовк",
        "грехи", "киноляп", "подписк", "купить билет", "прошиваем гаджет"
    )

    private val junkMetadataCategories = listOf(
        "видеоигр", "игры", "игровые", "киберспорт", "авто", "красота",
        "еда", "кулинария", "ремонт", "строительство", "недвижимость",
        "финансы", "крипт", "политик", "новости", "обучение", "техника", "гаджет"
    )

    private val stopWords = setOf(
        "в", "во", "на", "с", "со", "и", "к", "по", "о", "об", "из", "от", "за", "у", "до", "не", "но", "а",
        "the", "a", "an", "of", "in", "on", "at", "to", "for", "and", "or",
        "сериал", "фильм", "аниме", "смотреть", "онлайн", "hd", "1080", "720"
    )

    private val nonAlnumRegex = Regex("""[^\p{L}\p{N}]+""")
    private val latinRegex = Regex("""[A-Za-z]""")
    private val sxeRegex = Regex("""(?<![a-zа-яё0-9])s0*(\d{1,2})\s*[.\-_ ]?\s*e0*(\d{1,4})(?!\d)""", RegexOption.IGNORE_CASE)
    private val xFormatRegex = Regex("""(?<!\d)0*(\d{1,2})\s*[xх]\s*0*(\d{1,4})(?!\d)""", RegexOption.IGNORE_CASE)
    private val seasonBeforeRegex = Regex("""(?<!\d)0*(\d{1,2})\s*(?:сезон(?:а|е|ов)?|сез\.?|season)(?![a-zа-яё0-9])""", RegexOption.IGNORE_CASE)
    private val seasonAfterRegex = Regex("""(?<![a-zа-яё0-9])(?:сезон|season)\s*[:#№\-]?\s*0*(\d{1,2})(?!\d)""", RegexOption.IGNORE_CASE)
    private val episodeBeforeRegex = Regex("""(?<!\d)0*(\d{1,4})\s*[-–—]?\s*(?:сери(?:я|и|ю|й)|сер\.?|эпизод(?:а|е|ов)?|эп\.?|episode|ep\.?)(?![a-zа-яё0-9])""", RegexOption.IGNORE_CASE)
    private val episodeAfterRegex = Regex("""(?<![a-zа-яё0-9])(?:серия|серии|эпизод|episode|ep\.?)\s*[:#№\-]?\s*0*(\d{1,4})(?!\d)""", RegexOption.IGNORE_CASE)
    private val episodeRangeRegex = Regex("""(?<!\d)(\d{1,3})\s*[-–—]\s*(\d{1,3})\s*(?:сери(?:и|й|я)|сер\.?|эпизод(?:ы|ов)?|ep)""", RegexOption.IGNORE_CASE)
    private val episodeRangeAfterRegex = Regex("""(?:серии|серий|эпизоды|episodes)\s*[:#№]?\s*(\d{1,3})\s*[-–—]\s*(\d{1,3})(?!\d)""", RegexOption.IGNORE_CASE)
    private val yearRegex = Regex("""(?<!\d)(19\d{2}|20[0-2]\d)(?!\d)""")
    private val vkWebRowRegex = Regex("""href="[^"]*?/video(-?\d+)_(\d+)[^"]*"[^>]*>([^<]{4,140})<""", RegexOption.IGNORE_CASE)

    private sealed interface RuTubeVerifyResult {
        data class PlayableHLS(
            val url: String,
            val maxWidth: Int = 0,
            val maxHeight: Int = 0
        ) : RuTubeVerifyResult {
            val isFullHD: Boolean get() = maxHeight >= 1000 || maxWidth >= 1800
            val isHD: Boolean get() = isFullHD || maxHeight >= 700 || maxWidth >= 1200
        }
        data object EmbedOnly : RuTubeVerifyResult
        data object Unavailable : RuTubeVerifyResult
    }

    @Volatile
    var lastDebug: String = ""
        private set

    private var lastRuTubeDebug: String = ""

    private val hlsResolutionRegex = Regex("""RESOLUTION=(\d+)x(\d+)""", RegexOption.IGNORE_CASE)

    private fun parseHlsMaxResolution(playlist: String): Pair<Int, Int> {
        var maxW = 0
        var maxH = 0
        for (m in hlsResolutionRegex.findAll(playlist)) {
            val w = m.groupValues[1].toIntOrNull() ?: 0
            val h = m.groupValues[2].toIntOrNull() ?: 0
            if (h > maxH || (h == maxH && w > maxW)) {
                maxW = w
                maxH = h
            }
        }
        return maxW to maxH
    }

    private fun hasUserOverriddenTemplate(title: String, originalTitle: String, isSeries: Boolean): Boolean {
        val combined = normalize("$title $originalTitle")
        for (rule in SourcesConfig.titleSiteOverrides) {
            if (rule.requireSeries && !isSeries) continue
            if (!rule.keywords.any { combined.contains(normalize(it)) }) continue
            if (rule.excludedKeywords.any { combined.contains(normalize(it)) }) continue
            val eff = effectiveTemplate(rule)
            val def = rule.urlTemplate.trim()
            return eff.isNotEmpty() && eff != def
        }
        return false
    }

    // Проверенные чистые RuTube HLS для фильмов, у которых в Collaps вшита заглушка Lift (liftapp.ink)
    private val cleanRuTubeOverrides: Map<Int, List<Pair<String, Int>>> = mapOf(
        485775 to listOf(
            "214ef1e8c6c83c6e1c46c5a861b2dd22" to 5788,
            "baca408537cdc197f8b71aa6c2684469" to 5591
        ), // В поисках Санта Лапуса (2010) — 720p 5.2 Mbps без Lift-заглушки
        694391 to listOf(
            "cd511c58eb2daebdcfa6fb12760dce19" to 5173
        ), // Санта Лапус 2: Санта лапушки (2012) — 720p 5.3 Mbps без Lift-заглушки
        432619 to listOf(
            "7bdb92b6f83ac017809f3caeb1a01733" to 5312
        ) // Санта-щенки / Рождественская пятёрка (2009) — 1080p Full HD
    )

    private fun resolveCleanRuTubeOverride(
        kpId: Int,
        title: String,
        blockedIds: Set<String>
    ): List<ResolvedVideo> {
        val entries = cleanRuTubeOverrides[kpId] ?: return emptyList()
        val found = mutableListOf<ResolvedVideo>()
        for ((idx, pair) in entries.withIndex()) {
            val (videoId, dur) = pair
            val rid = "rt_clean_${kpId}_$videoId"
            if (blockedIds.contains(rid)) continue
            when (val verify = verifyAndEnrichRuTubeCandidate(videoId)) {
                is RuTubeVerifyResult.PlayableHLS -> {
                    val qLabel = when {
                        verify.isFullHD -> "1080p"
                        verify.isHD -> "720p"
                        else -> "HLS"
                    }
                    found.add(
                        ResolvedVideo(
                            id = rid,
                            sourceName = "RuTube (HLS $qLabel)",
                            title = title,
                            durationSeconds = dur,
                            embedURL = "https://rutube.ru/play/embed/$videoId",
                            directStreamURL = verify.url,
                            streamHeaders = mapOf(
                                "User-Agent" to HttpClientProvider.MOBILE_USER_AGENT,
                                "Referer" to "https://rutube.ru/"
                            ),
                            score = 520 - idx
                        )
                    )
                }
                else -> Unit
            }
        }
        return found
    }

    suspend fun resolve(
        title: String,
        originalTitle: String,
        year: String,
        isSeries: Boolean,
        isAnime: Boolean,
        season: Int,
        episode: Int,
        voiceover: String,
        preferredSource: MediaSourcePreference = MediaSourcePreference.AUTO,
        blockedIds: Set<String> = emptySet(),
        normalizedKey: String = "",
        kinopoiskId: Int? = null
    ): List<ResolvedVideo> = withContext(Dispatchers.IO) {
        // 0. Пользовательский шаблон из Настроек (если явно изменён)
        val hasCustomUserTemplate = hasUserOverriddenTemplate(title, originalTitle, isSeries)
        if (hasCustomUserTemplate) {
            resolveTitleSiteOverride(title, originalTitle, isSeries, season, episode)?.let { override ->
                if (!blockedIds.contains(override.id)) {
                    if (override.directStreamURL != null) return@withContext listOf(override)
                    val resolved = withTimeoutOrNull(12_000L) {
                        StreamLinkResolver.resolve(override.embedURL, season = season, episode = episode)
                    }
                    if (resolved != null) {
                        return@withContext listOf(
                            override.copy(directStreamURL = resolved.url, streamHeaders = resolved.headers)
                        )
                    }
                    return@withContext listOf(override)
                }
            }
        }

        // 0.5. Проверенные чистые RuTube HLS для фильмов с битой заглушкой в Collaps (например, Санта Лапус 1/2)
        if (kinopoiskId != null && !isSeries && preferredSource == MediaSourcePreference.AUTO) {
            val cleanOverride = resolveCleanRuTubeOverride(kinopoiskId, title, blockedIds)
            if (cleanOverride.isNotEmpty()) {
                lastDebug = "kp=$kinopoiskId clean_rt=${cleanOverride.size}"
                return@withContext cleanOverride
            }
        }

        // 1. Специализированные источники для аниме (AniLibria + Kodik)
        val specialAnimeVideos = mutableListOf<ResolvedVideo>()
        if (isAnime && preferredSource == MediaSourcePreference.AUTO) {
            val shikiId = if (normalizedKey.startsWith("shiki_")) {
                normalizedKey.removePrefix("shiki_")
            } else {
                null
            }

            coroutineScope {
                val kodikDeferred = async {
                    AnimeSourcesResolver.resolveKodik(
                        shikimoriId = shikiId,
                        title = title,
                        season = season,
                        episode = episode,
                        preferredVoiceover = voiceover
                    )
                }
                val anilibriaDeferred = async {
                    AnimeSourcesResolver.resolveAniLibria(
                        title = title,
                        originalTitle = originalTitle,
                        season = season,
                        episode = episode
                    )
                }

                val kodikFound = kodikDeferred.await()
                val anilibriaFound = anilibriaDeferred.await()

                val wantsAniLibria = voiceover.lowercase().contains("anilibria")
                if (wantsAniLibria && anilibriaFound != null && !blockedIds.contains(anilibriaFound.id)) {
                    specialAnimeVideos.add(anilibriaFound)
                }
                specialAnimeVideos.addAll(kodikFound.filter { !blockedIds.contains(it.id) })
                if (!wantsAniLibria && anilibriaFound != null && !blockedIds.contains(anilibriaFound.id)) {
                    specialAnimeVideos.add(anilibriaFound)
                }
            }

            val wantsAniLibria = voiceover.lowercase().contains("anilibria")
            if (specialAnimeVideos.isEmpty()) {
                val yaniVideos = AnimeSourcesResolver.resolveYaniKodik(
                    title = title,
                    originalTitle = originalTitle,
                    season = season,
                    episode = episode,
                    preferredVoiceover = voiceover
                )
                specialAnimeVideos.addAll(yaniVideos.filter { !blockedIds.contains(it.id) })
            }
            if (specialAnimeVideos.isNotEmpty() &&
                (wantsAniLibria || specialAnimeVideos.any { it.id.startsWith("kodik_") || it.id.startsWith("anilibria_") || it.id.startsWith("yani_") })
            ) {
                return@withContext specialAnimeVideos.take(8)
            }
        }

        // 1.5. Прямой Kinopoisk-источник: запускаем ПАРАЛЛЕЛЬНО:
        //  - Kinobox (Veoveo/Turbo 1080p, если доступен),
        //  - RuTube Full HD (строгий поиск 1080p HLS без DRM/рекламы),
        //  - зеркала Collaps (nextembed / ortified / datavex / kinogram, 720p — гарантированный резерв).
        if (kinopoiskId != null && preferredSource == MediaSourcePreference.AUTO) {
            val epLabel = if (isSeries) " — С$season Э$episode" else ""
            val dxId = "dx_${kinopoiskId}_${season}_$episode"
            val rtDurationRange = if (isSeries) 1100..5400 else 3600..16000
            val cleanVoice = voiceover.replace("(Нативный HLS)", "").trim()

            val (kbList, colResult, rtFullHD) = coroutineScope {
                val kbDeferred = async {
                    withTimeoutOrNull(4_500L) {
                        runCatching {
                            KinoboxResolver.resolveAll(
                                kpId = kinopoiskId,
                                isSeries = isSeries,
                                season = season,
                                episode = episode,
                                originalTitle = originalTitle
                            )
                        }.getOrElse { emptyList() }
                    }.orEmpty()
                }
                val colDeferred = async {
                    if (blockedIds.contains(dxId)) {
                        null
                    } else {
                        withTimeoutOrNull(7_000L) {
                            StreamLinkResolver.resolveCollaps(
                                kpId = kinopoiskId,
                                isSeries = isSeries,
                                season = season,
                                episode = episode
                            )
                        }
                    }
                }
                val rtDeferred = async {
                    withTimeoutOrNull(7_500L) {
                        resolveRuTubeFullHD(
                            title = title,
                            originalTitle = originalTitle,
                            year = year,
                            isSeries = isSeries,
                            season = season,
                            episode = episode,
                            voiceover = cleanVoice,
                            durationRange = rtDurationRange,
                            blockedIds = blockedIds
                        )
                    }
                }

                // Ждём быстрые чистые источники (RuTube 1080p/720p и Kinobox) — не позволяем
                // Collaps перехватить победу раньше, т.к. Collaps/interkh.com подменяет поток на рекламу Lift.
                var kbRes: List<KinoboxResolved>? = null
                var colRes: StreamLinkResolver.CollapsResolved? = null
                var rtRes: ResolvedVideo? = null
                var cleanWinner = false
                var colDone = false
                val startWait = kotlinx.coroutines.channels.Channel<Int>(capacity = 4)
                val w1 = launch { kbRes = kbDeferred.await(); startWait.trySend(1) }
                val w2 = launch { colRes = colDeferred.await(); startWait.trySend(2) }
                val w3 = launch { rtRes = rtDeferred.await(); startWait.trySend(3) }

                var received = 0
                while (received < 3) {
                    val got = if (cleanWinner) {
                        withTimeoutOrNull(900L) { startWait.receive() } ?: break
                    } else {
                        startWait.receive()
                    }
                    received++
                    if (got == 2) colDone = true
                    if ((got == 1 && !kbRes.isNullOrEmpty()) || (got == 3 && rtRes != null)) {
                        cleanWinner = true
                        // Если RuTube 1080p/720p уже готов — не ждём медленный Collaps!
                        if (got == 3 && rtRes != null && (colDone || !isSeries)) {
                            if (kbRes == null) {
                                val kbNow = withTimeoutOrNull(700L) { kbDeferred.await() }
                                if (kbNow != null) kbRes = kbNow
                            }
                            break
                        }
                    }
                }
                w1.cancel(); w2.cancel(); w3.cancel()
                kbDeferred.cancel(); colDeferred.cancel(); rtDeferred.cancel()
                Triple(kbRes.orEmpty(), colRes, rtRes)
            }

            lastDebug = "kp=$kinopoiskId src=${preferredSource.rawValue} kb=${kbList.size} col=${StreamLinkResolver.lastDebug} rt=${lastRuTubeDebug}"

            val mappedKB = kbList.mapIndexedNotNull { idx, kb ->
                val kbId = if (idx == 0) "kb_${kinopoiskId}_${season}_$episode" else "kb_${kinopoiskId}_${season}_${episode}_$idx"
                if (blockedIds.contains(kbId)) return@mapIndexedNotNull null
                ResolvedVideo(
                    id = kbId,
                    sourceName = kb.sourceName,
                    title = "$title$epLabel",
                    durationSeconds = if (isSeries) 2700 else 6600,
                    embedURL = kb.pageUrl,
                    directStreamURL = kb.link.url,
                    streamHeaders = kb.link.headers,
                    qualityOptions = kb.qualities,
                    score = 460 - idx
                )
            }
            val dxVideo = colResult?.let { res ->
                ResolvedVideo(
                    id = dxId,
                    sourceName = "Collaps (HLS 720p)",
                    title = "$title$epLabel",
                    durationSeconds = if (isSeries) 2700 else 6600,
                    embedURL = res.embedUrl,
                    directStreamURL = res.link.url,
                    streamHeaders = res.link.headers,
                    score = 455
                )
            }

            val kbBestHeight = kbList.maxOfOrNull { it.maxHeight } ?: 0
            val kbHasQualityChoice = kbList.any { it.qualities.size > 1 }
            val assembled = mutableListOf<ResolvedVideo>()
            if (mappedKB.isNotEmpty() && kbBestHeight >= 1000) {
                assembled.addAll(mappedKB)
                if (rtFullHD != null) assembled.add(rtFullHD)
                if (dxVideo != null) assembled.add(dxVideo)
            } else if (rtFullHD != null) {
                assembled.add(rtFullHD)
                if (dxVideo != null) assembled.add(dxVideo)
                assembled.addAll(mappedKB)
            } else if (mappedKB.isNotEmpty() && (kbBestHeight >= 720 || kbHasQualityChoice)) {
                assembled.addAll(mappedKB)
                if (dxVideo != null) assembled.add(dxVideo)
            } else if (dxVideo != null) {
                assembled.add(dxVideo)
                assembled.addAll(mappedKB)
            } else {
                assembled.addAll(mappedKB)
            }
            if (assembled.isNotEmpty()) {
                return@withContext assembled.distinctBy { it.id }.take(8)
            }
        }

        // 1.7. Встроенный оверрайд — только если Kinobox/Collaps ничего не нашли
        if (!hasCustomUserTemplate) {
            resolveTitleSiteOverride(title, originalTitle, isSeries, season, episode)?.let { override ->
                if (!blockedIds.contains(override.id)) {
                    if (override.directStreamURL != null) return@withContext listOf(override)
                    val resolved = withTimeoutOrNull(6_000L) {
                        StreamLinkResolver.resolve(override.embedURL, season = season, episode = episode)
                    }
                    if (resolved != null) {
                        return@withContext listOf(
                            override.copy(directStreamURL = resolved.url, streamHeaders = resolved.headers)
                        )
                    }
                }
            }
        }

        // 2. Поиск по RuTube и VK Видео
        val durationRange: IntRange = when {
            isAnime && isSeries -> 900..2700
            isSeries -> 1100..5400
            else -> 3600..16000
        }

        val cleanVoiceover = voiceover
            .replace("(Нативный HLS)", "")
            .trim()

        val queries = buildQueries(
            title = title,
            originalTitle = originalTitle,
            year = year,
            isSeries = isSeries,
            isAnime = isAnime,
            season = season,
            episode = episode,
            voiceover = cleanVoiceover
        )

        val allCandidates = coroutineScope {
            queries.map { query ->
                async {
                    searchPlatforms(
                        query = query,
                        minDuration = durationRange.first,
                        preferredSource = preferredSource
                    )
                }
            }.awaitAll().flatten()
        }

        var strictResults = filterAndRankStrict(
            candidates = allCandidates,
            title = title,
            originalTitle = originalTitle,
            year = year,
            isSeries = isSeries,
            season = season,
            episode = episode,
            voiceover = cleanVoiceover,
            durationRange = durationRange,
            blockedIds = blockedIds
        )

        // Для коротких советских/анимационных мультфильмов (например, 8–20 минут на RuTube),
        // которых нет в Collaps, делаем запасной поиск с расширенным диапазоном длительности.
        if (strictResults.isEmpty() && !isSeries) {
            val relaxedRange = 300..16000
            val extraCandidates = coroutineScope {
                queries.take(2).map { query ->
                    async {
                        searchPlatforms(
                            query = query,
                            minDuration = relaxedRange.first,
                            preferredSource = preferredSource
                        )
                    }
                }.awaitAll().flatten()
            }
            strictResults = filterAndRankStrict(
                candidates = allCandidates + extraCandidates,
                title = title,
                originalTitle = originalTitle,
                year = year,
                isSeries = isSeries,
                season = season,
                episode = episode,
                voiceover = cleanVoiceover,
                durationRange = relaxedRange,
                blockedIds = blockedIds
            )
        }

        // Проверяем топ-8 кандидатов RuTube на реальную воспроизводимость (убираем платные PREMIER/DRM/недоступные!)
        val topStrict = strictResults.take(8)
        val restStrict = strictResults.drop(8)
        val enrichedTop = coroutineScope {
            topStrict.map { video ->
                async {
                    if (video.id.startsWith("rt_")) {
                        val rtId = video.id.removePrefix("rt_")
                        when (val status = verifyAndEnrichRuTubeCandidate(rtId)) {
                            is RuTubeVerifyResult.PlayableHLS -> {
                                val label = when {
                                    status.isFullHD -> "RuTube (HLS 1080p)"
                                    status.isHD -> "RuTube (HLS 720p)"
                                    else -> "RuTube (Нативный HLS)"
                                }
                                val bonus = when {
                                    status.isFullHD -> 40
                                    status.isHD -> 25
                                    else -> 15
                                }
                                video.copy(
                                    sourceName = label,
                                    directStreamURL = status.url,
                                    streamHeaders = StreamLinkResolver.defaultHeaders(status.url),
                                    score = video.score + bonus
                                )
                            }
                            RuTubeVerifyResult.EmbedOnly -> video
                            RuTubeVerifyResult.Unavailable -> null
                        }
                    } else {
                        video
                    }
                }
            }.awaitAll().filterNotNull()
        }

        val combined = (specialAnimeVideos + enrichedTop + restStrict).sortedWith(
            compareByDescending<ResolvedVideo> { it.score }
                .thenByDescending { it.durationSeconds }
        )

        if (combined.isEmpty() && kinopoiskId != null) {
            val webId = "web_col_${kinopoiskId}_${season}_$episode"
            if (!blockedIds.contains(webId)) {
                val embedUrl = if (isSeries) {
                    "https://api.nextembed.ws/embed/kp/$kinopoiskId?theme=2&season=$season&episode=$episode&sharing=false&fullscreenTitleOnly=true&noPreview=true"
                } else {
                    "https://api.nextembed.ws/embed/kp/$kinopoiskId?theme=2&sharing=false&fullscreenTitleOnly=true&noPreview=true"
                }
                val epLabel = if (isSeries) " — С$season Э$episode" else ""
                return@withContext listOf(
                    ResolvedVideo(
                        id = webId,
                        sourceName = "Collaps (Веб-плеер)",
                        title = "$title$epLabel",
                        durationSeconds = if (isSeries) 2700 else 6600,
                        embedURL = embedUrl,
                        directStreamURL = null,
                        score = 10
                    )
                )
            }
        }

        if (combined.isEmpty()) {
            lastDebug = "kp=${kinopoiskId ?: "none"} src=${preferredSource.rawValue} cands=${allCandidates.size} strict=${strictResults.size} col=${StreamLinkResolver.lastDebug} rt=$lastRuTubeDebug"
        }

        if (combined.isEmpty() && preferredSource == MediaSourcePreference.VK) {
            val vkQuery = queries.firstOrNull() ?: title
            val encoded = Uri.encode(vkQuery)
            return@withContext listOf(
                ResolvedVideo(
                    id = "vk_web_${vkQuery.hashCode()}",
                    sourceName = "VK Видео (Поиск)",
                    title = "$title — выберите видео в VK",
                    durationSeconds = 0,
                    embedURL = "https://vkvideo.ru/?q=$encoded",
                    directStreamURL = null,
                    score = 1
                )
            )
        }

        combined.take(8)
    }

    private fun resolveTitleSiteOverride(
        title: String,
        originalTitle: String,
        isSeries: Boolean,
        season: Int,
        episode: Int
    ): ResolvedVideo? {
        val combinedTitle = normalize("$title $originalTitle")

        for (rule in SourcesConfig.titleSiteOverrides) {
            if (rule.requireSeries && !isSeries) continue
            if (!rule.keywords.any { combinedTitle.contains(normalize(it)) }) continue
            if (rule.excludedKeywords.any { combinedTitle.contains(normalize(it)) }) continue

            val template = effectiveTemplate(rule)
            if (template.isEmpty()) continue

            return buildOverrideVideo(
                siteName = rule.siteName,
                template = template,
                title = title,
                season = season,
                episode = episode
            )
        }
        return null
    }

    private fun effectiveTemplate(rule: TitleSiteOverride): String {
        val keywords = rule.keywords.map(::normalize)
        val userTemplate = when {
            keywords.any { it.contains("бесстыж") || it.contains("shameless") } ->
                PlayerSettings.shamelessSiteTemplate
            keywords.any { it.contains("декстер") || it.contains("dexter") } ->
                PlayerSettings.dexterSiteTemplate
            else -> ""
        }
        val cleanedUser = userTemplate.trim()
        return cleanedUser.ifEmpty { rule.urlTemplate.trim() }
    }

    private fun buildOverrideVideo(
        siteName: String,
        template: String,
        title: String,
        season: Int,
        episode: Int
    ): ResolvedVideo? {
        val filled = template
            .replace("{season}", season.toString())
            .replace("{episode}", episode.toString())
            .replace("{s02}", "%02d".format(season))
            .replace("{e02}", "%02d".format(episode))

        val withScheme = if (filled.startsWith("http://") || filled.startsWith("https://")) {
            filled
        } else {
            "https://$filled"
        }

        val uri = runCatching { Uri.parse(withScheme) }.getOrNull() ?: return null
        if (uri.scheme.isNullOrEmpty()) return null

        val lower = withScheme.lowercase()
        val isDirect = lower.contains(".m3u8") || lower.contains(".mp4")

        return ResolvedVideo(
            id = "override_${siteName}_${season}_$episode",
            sourceName = siteName,
            title = "$title — С$season Э$episode",
            durationSeconds = 3200,
            embedURL = withScheme,
            directStreamURL = if (isDirect) withScheme else null,
            score = 500
        )
    }

    private fun buildQueries(
        title: String,
        originalTitle: String,
        year: String,
        isSeries: Boolean,
        isAnime: Boolean,
        season: Int,
        episode: Int,
        voiceover: String
    ): List<String> {
        val cleanTitle = title.trim()
        val cleanOrig = originalTitle.trim()
        val cleanYear = if (year == "—" || year.isEmpty()) "" else year.take(4)
        val hasDistinctOrig = cleanOrig.isNotEmpty() && normalize(cleanOrig) != normalize(cleanTitle)

        val list = mutableListOf<String>()

        if (isSeries) {
            if (isAnime && season == 1) {
                list.add("$cleanTitle $episode серия $voiceover")
                list.add("$cleanTitle $episode серия")
                list.add("$cleanTitle 1 сезон $episode серия")
            } else {
                list.add("$cleanTitle $season сезон $episode серия $voiceover")
                list.add("$cleanTitle $season сезон $episode серия")
                if (season == 1) {
                    list.add("$cleanTitle $episode серия")
                }
            }
            if (hasDistinctOrig) {
                val sPad = "%02d".format(season)
                val ePad = "%02d".format(episode)
                list.add("$cleanOrig $season сезон $episode серия")
                list.add("$cleanOrig S${sPad}E$ePad")
            }
        } else {
            list.add("$cleanTitle $cleanYear фильм $voiceover")
            list.add("$cleanTitle $cleanYear фильм")
            list.add("$cleanTitle $cleanYear")
            if (hasDistinctOrig) {
                list.add("$cleanOrig $cleanYear")
            }
        }

        val seen = mutableSetOf<String>()
        return list
            .map { it.replace("  ", " ").trim() }
            .filter { it.isNotEmpty() && seen.add(it.lowercase()) }
    }

    private suspend fun searchPlatforms(
        query: String,
        minDuration: Int,
        preferredSource: MediaSourcePreference
    ): List<ResolvedVideo> = coroutineScope {
        val jobs = mutableListOf<kotlinx.coroutines.Deferred<List<ResolvedVideo>>>()
        val vkToken = PlayerSettings.effectiveVKToken

        if (preferredSource == MediaSourcePreference.AUTO || preferredSource == MediaSourcePreference.RUTUBE) {
            jobs.add(async { searchRuTube(query) })
        }
        if (preferredSource == MediaSourcePreference.AUTO || preferredSource == MediaSourcePreference.VK) {
            jobs.add(async {
                if (vkToken.isNotEmpty()) {
                    val apiItems = searchVKAPI(query, minDuration, vkToken)
                    if (apiItems.isNotEmpty()) return@async apiItems
                }
                searchVKPublicWeb(query)
            })
        }
        jobs.awaitAll().flatten()
    }

    private fun filterAndRankStrict(
        candidates: List<ResolvedVideo>,
        title: String,
        originalTitle: String,
        year: String,
        isSeries: Boolean,
        season: Int,
        episode: Int,
        voiceover: String,
        durationRange: IntRange,
        blockedIds: Set<String>
    ): List<ResolvedVideo> {
        val voWords = significantTokens(voiceover)
        val expectedYearInt = year.take(4).toIntOrNull()
        val isForeignShow = originalTitle.isNotEmpty() && latinRegex.containsMatchIn(originalTitle)

        val seenURLs = mutableSetOf<String>()
        val scored = mutableListOf<ResolvedVideo>()

        for (item in candidates) {
            if (blockedIds.contains(item.id)) continue
            if (!seenURLs.add(item.embedURL)) continue

            val normTitle = normalize(item.title)

            if (junkKeywords.any { normTitle.contains(it) }) continue
            if (isSeries && containsEpisodeRange(normTitle)) continue
            if (isForeignShow && foreignRemakeMarkers.any { normTitle.contains(it) }) continue

            if (item.durationSeconds > 0 && item.durationSeconds !in durationRange) continue

            val ruMatch = matchTitle(normTitle, title)
            val origMatch = matchTitle(normTitle, originalTitle)
            val titleScore = maxOf(ruMatch.second, origMatch.second)
            if (!ruMatch.first && !origMatch.first) continue

            val mentionedYears = extractYears(normTitle)
            var yearBonus = 0
            if (expectedYearInt != null && mentionedYears.isNotEmpty()) {
                if (isSeries) {
                    if (mentionedYears.all { it < expectedYearInt - 1 }) continue
                    if (season == 1 && mentionedYears.all { it > expectedYearInt + 2 }) continue
                    if (mentionedYears.any { abs(it - expectedYearInt) <= 1 }) yearBonus = 25
                } else {
                    if (mentionedYears.contains(expectedYearInt)) {
                        yearBonus = 30
                    } else if (mentionedYears.any { abs(it - expectedYearInt) == 1 }) {
                        yearBonus = 15
                    } else {
                        continue
                    }
                }
            }

            val parsed = extractSeasonAndEpisode(normTitle)
            var score = titleScore + yearBonus + item.score

            if (isSeries) {
                if (parsed.second != setOf(episode)) continue
                score += 100
                if (parsed.first.isNotEmpty()) {
                    if (parsed.first != setOf(season)) continue
                    score += 60
                } else {
                    if (season != 1) continue
                    score += 15
                }
            } else {
                if (parsed.second.isNotEmpty() || parsed.first.isNotEmpty()) continue
                // Короткие ролики (<76 мин) без слова «фильм»/«hd» часто оказываются подкастами
                if (item.durationSeconds in 1..4560 && !normTitle.contains("фильм") && !normTitle.contains("hd")) {
                    score -= 30
                }
            }

            if (voWords.isNotEmpty() && voWords.any { normTitle.contains(it) }) {
                score += 25
            }
            if (item.sourceName == "VK Видео" && isSeries) {
                score += 15
            }

            scored.add(item.copy(directStreamURL = null, score = score))
        }

        return scored.sortedWith(
            compareByDescending<ResolvedVideo> { it.score }
                .thenByDescending { it.durationSeconds }
        )
    }

    private fun normalize(text: String): String =
        text.lowercase().replace('ё', 'е')

    private fun tokenize(normalized: String): List<String> =
        normalized.split(nonAlnumRegex).filter { it.isNotEmpty() }

    private fun significantTokens(text: String): List<String> {
        val all = tokenize(normalize(text))
        val filtered = all.filter { it.length >= 2 && !stopWords.contains(it) }
        return filtered.ifEmpty { all }
    }

    private fun matchTitle(videoNormTitle: String, expectedTitle: String): Pair<Boolean, Int> {
        val expectedNorm = normalize(expectedTitle).trim()
        if (expectedNorm.isEmpty()) return false to 0

        // Особый случай вроде «1+1»: токенизация превращает «1+1» в ["1", "1"],
        // из-за чего совпадают посторонние фильмы с цифрой «1» (например «Один дома 1»).
        if (expectedNorm == "1+1") {
            val matched = videoNormTitle.contains("1+1") ||
                videoNormTitle.contains("1 + 1") ||
                videoNormTitle.contains("один плюс один") ||
                videoNormTitle.contains("неприкасаемые")
            return if (matched) true to 100 else false to 0
        }

        val videoTokens = tokenize(videoNormTitle)
        val expectedTokens = significantTokens(expectedNorm)
        if (expectedTokens.isEmpty()) return false to 0

        val expectedAllTokens = tokenize(expectedNorm).toSet()
        val extraWordCount = videoTokens.count { token ->
            if (stopWords.contains(token)) return@count false
            val yr = token.toIntOrNull()
            if (token.length == 4 && yr != null && yr in 1900..2099) return@count false
            if (expectedAllTokens.contains(token)) return@count false
            val stemMatch = expectedTokens.any { expectedWord ->
                if (expectedWord.length >= 5 && token.length >= 5) {
                    val stemLen = maxOf(4, expectedWord.length - 2)
                    val stem = expectedWord.substring(0, stemLen)
                    token.startsWith(stem) && abs(token.length - expectedWord.length) <= 2
                } else {
                    false
                }
            }
            !stemMatch
        }
        val extraPenalty = minOf(36, extraWordCount * 6)

        val videoJoined = " " + videoTokens.joinToString(" ") + " "
        val expectedJoined = " " + tokenize(expectedNorm).joinToString(" ") + " "
        if (videoJoined.contains(expectedJoined)) {
            return true to maxOf(25, 80 + expectedTokens.size * 10 - extraPenalty)
        }

        var matchedCount = 0
        for (expectedWord in expectedTokens) {
            val wordMatched = videoTokens.any { token ->
                if (token == expectedWord) return@any true
                if (expectedWord.length >= 5 && token.length >= 5) {
                    val stemLen = maxOf(4, expectedWord.length - 2)
                    val stem = expectedWord.substring(0, stemLen)
                    if (token.startsWith(stem) && abs(token.length - expectedWord.length) <= 2) return@any true
                }
                false
            }
            if (wordMatched) matchedCount++
        }

        val requiredCount = if (expectedTokens.size <= 3) {
            expectedTokens.size
        } else {
            ceil(expectedTokens.size * 0.8).toInt()
        }

        if (matchedCount < requiredCount) return false to 0
        return true to maxOf(25, 40 + matchedCount * 15 - extraPenalty)
    }

    private fun extractYears(text: String): List<Int> =
        yearRegex.findAll(text).mapNotNull { it.groupValues[1].toIntOrNull() }.toList()

    private fun extractSeasonAndEpisode(text: String): Pair<Set<Int>, Set<Int>> {
        val seasons = mutableSetOf<Int>()
        val episodes = mutableSetOf<Int>()

        for (regex in listOf(sxeRegex, xFormatRegex)) {
            for (match in regex.findAll(text)) {
                match.groupValues[1].toIntOrNull()?.takeIf { it in 1..50 }?.let { seasons.add(it) }
                match.groupValues[2].toIntOrNull()?.takeIf { it in 1..1899 }?.let { episodes.add(it) }
            }
        }
        for (regex in listOf(seasonBeforeRegex, seasonAfterRegex)) {
            for (match in regex.findAll(text)) {
                match.groupValues[1].toIntOrNull()?.takeIf { it in 1..50 }?.let { seasons.add(it) }
            }
        }
        for (regex in listOf(episodeBeforeRegex, episodeAfterRegex)) {
            for (match in regex.findAll(text)) {
                match.groupValues[1].toIntOrNull()?.takeIf { it in 1..1899 }?.let { episodes.add(it) }
            }
        }
        return seasons to episodes
    }

    private fun containsEpisodeRange(text: String): Boolean {
        for (regex in listOf(episodeRangeRegex, episodeRangeAfterRegex)) {
            for (match in regex.findAll(text)) {
                val a = match.groupValues[1].toIntOrNull() ?: continue
                val b = match.groupValues[2].toIntOrNull() ?: continue
                if (a < b && b < 1900) return true
            }
        }
        return false
    }

    // MARK: - RuTube API

    private fun searchRuTube(query: String): List<ResolvedVideo> {
        val url = Uri.parse("https://rutube.ru/api/search/video/").buildUpon()
            .appendQueryParameter("query", query)
            .appendQueryParameter("format", "json")
            .build()
            .toString()

        val req = Request.Builder()
            .url(url)
            .header("User-Agent", HttpClientProvider.MOBILE_USER_AGENT)
            .build()

        return runCatching {
            HttpClientProvider.client.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@use emptyList()
                val root = JSONObject(resp.body?.string().orEmpty())
                val results = root.optJSONArray("results") ?: return@use emptyList()
                val out = mutableListOf<ResolvedVideo>()

                for (i in 0 until results.length()) {
                    val item = results.optJSONObject(i) ?: continue
                    val id = item.optCleanString("id")
                    val title = item.optCleanString("title")
                    if (id.isEmpty() || title.isEmpty()) continue

                    val authorName = item.optJSONObject("author")?.optCleanString("name").orEmpty()
                    val categoryName = item.optJSONObject("category")?.optCleanString("name").orEmpty()
                    val description = item.optCleanString("description")

                    val normalizedCategory = normalize(categoryName)
                    if (junkMetadataCategories.any { normalizedCategory.contains(it) }) continue

                    val metadata = normalize("$authorName $categoryName $description")
                    if (junkMetadataKeywords.any { metadata.contains(it) }) continue

                    val normalizedTitle = normalize(title)
                    if (junkKeywords.any { normalizedTitle.contains(it) }) continue

                    val rawEmbed = item.optNullableString("embed_url") ?: "https://rutube.ru/play/embed/$id"
                    val duration = item.optInt("duration", 0)
                    val categoryBonus = when {
                        normalizedCategory.contains("фильм") || normalizedCategory.contains("сериал") -> 20
                        normalizedCategory.contains("разн") -> -10
                        else -> 0
                    }

                    out.add(
                        ResolvedVideo(
                            id = "rt_$id",
                            sourceName = "RuTube",
                            title = title,
                            durationSeconds = duration,
                            embedURL = rawEmbed,
                            directStreamURL = null,
                            score = categoryBonus
                        )
                    )
                }
                out
            }
        }.getOrElse { emptyList() }
    }

    private suspend fun resolveRuTubeFullHD(
        title: String,
        originalTitle: String,
        year: String,
        isSeries: Boolean,
        season: Int,
        episode: Int,
        voiceover: String,
        durationRange: IntRange,
        blockedIds: Set<String>
    ): ResolvedVideo? {
        val cleanYear = year.filter { it.isDigit() }.take(4)
        val queries = if (isSeries) {
            listOf(
                "$title $season сезон $episode серия",
                "$title S${season.toString().padStart(2, '0')}E${episode.toString().padStart(2, '0')}"
            )
        } else {
            buildList {
                if (cleanYear.length == 4) add("$title $cleanYear фильм")
                add("$title фильм")
                add(title)
            }.distinct()
        }

        val candidates = coroutineScope {
            queries.map { q -> async { searchRuTube(q) } }.awaitAll().flatten()
        }
        if (candidates.isEmpty()) {
            lastRuTubeDebug = "0cand"
            return null
        }

        var strict = filterAndRankStrict(
            candidates = candidates,
            title = title,
            originalTitle = originalTitle,
            year = year,
            isSeries = isSeries,
            season = season,
            episode = episode,
            voiceover = voiceover,
            durationRange = durationRange,
            blockedIds = blockedIds
        ).filter { it.id.startsWith("rt_") }.take(5)

        // Для короткометражных советских мультфильмов (Винни-Пух, Карлсон, Простоквашино, Умка и др.):
        // если полнометражных (>60 мин) совпадений нет, разрешаем 4–60 мин с тем же строгим совпадением названия.
        if (strict.isEmpty() && !isSeries && durationRange.first >= 3600) {
            strict = filterAndRankStrict(
                candidates = candidates,
                title = title,
                originalTitle = originalTitle,
                year = year,
                isSeries = false,
                season = season,
                episode = episode,
                voiceover = voiceover,
                durationRange = 240..3599,
                blockedIds = blockedIds
            ).filter { it.id.startsWith("rt_") }.take(5)
        }

        lastRuTubeDebug = "c${candidates.size}/s${strict.size}"

        // Принимаем любой чистый RuTube HLS (приоритет: 1080p > 720p > SD), чтобы не попадать на заглушку Lift в Collaps.
        val verifiedList = coroutineScope {
            strict.map { cand ->
                async {
                    val rtId = cand.id.removePrefix("rt_")
                    val verified = verifyAndEnrichRuTubeCandidate(rtId)
                    if (verified is RuTubeVerifyResult.PlayableHLS) {
                        val (qLabel, qScore) = when {
                            verified.isFullHD -> "1080p" to 468
                            verified.isHD -> "720p" to 462
                            else -> "HLS" to 457
                        }
                        cand.copy(
                            sourceName = "RuTube (HLS $qLabel)",
                            directStreamURL = verified.url,
                            streamHeaders = StreamLinkResolver.defaultHeaders(verified.url),
                            score = qScore
                        )
                    } else {
                        null
                    }
                }
            }.awaitAll().filterNotNull()
        }
        return verifiedList.maxByOrNull { it.score }
    }

    private fun verifyAndEnrichRuTubeCandidate(videoId: String): RuTubeVerifyResult {
        val url = "https://rutube.ru/api/play/options/$videoId/?format=json&no_404=true"
        val req = Request.Builder()
            .url(url)
            .header("User-Agent", HttpClientProvider.MOBILE_USER_AGENT)
            .header("Referer", "https://rutube.ru/")
            .build()

        val client = HttpClientProvider.client.newBuilder()
            .connectTimeout(3, TimeUnit.SECONDS)
            .readTimeout(4, TimeUnit.SECONDS)
            .build()

        val root = runCatching {
            client.newCall(req).execute().use { resp ->
                if (resp.code == 244 || resp.code == 403 || resp.code == 404 || resp.code == 451) {
                    return RuTubeVerifyResult.Unavailable
                }
                if (!resp.isSuccessful) return RuTubeVerifyResult.EmbedOnly
                JSONObject(resp.body?.string().orEmpty())
            }
        }.getOrNull() ?: return RuTubeVerifyResult.EmbedOnly

        val aclAllowed = root.optJSONObject("acl_access")?.optBoolean("allowed", true) ?: true
        if (!aclAllowed) return RuTubeVerifyResult.Unavailable
        if (root.has("drm_info") && !root.isNull("drm_info")) return RuTubeVerifyResult.Unavailable

        val detail = root.optJSONObject("detail")
        if (detail != null) {
            val detailType = detail.optCleanString("type").lowercase()
            val detailName = detail.optCleanString("name").lowercase()
            if (detailType.contains("subscription") || detailName.contains("подписк") || detailName.contains("premier")) {
                return RuTubeVerifyResult.Unavailable
            }
        }

        val balancer = root.optJSONObject("video_balancer")
        val m3u8Url = balancer?.optNullableString("m3u8") ?: balancer?.optNullableString("hls")
        if (m3u8Url == null || !m3u8Url.startsWith("http")) {
            return RuTubeVerifyResult.EmbedOnly
        }

        val checkReq = Request.Builder()
            .url(m3u8Url)
            .header("User-Agent", HttpClientProvider.MOBILE_USER_AGENT)
            .header("Referer", "https://rutube.ru/")
            .build()

        val playlistHead = runCatching {
            client.newCall(checkReq).execute().use { resp ->
                if (!resp.isSuccessful && resp.code != 206) return@use ""
                val src = resp.body?.source() ?: return@use ""
                val buf = okio.Buffer()
                while (buf.size < 32_768L) {
                    val read = src.read(buf, minOf(4096L, 32_768L - buf.size))
                    if (read == -1L) break
                }
                String(buf.readByteArray(), Charsets.UTF_8)
            }
        }.getOrDefault("")

        if (!playlistHead.contains("#EXTM3U")) return RuTubeVerifyResult.EmbedOnly
        val (maxW, maxH) = parseHlsMaxResolution(playlistHead)
        return RuTubeVerifyResult.PlayableHLS(m3u8Url, maxWidth = maxW, maxHeight = maxH)
    }

    // MARK: - VK Video API + Публичный веб-поиск

    private fun searchVKAPI(query: String, minDuration: Int, token: String): List<ResolvedVideo> {
        val url = Uri.parse("https://api.vk.com/method/video.search").buildUpon()
            .appendQueryParameter("q", query)
            .appendQueryParameter("longer", minDuration.toString())
            .appendQueryParameter("count", "15")
            .appendQueryParameter("access_token", token)
            .appendQueryParameter("v", "5.199")
            .build()
            .toString()

        return runCatching {
            HttpClientProvider.client.newCall(Request.Builder().url(url).build()).execute().use { resp ->
                val root = JSONObject(resp.body?.string().orEmpty())
                val items = root.optJSONObject("response")?.optJSONArray("items") ?: return@use emptyList()
                val out = mutableListOf<ResolvedVideo>()
                for (i in 0 until items.length()) {
                    val item = items.optJSONObject(i) ?: continue
                    val playerStr = item.optCleanString("player")
                    if (!playerStr.startsWith("http")) continue
                    val id = item.optInt("id")
                    val title = item.optNullableString("title") ?: query
                    val desc = item.optCleanString("description")
                    if (junkMetadataKeywords.any { normalize(desc).contains(it) }) continue
                    val dur = item.optInt("duration", 0)
                    out.add(
                        ResolvedVideo(
                            id = "vk_$id",
                            sourceName = "VK Видео",
                            title = title,
                            durationSeconds = dur,
                            embedURL = playerStr,
                            directStreamURL = null,
                            score = 0
                        )
                    )
                }
                out
            }
        }.getOrElse { emptyList() }
    }

    private fun searchVKPublicWeb(query: String): List<ResolvedVideo> {
        val url = "https://vkvideo.ru/?q=${Uri.encode(query)}"
        val req = Request.Builder()
            .url(url)
            .header("User-Agent", HttpClientProvider.MOBILE_USER_AGENT)
            .header("Accept-Language", "ru-RU,ru;q=0.9")
            .build()

        val client = HttpClientProvider.client.newBuilder()
            .readTimeout(10, TimeUnit.SECONDS)
            .build()

        return runCatching {
            client.newCall(req).execute().use { resp ->
                val bytes = resp.body?.bytes() ?: return@use emptyList()
                val ct = resp.header("Content-Type").orEmpty().lowercase()
                val html = if (ct.contains("1251")) {
                    String(bytes, Charset.forName("windows-1251"))
                } else {
                    String(bytes, Charsets.UTF_8)
                }
                if (html.isEmpty()) return@use emptyList()

                val found = mutableListOf<ResolvedVideo>()
                val seen = mutableSetOf<String>()
                for (match in vkWebRowRegex.findAll(html).take(15)) {
                    val oid = match.groupValues[1]
                    val vid = match.groupValues[2]
                    val rawTitle = match.groupValues[3].trim()
                    val key = "${oid}_$vid"
                    if (rawTitle.isEmpty() || !seen.add(key)) continue
                    found.add(
                        ResolvedVideo(
                            id = "vk_$key",
                            sourceName = "VK Видео",
                            title = rawTitle,
                            durationSeconds = 0,
                            embedURL = "https://vk.com/video_ext.php?oid=$oid&id=$vid&hd=2&autoplay=1",
                            directStreamURL = null,
                            score = 0
                        )
                    )
                }
                found
            }
        }.getOrElse { emptyList() }
    }
}
