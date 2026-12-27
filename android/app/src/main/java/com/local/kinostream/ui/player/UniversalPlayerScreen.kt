package com.local.kinostream.ui.player

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.FastForward
import androidx.compose.material.icons.filled.Flag
import androidx.compose.material.icons.filled.MovieFilter
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.local.kinostream.ui.components.TvOptionDialog
import com.local.kinostream.ui.components.TvPickerOption
import com.local.kinostream.data.EpisodeOption
import com.local.kinostream.data.AccountSync
import com.local.kinostream.data.KinoDatabase
import com.local.kinostream.data.MediaSourcePreference
import com.local.kinostream.data.PlaybackRequest
import com.local.kinostream.data.PlayerSettings
import com.local.kinostream.data.SeekCommand
import com.local.kinostream.data.VideoLinkConverter
import com.local.kinostream.data.VoiceoverOption
import com.local.kinostream.data.VoiceoverStreamOption
import com.local.kinostream.data.WatchHistoryItem
import com.local.kinostream.data.extractKinopoiskId
import com.local.kinostream.services.AutoStreamResolver
import com.local.kinostream.services.ResolvedStreamLink
import com.local.kinostream.services.ResolvedVideo
import com.local.kinostream.services.SearchAggregator
import com.local.kinostream.services.StreamLinkResolver
import com.local.kinostream.ui.theme.KPTheme
import com.local.kinostream.ui.theme.kpGlass
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull
import java.util.UUID

