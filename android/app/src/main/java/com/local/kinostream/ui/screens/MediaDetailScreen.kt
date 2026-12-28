package com.local.kinostream.ui.screens

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.GraphicEq
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.UnfoldMore
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.local.kinostream.data.EpisodeOption
import com.local.kinostream.data.KinoDatabase
import com.local.kinostream.data.MediaSearchResult
import com.local.kinostream.data.PlaybackRequest
import com.local.kinostream.data.VoiceoverOption
import com.local.kinostream.data.VoiceoverStreamOption
import com.local.kinostream.services.RelatedTitles
import com.local.kinostream.services.SearchAggregator
import androidx.compose.foundation.BorderStroke
import androidx.compose.ui.BiasAlignment
import com.local.kinostream.ui.components.TvOptionDialog
import com.local.kinostream.ui.components.TvPickerOption
import com.local.kinostream.ui.components.rememberIsWideScreen
import com.local.kinostream.ui.theme.KPPosterImage
import com.local.kinostream.ui.theme.KPRatingBadge
import com.local.kinostream.ui.theme.KPTheme
import com.local.kinostream.ui.theme.kpGlass
import com.local.kinostream.ui.theme.kpGlassAccent
import com.local.kinostream.ui.theme.kpGlassCard
import com.local.kinostream.ui.theme.tvFocusableItem
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import kotlinx.coroutines.delay