@Composable
fun UniversalPlayerScreen(
    request: PlaybackRequest,
    onDismiss: () -> Unit
) {
    val moderationRules by KinoDatabase.rules.collectAsState()

    var currentSeason by remember(request.id) { mutableIntStateOf(request.season) }
    var currentEpisode by remember(request.id) { mutableIntStateOf(request.episode) }
    var currentEpisodeTitle by remember(request.id) { mutableStateOf(request.episodeTitle) }
    var currentVoiceoverName by remember(request.id) { mutableStateOf(request.voiceoverName) }
    var currentStreamURL by remember(request.id) { mutableStateOf(request.streamURL) }
    var currentIsDirectStream by remember(request.id) { mutableStateOf(request.isDirectStream) }
    var loadedVoiceovers by remember(request.id) { mutableStateOf(request.allVoiceovers) }

    var resolvedVideos by remember { mutableStateOf<List<ResolvedVideo>>(emptyList()) }
    var selectedVideoIndex by remember { mutableIntStateOf(0) }
    var isResolving by remember { mutableStateOf(false) }
    var didCompleteInitialResolve by remember { mutableStateOf(false) }
    var showModerationSheet by remember { mutableStateOf(false) }
    var showSourceMenu by remember { mutableStateOf(false) }
    var resolveNonce by remember { mutableStateOf(UUID.randomUUID().toString()) }
    var resolveDiagnostic by remember { mutableStateOf("") }

    var interceptedStreamURL by remember { mutableStateOf<String?>(null) }
    var interceptedStreamHeaders by remember { mutableStateOf<Map<String, String>?>(null) }
    var failedInterceptedURLs by remember { mutableStateOf<Set<String>>(emptySet()) }

    var preResolvedStream by remember { mutableStateOf<ResolvedStreamLink?>(null) }
    var preResolvedStreamKey by remember { mutableStateOf<String?>(null) }
    var resolvedLinkAttempt by remember { mutableStateOf<String?>(null) }
    var failedPreResolvedURLs by remember { mutableStateOf<Set<String>>(emptySet()) }

    var currentSeconds by remember(request.id) { mutableDoubleStateOf(request.startTimeSeconds) }
    var totalDuration by remember(request.id) { mutableDoubleStateOf(0.0) }
    var seekCommand by remember { mutableStateOf<SeekCommand?>(null) }
    var introSkipped by remember { mutableStateOf(false) }
    var autoNextCountdown by remember { mutableStateOf<Int?>(null) }
    var autoNextCancelled by remember { mutableStateOf(false) }
    var statusBannerText by remember { mutableStateOf<String?>(null) }

    val currentContentKey = if (request.media.isSeries) {
        "${request.media.normalizedKey}_s${currentSeason}_e$currentEpisode"
    } else {
        request.media.normalizedKey
    }

    val seriesRule = moderationRules.firstOrNull { it.mediaKey == request.media.normalizedKey }
    val episodeRule = moderationRules.firstOrNull { it.mediaKey == currentContentKey }

    val activeSourcePreference = if (seriesRule != null && seriesRule.preferredSource != MediaSourcePreference.AUTO) {
        seriesRule.preferredSource
    } else {
        PlayerSettings.defaultSource
    }

    val activeCustomLink = episodeRule?.customURLString?.let { VideoLinkConverter.normalize(it) }
    val episodeResolveKey = "${currentVoiceoverName}_${currentSeason}_${currentEpisode}_${activeSourcePreference.rawValue}_$resolveNonce"
    val activeVideo = resolvedVideos.getOrNull(selectedVideoIndex)
    val isCustomOverrideSite = activeCustomLink != null ||
        (activeVideo?.id?.startsWith("override_") == true) ||
        (activeVideo?.id?.startsWith("web_col_") == true)

    val externalLinkToResolve: String? = when {
        activeCustomLink != null -> if (activeCustomLink.second) null else activeCustomLink.first
        activeVideo != null && activeVideo.id.startsWith("override_") && activeVideo.directStreamURL == null -> activeVideo.embedURL
        else -> null
    }
    val externalLinkKey = if (externalLinkToResolve != null) {
        "${externalLinkToResolve}|s${currentSeason}e$currentEpisode|$resolveNonce"
    } else {
        "none"
    }
    val needsExternalLinkResolution = externalLinkToResolve != null && resolvedLinkAttempt != externalLinkKey

    val resolvedDirectURL: String? = when {
        activeCustomLink != null -> when {
            activeCustomLink.second -> activeCustomLink.first
            preResolvedStream != null && preResolvedStreamKey == externalLinkKey -> preResolvedStream?.url
            else -> interceptedStreamURL
        }
        currentIsDirectStream -> currentStreamURL
        preResolvedStream != null && preResolvedStreamKey == externalLinkKey -> preResolvedStream?.url
        activeVideo?.directStreamURL != null -> activeVideo.directStreamURL
        else -> interceptedStreamURL
    }

    val directStreamHeaders: Map<String, String>? = resolvedDirectURL?.let { directURL ->
        when {
            preResolvedStream != null && preResolvedStreamKey == externalLinkKey && preResolvedStream?.url == directURL ->
                preResolvedStream?.headers
            directURL == interceptedStreamURL -> interceptedStreamHeaders
            activeCustomLink != null && activeCustomLink.second && activeCustomLink.first == directURL -> {
                val h = StreamLinkResolver.defaultHeaders(directURL)
                if (h.size > 1) h else null
            }
            activeVideo != null && activeVideo.directStreamURL == directURL && activeVideo.streamHeaders != null ->
                activeVideo.streamHeaders
            activeVideo != null && activeVideo.directStreamURL == directURL && activeVideo.id.startsWith("rt_") ->
                StreamLinkResolver.defaultHeaders(directURL)
            else -> null
        }
    }

    val showsLoadingScreen = when {
        resolvedDirectURL != null -> false
        needsExternalLinkResolution -> true
        isResolving -> true
        !didCompleteInitialResolve && activeCustomLink == null && !currentIsDirectStream -> true
        else -> false
    }

    val subtitle = if (request.media.isSeries) {
        "С$currentSeason Э$currentEpisode • $currentVoiceoverName"
    } else {
        currentVoiceoverName
    }

    val currentEpisodeVoiceovers: List<VoiceoverStreamOption> = remember(loadedVoiceovers, currentSeason, currentEpisode) {
        val mapped = loadedVoiceovers.mapNotNull { vo ->
            val s = vo.seasons.firstOrNull { it.id == currentSeason } ?: vo.seasons.firstOrNull()
            val ep = s?.episodes?.firstOrNull { it.id == currentEpisode } ?: s?.episodes?.firstOrNull()
            ep?.let { VoiceoverStreamOption(vo.id, vo.name, it.streamURL, it.isDirectStream) }
        }
        mapped.ifEmpty { request.availableVoiceovers }
    }

    val nextEpisodeTarget: Pair<Int, EpisodeOption>? = remember(loadedVoiceovers, currentVoiceoverName, currentSeason, currentEpisode) {
        if (!request.media.isSeries) return@remember null
        val vo = loadedVoiceovers.firstOrNull { it.name == currentVoiceoverName } ?: loadedVoiceovers.firstOrNull()
            ?: return@remember null
        val seasonObj = vo.seasons.firstOrNull { it.id == currentSeason }
        val nextEp = seasonObj?.episodes?.firstOrNull { it.id == currentEpisode + 1 }
        if (nextEp != null) return@remember currentSeason to nextEp
        val nextSeason = vo.seasons.firstOrNull { it.id == currentSeason + 1 }
        val firstEp = nextSeason?.episodes?.firstOrNull()
        if (nextSeason != null && firstEp != null) return@remember nextSeason.id to firstEp
        null
    }

    val shouldShowSkipIntroButton = PlayerSettings.skipIntroEnabled &&
        !introSkipped &&
        totalDuration > 0 &&
        currentSeconds >= 2.0 &&
        currentSeconds < PlayerSettings.introDurationSeconds &&
        totalDuration > PlayerSettings.introDurationSeconds + 30.0

    val shouldShowNextEpisodeOverlay = nextEpisodeTarget != null &&
        totalDuration > 0 &&
        run {
            val threshold = if (PlayerSettings.skipOutroEnabled) PlayerSettings.outroDurationSeconds.toDouble() else 30.0
            val remaining = totalDuration - currentSeconds
            remaining in 0.0..threshold
        }

    fun showBanner(text: String) {
        statusBannerText = text
    }

    LaunchedEffect(statusBannerText) {
        val current = statusBannerText ?: return@LaunchedEffect
        delay(4000)
        if (statusBannerText == current) {
            statusBannerText = null
        }
    }

    fun saveProgress(current: Double, duration: Double) {
        val sourceTitle = activeVideo?.sourceName ?: activeSourcePreference.title
        val existing = KinoDatabase.history.value.firstOrNull { it.contentKey == currentContentKey }
        val item = if (existing != null) {
            existing.copy(
                lastPositionSeconds = current,
                totalDurationSeconds = duration,
                providerName = sourceTitle,
                voiceoverName = currentVoiceoverName,
                lastWatchedAt = System.currentTimeMillis()
            )
        } else {
            WatchHistoryItem(
                contentKey = currentContentKey,
                normalizedMediaKey = request.media.normalizedKey,
                title = request.media.title,
                originalTitle = request.media.originalTitle,
                year = request.media.year,
                rating = request.media.rating,
                genre = request.media.genre,
                descriptionText = request.media.description,
                posterURLString = request.media.posterURL,
                backdropURLString = request.media.backdropURL,
                isSeries = request.media.isSeries,
                season = currentSeason,
                episode = currentEpisode,
                lastPositionSeconds = current,
                totalDurationSeconds = duration,
                providerName = sourceTitle,
                voiceoverName = currentVoiceoverName
            )
        }
        KinoDatabase.upsertHistory(item)
        // Отправляем прогресс на сервер синхронизации (если пользователь вошёл в аккаунт).
        AccountSync.scheduleSync()
    }

    fun skipIntroNow(banner: Boolean = false) {
        introSkipped = true
        val target = PlayerSettings.introDurationSeconds.toDouble()
        seekCommand = SeekCommand(seconds = target)
        currentSeconds = target
        if (banner) showBanner("Заставка пропущена")
    }

    fun goToNextEpisode(target: Pair<Int, EpisodeOption>) {
        autoNextCountdown = null
        autoNextCancelled = false
        introSkipped = false
        totalDuration = 0.0
        currentSeconds = 0.0
        interceptedStreamURL = null
        interceptedStreamHeaders = null
        didCompleteInitialResolve = false

        currentSeason = target.first
        currentEpisode = target.second.id
        currentEpisodeTitle = target.second.title
        currentStreamURL = target.second.streamURL
        currentIsDirectStream = target.second.isDirectStream
        showBanner("С${target.first} Э${target.second.id} — ${target.second.title}")
    }

    fun switchVoiceover(option: VoiceoverStreamOption) {
        if (option.name == currentVoiceoverName) return
        interceptedStreamURL = null
        interceptedStreamHeaders = null
        didCompleteInitialResolve = false
        currentVoiceoverName = option.name
        currentStreamURL = option.streamURL
        currentIsDirectStream = option.isDirectStream
    }

    fun handleProgressUpdate(current: Double, duration: Double) {
        currentSeconds = current
        totalDuration = duration
        saveProgress(current, duration)

        if (PlayerSettings.skipIntroEnabled && PlayerSettings.autoSkipIntro && !introSkipped) {
            val introEnd = PlayerSettings.introDurationSeconds.toDouble()
            if (current >= 2.0 && current < introEnd && duration > introEnd + 30.0) {
                skipIntroNow(banner = true)
            }
        }

        if (PlayerSettings.autoPlayNextEpisode && !autoNextCancelled && autoNextCountdown == null && nextEpisodeTarget != null) {
            val threshold = if (PlayerSettings.skipOutroEnabled) PlayerSettings.outroDurationSeconds.toDouble() else 15.0
            val remaining = duration - current
            if (remaining in 0.0..threshold) {
                autoNextCountdown = 5
            }
        }
    }

    BackHandler {
        if (showModerationSheet) {
            showModerationSheet = false
        } else {
            onDismiss()
        }
    }

    LaunchedEffect(request.id) {
        if (loadedVoiceovers.isEmpty()) {
            loadedVoiceovers = SearchAggregator.fetchVoiceovers(request.media)
        }
    }

    // Автоматический поиск потока
    LaunchedEffect(episodeResolveKey) {
        interceptedStreamURL = null
        interceptedStreamHeaders = null
        didCompleteInitialResolve = false

        if (request.media.normalizedKey.startsWith("rtmovie_") &&
            !request.media.isSeries &&
            activeCustomLink == null
        ) {
            resolvedVideos = listOf(
                ResolvedVideo(
                    id = request.media.normalizedKey,
                    sourceName = "RuTube",
                    title = request.media.title,
                    durationSeconds = 5400,
                    embedURL = request.media.pageURL,
                    directStreamURL = null,
                    score = 500
                )
            )
            isResolving = false
            didCompleteInitialResolve = true
            return@LaunchedEffect
        }

        if (currentIsDirectStream || activeCustomLink != null) {
            resolvedVideos = emptyList()
            selectedVideoIndex = 0
            isResolving = false
            didCompleteInitialResolve = true
            return@LaunchedEffect
        }

        isResolving = true
        selectedVideoIndex = 0
        resolvedVideos = emptyList()

        val blocked = episodeRule?.blockedVideoIds ?: emptySet()
        val isAnime = request.media.normalizedKey.startsWith("anilibria_") ||
            request.media.normalizedKey.startsWith("shiki_") ||
            request.media.normalizedKey.startsWith("builtin_a") ||
            request.media.genre.lowercase().contains("аниме")

        val kpId = extractKinopoiskId(request.media.normalizedKey, request.media.posterURL)

        resolvedVideos = runCatching {
            AutoStreamResolver.resolve(
                title = request.media.title,
                originalTitle = request.media.originalTitle,
                year = request.media.year,
                isSeries = request.media.isSeries,
                isAnime = isAnime,
                season = currentSeason,
                episode = currentEpisode,
                voiceover = currentVoiceoverName,
                preferredSource = activeSourcePreference,
                blockedIds = blocked,
                normalizedKey = request.media.normalizedKey,
                kinopoiskId = kpId
            )
        }.onFailure { err ->
            resolveDiagnostic = "ERR ${err::class.java.simpleName}: ${err.message?.take(80) ?: ""}"
        }.getOrElse { emptyList() }
        if (resolvedVideos.isEmpty() && resolveDiagnostic.isEmpty()) {
            resolveDiagnostic = AutoStreamResolver.lastDebug.ifEmpty { "kp=${kpId ?: "none"} src=${activeSourcePreference.rawValue}" }
        }
        isResolving = false
        didCompleteInitialResolve = true
    }

    // Резолв внешней ссылки/оверрайда (Бесстыжие, Декстер, Слово пацана, ручная ссылка)
    LaunchedEffect(externalLinkKey) {
        val target = externalLinkToResolve
        if (target == null) {
            preResolvedStream = null
            preResolvedStreamKey = null
            resolvedLinkAttempt = null
            return@LaunchedEffect
        }
        if (failedPreResolvedURLs.contains(target)) {
            preResolvedStream = null
            preResolvedStreamKey = null
            resolvedLinkAttempt = externalLinkKey
            return@LaunchedEffect
        }
        if (preResolvedStreamKey != externalLinkKey) {
            preResolvedStream = null
            preResolvedStreamKey = null
            interceptedStreamURL = null
            interceptedStreamHeaders = null
        }

        val resolved = withTimeoutOrNull(15_000L) {
            runCatching { StreamLinkResolver.resolve(target, currentSeason, currentEpisode) }.getOrNull()
        }
        if (resolved != null && !failedPreResolvedURLs.contains(resolved.url)) {
            preResolvedStream = resolved
            preResolvedStreamKey = externalLinkKey
        } else {
            preResolvedStream = null
            preResolvedStreamKey = null
        }
        resolvedLinkAttempt = externalLinkKey
    }

    // Обратный отсчёт автоперехода
    LaunchedEffect(autoNextCountdown, autoNextCancelled) {
        val count = autoNextCountdown ?: return@LaunchedEffect
        if (autoNextCancelled) return@LaunchedEffect
        if (count <= 0) {
            nextEpisodeTarget?.let { goToNextEpisode(it) }
            return@LaunchedEffect
        }
        delay(1000)
        if (!autoNextCancelled && autoNextCountdown == count) {
            autoNextCountdown = count - 1
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black)
    ) {
        when {
            showsLoadingScreen -> {
                Column(
                    modifier = Modifier.fillMaxSize(),
                    verticalArrangement = Arrangement.Center,
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    CircularProgressIndicator(color = KPTheme.accentOrange, strokeWidth = 3.dp)
                    Spacer(Modifier.height(14.dp))
                    Text(
                        text = "Ищем видео ($subtitle)...",
                        color = Color.White.copy(alpha = 0.85f),
                        fontSize = 14.sp
                    )
                    Spacer(Modifier.height(12.dp))
                    Text(
                        text = "Отмена",
                        color = KPTheme.textSecondary,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier
                            .clip(RoundedCornerShape(50))
                            .clickable(onClick = onDismiss)
                            .padding(horizontal = 16.dp, vertical = 8.dp)
                    )
                }
            }

            resolvedDirectURL != null -> {
                val directUrl = resolvedDirectURL
                NativeExoPlayerView(
                    url = directUrl,
                    title = request.media.title,
                    subtitle = subtitle,
                    sourceName = activeVideo?.sourceName ?: activeSourcePreference.title,
                    episodeKey = "${currentSeason}_$currentEpisode",
                    startTimeSeconds = currentSeconds,
                    seekCommand = seekCommand,
                    availableVoiceovers = currentEpisodeVoiceovers,
                    currentVoiceoverName = currentVoiceoverName,
                    hasNextEpisode = nextEpisodeTarget != null,
                    hasSkipIntro = shouldShowSkipIntroButton,
                    headers = directStreamHeaders,
                    qualityOptions = activeVideo?.qualityOptions ?: emptyMap(),
                    onSkipIntro = { skipIntroNow(banner = true) },
                    onPlaybackFailed = {
                        when {
                            directUrl == interceptedStreamURL -> {
                                failedInterceptedURLs = failedInterceptedURLs + directUrl
                                interceptedStreamURL = null
                                interceptedStreamHeaders = null
                                showBanner("Поток защищён сайтом, открываем веб-плеер")
                            }
                            preResolvedStream != null && preResolvedStreamKey == externalLinkKey && preResolvedStream?.url == directUrl -> {
                                failedPreResolvedURLs = failedPreResolvedURLs + directUrl
                                preResolvedStream = null
                                preResolvedStreamKey = null
                                resolvedLinkAttempt = externalLinkKey
                                showBanner("Поток защищён сайтом, открываем веб-плеер")
                            }
                            activeVideo != null && activeVideo.directStreamURL == directUrl -> {
                                // Сначала пробуем следующий готовый прямой поток (например, Turbo MP4 после Veoveo)
                                val nextDirectIdx = resolvedVideos.indices.firstOrNull {
                                    it > selectedVideoIndex && !resolvedVideos[it].directStreamURL.isNullOrEmpty()
                                }
                                if (nextDirectIdx != null) {
                                    selectedVideoIndex = nextDirectIdx
                                    showBanner("Переключили на резервный источник (${resolvedVideos[nextDirectIdx].sourceName})")
                                } else {
                                    val idx = resolvedVideos.indexOfFirst { it.id == activeVideo.id }
                                    if (idx >= 0) {
                                        resolvedVideos = resolvedVideos.toMutableList().apply {
                                            this[idx] = activeVideo.copy(directStreamURL = null)
                                        }
                                        showBanner("Поток не открылся, пробуем веб-плеер")
                                    }
                                }
                            }
                        }
                    },
                    onSwitchVoiceover = { switchVoiceover(it) },
                    onNextEpisode = { nextEpisodeTarget?.let { goToNextEpisode(it) } },
                    onDismiss = onDismiss,
                    onProgress = { cur, dur -> handleProgressUpdate(cur, dur) }
                )
            }

            activeCustomLink != null && !activeCustomLink.second -> {
                Column(modifier = Modifier.fillMaxSize()) {
                    CompactControlBar(
                        title = request.media.title,
                        subtitle = subtitle,
                        resolvedVideos = resolvedVideos,
                        selectedVideoIndex = selectedVideoIndex,
                        showSourcePicker = false,
                        showSourceMenu = showSourceMenu,
                        onToggleSourceMenu = { showSourceMenu = it },
                        onSelectVideoIndex = { selectedVideoIndex = it },
                        hasNextEpisode = nextEpisodeTarget != null,
                        onNextEpisode = { nextEpisodeTarget?.let { goToNextEpisode(it) } },
                        onOpenModeration = { showModerationSheet = true },
                        onDismiss = onDismiss
                    )
                    AdBlockWebPlayerView(
                        url = activeCustomLink.first,
                        season = currentSeason,
                        episode = currentEpisode,
                        enableStreamSniffer = true,
                        startTimeSeconds = currentSeconds,
                        seekCommand = seekCommand,
                        onDirectStreamFound = { streamUrl, headers ->
                            if (!failedInterceptedURLs.contains(streamUrl) && interceptedStreamURL == null) {
                                interceptedStreamHeaders = headers
                                interceptedStreamURL = streamUrl
                                showBanner("Поток найден — открываем наш плеер")
                            }
                        },
                        onProgress = { cur, dur -> handleProgressUpdate(cur, dur) },
                        modifier = Modifier.weight(1f).fillMaxWidth()
                    )
                }
            }

            activeVideo != null -> {
                Column(modifier = Modifier.fillMaxSize()) {
                    CompactControlBar(
                        title = request.media.title,
                        subtitle = subtitle,
                        resolvedVideos = resolvedVideos,
                        selectedVideoIndex = selectedVideoIndex,
                        showSourcePicker = resolvedVideos.size > 1 && activeCustomLink == null,
                        showSourceMenu = showSourceMenu,
                        onToggleSourceMenu = { showSourceMenu = it },
                        onSelectVideoIndex = { selectedVideoIndex = it },
                        hasNextEpisode = nextEpisodeTarget != null,
                        onNextEpisode = { nextEpisodeTarget?.let { goToNextEpisode(it) } },
                        onOpenModeration = { showModerationSheet = true },
                        onDismiss = onDismiss
                    )
                    AdBlockWebPlayerView(
                        url = activeVideo.embedURL,
                        season = currentSeason,
                        episode = currentEpisode,
                        enableStreamSniffer = isCustomOverrideSite,
                        startTimeSeconds = currentSeconds,
                        seekCommand = seekCommand,
                        onDirectStreamFound = { streamUrl, headers ->
                            if (!failedInterceptedURLs.contains(streamUrl) && interceptedStreamURL == null) {
                                interceptedStreamHeaders = headers
                                interceptedStreamURL = streamUrl
                                showBanner("Поток найден — открываем наш плеер")
                            }
                        },
                        onProgress = { cur, dur -> handleProgressUpdate(cur, dur) },
                        modifier = Modifier.weight(1f).fillMaxWidth()
                    )
                }
            }

            else -> {
                NotFoundPlaceholder(
                    diagnostic = resolveDiagnostic,
                    onDismiss = onDismiss,
                    onOpenModeration = { showModerationSheet = true }
                )
            }
        }

        // Плавающие оверлеи поверх плеера (баннер статуса, «Пропустить заставку», «Следующая серия»)
        AnimatedVisibility(
            visible = statusBannerText != null,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier
                .align(Alignment.TopCenter)
                .statusBarsPadding()
                .padding(top = 56.dp)
        ) {
            Text(
                text = statusBannerText.orEmpty(),
                color = Color.White,
                fontSize = 12.sp,
                fontWeight = FontWeight.Bold,
                modifier = Modifier
                    .kpGlass(RoundedCornerShape(50))
                    .padding(horizontal = 14.dp, vertical = 8.dp)
            )
        }

        // Кнопка модерации (флаг) — ниже верхней панели плеера, чтобы не перекрывать бейдж источника и PiP
        if (resolvedDirectURL != null) {
            var flagFocused by remember { mutableStateOf(false) }
            Box(
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .statusBarsPadding()
                    .padding(top = 68.dp, end = 20.dp)
                    .size(34.dp)
                    .kpGlass(CircleShape)
                    .then(if (flagFocused) Modifier.border(2.dp, KPTheme.accentOrangeLight, CircleShape) else Modifier)
                    .onFocusChanged { flagFocused = it.isFocused }
                    .clickable { showModerationSheet = true },
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    Icons.Filled.Flag,
                    contentDescription = "Исправить / Репорт",
                    tint = KPTheme.accentOrangeLight,
                    modifier = Modifier.size(16.dp)
                )
            }
        }

        Column(
            modifier = Modifier
                .align(Alignment.BottomEnd)
                .padding(end = 20.dp, bottom = 74.dp),
            horizontalAlignment = Alignment.End,
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            if (shouldShowSkipIntroButton) {
                FocusableOverlayButton(
                    onClick = { skipIntroNow() },
                    isAccent = false
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("Пропустить заставку", color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.Bold)
                        Spacer(Modifier.width(8.dp))
                        Icon(Icons.Filled.FastForward, contentDescription = null, tint = Color.White, modifier = Modifier.size(18.dp))
                    }
                }
            }

            if (shouldShowNextEpisodeOverlay && nextEpisodeTarget != null) {
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (autoNextCountdown != null) {
                        FocusableOverlayButton(
                            onClick = {
                                autoNextCancelled = true
                                autoNextCountdown = null
                            },
                            isAccent = false
                        ) {
                            Text("Отмена", color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.Bold)
                        }
                    }
                    FocusableOverlayButton(
                        onClick = { goToNextEpisode(nextEpisodeTarget) },
                        isAccent = true
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Icon(Icons.Filled.PlayArrow, contentDescription = null, tint = Color.White, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(6.dp))
                            val sec = autoNextCountdown
                            val label = if (sec != null) {
                                "Следующая (С${nextEpisodeTarget.first} Э${nextEpisodeTarget.second.id}) • $sec"
                            } else {
                                "Следующая серия (С${nextEpisodeTarget.first} Э${nextEpisodeTarget.second.id})"
                            }
                            Text(label, color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.Bold)
                        }
                    }
                }
            }
        }
    }

    if (showModerationSheet) {
        ReportAndFixSheet(
            media = request.media,
            season = currentSeason,
            episode = currentEpisode,
            voiceover = currentVoiceoverName,
            activeVideo = activeVideo,
            currentSourcePreference = activeSourcePreference,
            currentCustomURL = episodeRule?.customURLString,
            onChangeSource = { newSource ->
                val rule = KinoDatabase.getOrCreateRule(request.media.normalizedKey)
                KinoDatabase.saveRule(rule.copy(preferredSourceRaw = newSource.rawValue, updatedAt = System.currentTimeMillis()))
                resolveNonce = UUID.randomUUID().toString()
                showBanner("Источник: ${newSource.title}")
            },
            onBlockCurrentVideo = {
                val bad = activeVideo ?: return@ReportAndFixSheet
                val rule = KinoDatabase.getOrCreateRule(currentContentKey)
                KinoDatabase.saveRule(rule.withBlockedVideoId(bad.id))
                resolvedVideos = resolvedVideos.filterNot { it.id == bad.id }
                selectedVideoIndex = 0
                showBanner("Видео скрыто, переключили на следующее")
            },
            onSaveCustomURL = { rawUrl ->
                val rule = KinoDatabase.getOrCreateRule(currentContentKey)
                KinoDatabase.saveRule(rule.copy(customURLString = rawUrl, updatedAt = System.currentTimeMillis()))
                interceptedStreamURL = null
                interceptedStreamHeaders = null
                preResolvedStream = null
                preResolvedStreamKey = null
                failedPreResolvedURLs = emptySet()
                resolveNonce = UUID.randomUUID().toString()
                showBanner(if (rawUrl == null) "Ручная ссылка сброшена" else "Ссылка сохранена — открываем во встроенном плеере")
            },
            onDismiss = { showModerationSheet = false }
        )
    }
}