@Composable
fun MediaDetailScreen(
    media: MediaSearchResult,
    onBack: () -> Unit,
    onStartPlayback: (PlaybackRequest) -> Unit,
    onOpenRelated: (MediaSearchResult) -> Unit = {}
) {
    val allHistory by KinoDatabase.history.collectAsState()
    var voiceovers by remember(media.normalizedKey) { mutableStateOf<List<VoiceoverOption>>(emptyList()) }
    var selectedVoiceover by remember(media.normalizedKey) { mutableStateOf<VoiceoverOption?>(null) }
    var selectedSeasonNumber by remember(media.normalizedKey) { mutableIntStateOf(1) }
    var showVoiceoverMenu by remember { mutableStateOf(false) }
    val playButtonFocusRequester = remember { FocusRequester() }
    var didInitialFocus by remember(media.normalizedKey) { mutableStateOf(false) }

    val mediaHistory = remember(allHistory, media.normalizedKey) {
        allHistory.filter { it.normalizedMediaKey == media.normalizedKey }
            .sortedByDescending { it.lastWatchedAt }
    }
    val latestHistory = mediaHistory.firstOrNull()
    val currentSeason = selectedVoiceover?.seasons?.firstOrNull { it.id == selectedSeasonNumber }
        ?: selectedVoiceover?.seasons?.firstOrNull()
    val relatedTitles = remember(media.normalizedKey) { RelatedTitles.relatedTo(media) }
    val activeSeasonId = currentSeason?.id ?: 1
    val episodeChunkSize = 50
    var epChunkIndex by remember(activeSeasonId, media.normalizedKey) {
        val lastEp = mediaHistory.firstOrNull { it.season == activeSeasonId }?.episode ?: 1
        mutableIntStateOf(((lastEp - 1).coerceAtLeast(0)) / episodeChunkSize)
    }

    BackHandler(onBack = onBack)

    LaunchedEffect(media.normalizedKey) {
        val list = SearchAggregator.fetchVoiceovers(media)
        voiceovers = list

        val lastVO = latestHistory?.voiceoverName
        val matchVO = if (lastVO != null) list.firstOrNull { it.name == lastVO } else null
        val chosenVO = matchVO ?: list.firstOrNull()
        selectedVoiceover = chosenVO

        val lastSeason = latestHistory?.season
        selectedSeasonNumber = if (lastSeason != null && chosenVO?.seasons?.any { it.id == lastSeason } == true) {
            lastSeason
        } else {
            chosenVO?.seasons?.firstOrNull()?.id ?: 1
        }

        // На Android TV сразу ставим фокус на кнопку «Смотреть», чтобы пульт сразу её активировал.
        if (!didInitialFocus) {
            delay(250)
            runCatching { playButtonFocusRequester.requestFocus() }
            didInitialFocus = true
        }
    }

    fun launchEpisode(season: Int, episode: EpisodeOption, resumeFrom: Double) {
        val vo = selectedVoiceover ?: return
        val allStreams = voiceovers.mapNotNull { option ->
            val s = option.seasons.firstOrNull { it.id == season } ?: option.seasons.firstOrNull()
            val ep = s?.episodes?.firstOrNull { it.id == episode.id } ?: s?.episodes?.firstOrNull()
            ep?.let { VoiceoverStreamOption(option.id, option.name, it.streamURL, it.isDirectStream) }
        }
        onStartPlayback(
            PlaybackRequest(
                media = media,
                providerName = "Автовыбор",
                voiceoverName = vo.name,
                season = season,
                episode = episode.id,
                episodeTitle = episode.title,
                streamURL = episode.streamURL,
                isDirectStream = episode.isDirectStream,
                startTimeSeconds = resumeFrom,
                availableVoiceovers = allStreams,
                allVoiceovers = voiceovers
            )
        )
    }

    fun startPrimaryPlayback() {
        val vo = selectedVoiceover ?: return
        if (media.isSeries && latestHistory != null && latestHistory.season == selectedSeasonNumber) {
            val seasonObj = vo.seasons.firstOrNull { it.id == latestHistory.season } ?: vo.seasons.firstOrNull()
            val episodeObj = seasonObj?.episodes?.firstOrNull { it.id == latestHistory.episode }
                ?: seasonObj?.episodes?.firstOrNull()
            if (seasonObj != null && episodeObj != null) {
                launchEpisode(seasonObj.id, episodeObj, latestHistory.lastPositionSeconds)
                return
            }
        }
        val targetSeason = if (media.isSeries) selectedSeasonNumber else (vo.seasons.firstOrNull()?.id ?: 1)
        val seasonObj = vo.seasons.firstOrNull { it.id == targetSeason } ?: vo.seasons.firstOrNull()
        val episodeObj = seasonObj?.episodes?.firstOrNull()
        val resumeSec = if (media.isSeries) 0.0 else (latestHistory?.lastPositionSeconds ?: 0.0)
        if (seasonObj != null && episodeObj != null) {
            launchEpisode(seasonObj.id, episodeObj, resumeSec)
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(KPTheme.background)
    ) {
        LazyColumn(
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(bottom = 36.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp)
        ) {
            // 1. Шапка с постером и названием
            item(key = "header") {
                val isWide = rememberIsWideScreen()
                if (isWide) {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(290.dp)
                    ) {
                        KPPosterImage(
                            url = media.backdropURL ?: media.posterURL,
                            cornerRadius = 0.dp,
                            alignment = BiasAlignment(0f, -0.3f),
                            blurRadius = 22.dp,
                            modifier = Modifier.fillMaxSize()
                        )
                        Box(
                            modifier = Modifier
                                .fillMaxSize()
                                .background(KPTheme.background.copy(alpha = 0.65f))
                        )
                        Box(
                            modifier = Modifier
                                .fillMaxSize()
                                .background(
                                    Brush.verticalGradient(
                                        colors = listOf(
                                            Color.Transparent,
                                            KPTheme.background.copy(alpha = 0.6f),
                                            KPTheme.background
                                        )
                                    )
                                )
                        )

                        Row(
                            modifier = Modifier
                                .fillMaxSize()
                                .statusBarsPadding()
                                .padding(start = 72.dp, end = 24.dp, top = 16.dp, bottom = 16.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(20.dp)
                        ) {
                            KPPosterImage(
                                url = media.posterURL ?: media.backdropURL,
                                cornerRadius = 12.dp,
                                modifier = Modifier
                                    .width(136.dp)
                                    .height(204.dp)
                                    .border(BorderStroke(1.dp, Color.White.copy(alpha = 0.16f)), RoundedCornerShape(12.dp))
                            )
                            Column(
                                modifier = Modifier.weight(1f),
                                verticalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Text(
                                    text = media.title,
                                    fontSize = 26.sp,
                                    fontWeight = FontWeight.ExtraBold,
                                    color = Color.White,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis
                                )
                                Row(
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    KPRatingBadge(rating = media.rating, isLarge = true)
                                    Text(
                                        text = "${media.originalTitle} • ${media.year}",
                                        fontSize = 13.sp,
                                        fontWeight = FontWeight.Medium,
                                        color = Color.White.copy(alpha = 0.85f),
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                                Text(
                                    text = media.genre,
                                    fontSize = 12.sp,
                                    color = KPTheme.textSecondary
                                )
                            }
                        }
                    }
                } else {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(360.dp)
                    ) {
                        KPPosterImage(
                            url = media.backdropURL ?: media.posterURL,
                            cornerRadius = 0.dp,
                            alignment = BiasAlignment(0f, -0.55f),
                            modifier = Modifier.fillMaxSize()
                        )
                        Box(
                            modifier = Modifier
                                .fillMaxSize()
                                .background(
                                    Brush.verticalGradient(
                                        colors = listOf(
                                            Color.Transparent,
                                            KPTheme.background.copy(alpha = 0.7f),
                                            KPTheme.background
                                        )
                                    )
                                )
                        )

                        Column(
                            modifier = Modifier
                                .align(Alignment.BottomCenter)
                                .fillMaxWidth()
                                .padding(horizontal = 20.dp, vertical = 10.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Text(
                                text = media.title,
                                fontSize = 26.sp,
                                fontWeight = FontWeight.ExtraBold,
                                color = Color.White,
                                textAlign = TextAlign.Center
                            )
                            Row(
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                KPRatingBadge(rating = media.rating, isLarge = true)
                                Text(
                                    text = "${media.originalTitle} • ${media.year}",
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Medium,
                                    color = Color.White.copy(alpha = 0.8f),
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            Text(
                                text = media.genre,
                                fontSize = 12.sp,
                                color = KPTheme.textSecondary
                            )
                        }
                    }
                }
            }

            // 2. Главная кнопка запуска
            item(key = "play_button") {
                val label = when {
                    latestHistory != null && (!media.isSeries || latestHistory.season == selectedSeasonNumber) && media.isSeries ->
                        "Продолжить С${latestHistory.season} Э${latestHistory.episode} (${latestHistory.formattedTimecode})"
                    latestHistory != null && !media.isSeries ->
                        "Продолжить с ${latestHistory.formattedTimecode}"
                    media.isSeries -> "Смотреть $selectedSeasonNumber сезон 1 серию"
                    else -> "Смотреть фильм"
                }

                var focused by remember { mutableStateOf(false) }
                val shape = RoundedCornerShape(50)
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp)
                        .height(52.dp)
                        .clip(shape)
                        .background(KPTheme.orangeGradient, shape)
                        .border(
                            BorderStroke(
                                width = if (focused) 2.5.dp else 1.dp,
                                color = if (focused) Color.White else Color.White.copy(alpha = 0.24f)
                            ),
                            shape
                        )
                        .onFocusChanged { focused = it.isFocused }
                        .focusRequester(playButtonFocusRequester)
                        .clickable(enabled = selectedVoiceover != null) { startPrimaryPlayback() },
                    horizontalArrangement = Arrangement.Center,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(Icons.Filled.PlayArrow, contentDescription = null, tint = Color.White)
                    Spacer(Modifier.width(8.dp))
                    Text(label, fontSize = 15.sp, fontWeight = FontWeight.Bold, color = Color.White)
                }
            }

            // 3. Описание
            item(key = "description") {
                Text(
                    text = media.description,
                    fontSize = 14.sp,
                    color = Color.White.copy(alpha = 0.85f),
                    lineHeight = 20.sp,
                    modifier = Modifier.padding(horizontal = 16.dp)
                )
            }

            // 4. Выбор озвучки
            if (voiceovers.isNotEmpty()) {
                item(key = "voiceover") {
                    Column(
                        modifier = Modifier.padding(horizontal = 16.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Text(
                            text = "ОЗВУЧКА",
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                            color = KPTheme.textSecondary
                        )
                        Box {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .tvFocusableItem(RoundedCornerShape(12.dp), scaleOnFocus = 1.01f) {
                                        showVoiceoverMenu = true
                                    }
                                    .kpGlassCard(RoundedCornerShape(12.dp))
                                    .padding(14.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Icon(Icons.Filled.GraphicEq, contentDescription = null, tint = KPTheme.accentOrange)
                                Spacer(Modifier.width(10.dp))
                                Text(
                                    text = selectedVoiceover?.name ?: "Выберите озвучку",
                                    fontSize = 14.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = Color.White,
                                    modifier = Modifier.weight(1f)
                                )
                                Icon(
                                    Icons.Filled.UnfoldMore,
                                    contentDescription = null,
                                    tint = KPTheme.textSecondary,
                                    modifier = Modifier.size(18.dp)
                                )
                            }
                        }
                    }
                }
            }

            // 5. Чипы сезонов и список серий (отдельными рядами для удобного управления пультом TV)
            if (media.isSeries && selectedVoiceover != null) {
                val allSeasons = selectedVoiceover?.seasons.orEmpty().distinctBy { it.id }
                item(key = "seasons") {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(
                            text = if (allSeasons.size > 1) "СЕЗОНЫ (${allSeasons.size})" else "СЕРИИ",
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                            color = KPTheme.textSecondary,
                            modifier = Modifier.padding(horizontal = 16.dp)
                        )
                        if (allSeasons.size > 1) {
                            LazyRow(
                                contentPadding = PaddingValues(horizontal = 16.dp),
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                items(allSeasons, key = { "season_${it.id}" }) { season ->
                                    val isSelected = season.id == selectedSeasonNumber
                                    val shape = RoundedCornerShape(50)
                                    var focused by remember { mutableStateOf(false) }
                                    val bgModifier = when {
                                        isSelected -> Modifier.kpGlassAccent(shape)
                                        else -> Modifier.kpGlass(shape)
                                    }
                                    Box(
                                        modifier = Modifier
                                            .clip(shape)
                                            .then(bgModifier)
                                            .then(if (focused) Modifier.border(2.5.dp, Color.White, shape) else Modifier)
                                            .onFocusChanged { focused = it.isFocused }
                                            .clickable { selectedSeasonNumber = season.id }
                                            .padding(horizontal = 18.dp, vertical = 10.dp)
                                    ) {
                                        Text(
                                            text = "Сезон ${season.id} (${season.episodes.size})",
                                            fontSize = 14.sp,
                                            fontWeight = FontWeight.Bold,
                                            color = Color.White
                                        )
                                    }
                                }
                            }
                        }
                    }
                }

                val episodes = currentSeason?.episodes.orEmpty().distinctBy { it.id }
                val chunkCount = (episodes.size + episodeChunkSize - 1) / episodeChunkSize
                val visibleEpisodes = if (chunkCount > 1) {
                    val safeIdx = epChunkIndex.coerceIn(0, chunkCount - 1)
                    episodes.drop(safeIdx * episodeChunkSize).take(episodeChunkSize)
                } else {
                    episodes
                }

                if (chunkCount > 1) {
                    item(key = "ep_ranges_$activeSeasonId") {
                        LazyRow(
                            contentPadding = PaddingValues(horizontal = 16.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            items((0 until chunkCount).toList(), key = { "range_${activeSeasonId}_$it" }) { idx ->
                                val from = episodes[idx * episodeChunkSize].id
                                val to = episodes[minOf(episodes.size - 1, (idx + 1) * episodeChunkSize - 1)].id
                                val selected = idx == epChunkIndex.coerceIn(0, chunkCount - 1)
                                var focused by remember { mutableStateOf(false) }
                                val shape = RoundedCornerShape(50)
                                Box(
                                    modifier = Modifier
                                        .clip(shape)
                                        .then(if (selected) Modifier.kpGlassAccent(shape) else Modifier.kpGlass(shape))
                                        .then(if (focused) Modifier.border(2.dp, Color.White, shape) else Modifier)
                                        .onFocusChanged { focused = it.isFocused }
                                        .clickable { epChunkIndex = idx }
                                        .padding(horizontal = 14.dp, vertical = 8.dp)
                                ) {
                                    Text(
                                        text = "$from–$to",
                                        fontSize = 13.sp,
                                        fontWeight = FontWeight.Bold,
                                        color = Color.White
                                    )
                                }
                            }
                        }
                    }
                }

                items(visibleEpisodes, key = { "${activeSeasonId}_${it.id}" }) { ep ->
                    val key = "${media.normalizedKey}_s${activeSeasonId}_e${ep.id}"
                    val saved = mediaHistory.firstOrNull { it.contentKey == key }

                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 16.dp)
                            .tvFocusableItem(RoundedCornerShape(12.dp), scaleOnFocus = 1.01f) {
                                launchEpisode(activeSeasonId, ep, saved?.lastPositionSeconds ?: 0.0)
                            }
                            .kpGlassCard(RoundedCornerShape(12.dp))
                            .padding(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        Box(
                            modifier = Modifier
                                .width(118.dp)
                                .height(68.dp)
                        ) {
                            KPPosterImage(
                                url = ep.previewURL ?: media.backdropURL ?: media.posterURL,
                                cornerRadius = 8.dp,
                                modifier = Modifier.fillMaxSize()
                            )
                            Box(
                                modifier = Modifier
                                    .fillMaxSize()
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(Color.Black.copy(alpha = 0.25f))
                            )
                            Box(
                                modifier = Modifier
                                    .align(Alignment.Center)
                                    .size(30.dp)
                                    .kpGlass(CircleShape),
                                contentAlignment = Alignment.Center
                            ) {
                                Icon(
                                    Icons.Filled.PlayArrow,
                                    contentDescription = null,
                                    tint = Color.White,
                                    modifier = Modifier.size(16.dp)
                                )
                            }
                            if (saved != null && saved.progress > 0f) {
                                Box(
                                    modifier = Modifier
                                        .align(Alignment.BottomStart)
                                        .fillMaxWidth()
                                        .height(3.dp)
                                        .background(Color.White.copy(alpha = 0.25f))
                                ) {
                                    Box(
                                        modifier = Modifier
                                            .fillMaxWidth(saved.progress)
                                            .height(3.dp)
                                            .background(KPTheme.accentOrange)
                                    )
                                }
                            }
                        }

                        Column(
                            modifier = Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(5.dp)
                        ) {
                            Text(
                                text = "${ep.id}. ${ep.title}",
                                fontSize = 14.sp,
                                fontWeight = FontWeight.Bold,
                                color = Color.White,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis
                            )
                            Text(
                                text = if (saved != null) "Остановились на ${saved.formattedTimecode}" else "${ep.durationMinutes} мин",
                                fontSize = 12.sp,
                                color = if (saved != null) KPTheme.accentOrangeLight else KPTheme.textSecondary
                            )
                        }
                    }
                }
            }

            if (relatedTitles.isNotEmpty()) {
                item(key = "related") {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(top = 4.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Text(
                            text = "Связанные тайтлы",
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Bold,
                            color = KPTheme.textSecondary,
                            modifier = Modifier.padding(horizontal = 16.dp)
                        )
                        LazyRow(
                            contentPadding = PaddingValues(horizontal = 16.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            items(relatedTitles, key = { it.normalizedKey }) { related ->
                                RelatedTitleChip(related) { onOpenRelated(related) }
                            }
                        }
                    }
                }
            }
        }

        // Кнопка «Назад» поверх шапки
        var backFocused by remember { mutableStateOf(false) }
        Box(
            modifier = Modifier
                .align(Alignment.TopStart)
                .statusBarsPadding()
                .padding(16.dp)
                .size(40.dp)
                .kpGlass(CircleShape)
                .then(if (backFocused) Modifier.border(2.dp, KPTheme.accentOrangeLight, CircleShape) else Modifier)
                .onFocusChanged { backFocused = it.isFocused }
                .clickable(onClick = onBack),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                imageVector = Icons.AutoMirrored.Filled.ArrowBack,
                contentDescription = "Назад",
                tint = Color.White
            )
        }

        // Выбор озвучки — полноценный список под управлением пульта (стрелки вверх/вниз, ОК, Назад)
        if (showVoiceoverMenu) {
            TvOptionDialog(
                title = "ОЗВУЧКА",
                options = voiceovers.map { vo ->
                    TvPickerOption(
                        label = vo.name,
                        subtitle = if (vo.seasons.size > 1) "${vo.seasons.size} сезона" else null,
                        selected = vo.id == selectedVoiceover?.id
                    )
                },
                onDismiss = { showVoiceoverMenu = false },
                onSelect = { idx ->
                    val vo = voiceovers.getOrNull(idx)
                    showVoiceoverMenu = false
                    if (vo != null) {
                        selectedVoiceover = vo
                        selectedSeasonNumber = vo.seasons.firstOrNull()?.id ?: 1
                    }
                }
            )
        }
    }
}

@Composable
private fun RelatedTitleChip(item: MediaSearchResult, onClick: () -> Unit) {
    val shape = RoundedCornerShape(50)
    var focused by remember { mutableStateOf(false) }
    Box(
        modifier = Modifier
            .clip(shape)
            .kpGlass(shape)
            .then(if (focused) Modifier.border(2.dp, KPTheme.accentOrangeLight, shape) else Modifier)
            .onFocusChanged { focused = it.isFocused }
            .clickable(onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 8.dp)
    ) {
        Text(
            text = if (item.year.isBlank() || item.year == "—") item.title else "${item.title} · ${item.year}",
            fontSize = 14.sp,
            fontWeight = FontWeight.SemiBold,
            color = KPTheme.accentOrangeLight,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
    }
}