@Composable
private fun CompactControlBar(
    title: String,
    subtitle: String,
    resolvedVideos: List<ResolvedVideo>,
    selectedVideoIndex: Int,
    showSourcePicker: Boolean,
    showSourceMenu: Boolean,
    onToggleSourceMenu: (Boolean) -> Unit,
    onSelectVideoIndex: (Int) -> Unit,
    hasNextEpisode: Boolean,
    onNextEpisode: () -> Unit,
    onOpenModeration: () -> Unit,
    onDismiss: () -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(Color.Black)
            .statusBarsPadding()
            .padding(horizontal = 12.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        SmallGlassCircleButton(onClick = onDismiss) {
            Icon(Icons.Filled.Close, contentDescription = "Закрыть", tint = Color.White, modifier = Modifier.size(16.dp))
        }

        Column(modifier = Modifier.weight(1f)) {
            Text(title, color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(subtitle, color = KPTheme.textSecondary, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }

        SmallGlassCircleButton(onClick = onOpenModeration) {
            Icon(Icons.Filled.Flag, contentDescription = "Модерация", tint = KPTheme.accentOrangeLight, modifier = Modifier.size(15.dp))
        }

        if (showSourcePicker) {
            Box(
                modifier = Modifier
                    .kpGlass(RoundedCornerShape(50))
                    .clickable { onToggleSourceMenu(true) }
                    .padding(horizontal = 10.dp, vertical = 6.dp)
            ) {
                Text(
                    text = "${selectedVideoIndex + 1}/${resolvedVideos.size}",
                    color = Color.White,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Bold
                )
            }
        }

        if (hasNextEpisode) {
            SmallGlassCircleButton(onClick = onNextEpisode) {
                Icon(Icons.Filled.SkipNext, contentDescription = "Следующая серия", tint = Color.White, modifier = Modifier.size(16.dp))
            }
        }
        if (showSourceMenu) {
            TvOptionDialog(
                title = "ИСТОЧНИК",
                options = resolvedVideos.mapIndexed { idx, video ->
                    TvPickerOption(
                        label = "${video.sourceName}: ${video.title}",
                        subtitle = video.formattedDuration,
                        selected = idx == selectedVideoIndex
                    )
                },
                onDismiss = { onToggleSourceMenu(false) },
                onSelect = { idx ->
                    onSelectVideoIndex(idx)
                    onToggleSourceMenu(false)
                }
            )
        }
    }
}

@Composable
private fun SmallGlassCircleButton(onClick: () -> Unit, content: @Composable () -> Unit) {
    var focused by remember { mutableStateOf(false) }
    Box(
        modifier = Modifier
            .size(32.dp)
            .kpGlass(CircleShape)
            .then(if (focused) Modifier.border(2.dp, KPTheme.accentOrangeLight, CircleShape) else Modifier)
            .onFocusChanged { focused = it.isFocused }
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center
    ) {
        content()
    }
}

@Composable
private fun FocusableOverlayButton(
    onClick: () -> Unit,
    isAccent: Boolean,
    content: @Composable () -> Unit
) {
    var focused by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(50)
    val bgModifier = if (isAccent) {
        Modifier.background(KPTheme.orangeGradient, shape)
    } else {
        Modifier.kpGlass(shape)
    }
    Box(
        modifier = Modifier
            .then(bgModifier)
            .then(
                if (focused) Modifier.border(BorderStroke(2.dp, Color.White), shape) else Modifier
            )
            .onFocusChanged { focused = it.isFocused }
            .clickable(onClick = onClick)
            .padding(horizontal = 18.dp, vertical = 12.dp),
        contentAlignment = Alignment.Center
    ) {
        content()
    }
}

@Composable
private fun NotFoundPlaceholder(
    diagnostic: String = "",
    onDismiss: () -> Unit,
    onOpenModeration: () -> Unit
) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(horizontal = 36.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Icon(
            Icons.Filled.MovieFilter,
            contentDescription = null,
            tint = KPTheme.accentOrange,
            modifier = Modifier.size(46.dp)
        )
        Spacer(Modifier.height(14.dp))
        Text("Полное видео не найдено", color = Color.White, fontSize = 18.sp, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(6.dp))
        Text(
            "Попробуйте сменить озвучку, переключить площадку или вставить ссылку.",
            color = Color.White.copy(alpha = 0.75f),
            fontSize = 13.sp,
            textAlign = TextAlign.Center
        )
        if (diagnostic.isNotEmpty()) {
            Spacer(Modifier.height(8.dp))
            Text(
                diagnostic,
                color = Color.White.copy(alpha = 0.45f),
                fontSize = 11.sp,
                textAlign = TextAlign.Center,
                maxLines = 3,
                overflow = TextOverflow.Ellipsis
            )
        }
        Spacer(Modifier.height(18.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            FocusableOverlayButton(onClick = onDismiss, isAccent = false) {
                Text("Закрыть", color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.Bold)
            }
            FocusableOverlayButton(onClick = onOpenModeration, isAccent = true) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Filled.Flag, contentDescription = null, tint = Color.White, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("Исправить", color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.Bold)
                }
            }
        }
    }
}
