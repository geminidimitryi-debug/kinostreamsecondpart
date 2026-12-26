package com.local.kinostream.ui.player

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.net.Uri
import android.view.KeyEvent
import android.view.ViewGroup
import androidx.annotation.OptIn
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.focusable
import androidx.compose.foundation.interaction.MutableInteractionSource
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
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.FastForward
import androidx.compose.material.icons.filled.Forward10
import androidx.compose.material.icons.filled.GraphicEq
import androidx.compose.material.icons.filled.HighQuality
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PictureInPictureAlt
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Replay10
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.nativeKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import com.local.kinostream.MainActivity
import com.local.kinostream.data.HttpClientProvider
import com.local.kinostream.data.PlayerSettings
import com.local.kinostream.data.SeekCommand
import com.local.kinostream.data.VoiceoverStreamOption
import com.local.kinostream.ui.components.TvOptionDialog
import com.local.kinostream.ui.components.TvPickerOption
import com.local.kinostream.ui.theme.KPTheme
import com.local.kinostream.ui.theme.kpGlass
import kotlinx.coroutines.delay

private data class HlsQualityOption(
    val label: String,
    val height: Int,
    val groupIndex: Int,
    val trackIndex: Int
)

@OptIn(UnstableApi::class)
@Composable
fun NativeExoPlayerView(
    url: String,
    title: String,
    subtitle: String,
    sourceName: String = "Онлайн HLS",
    episodeKey: String,
    startTimeSeconds: Double,
    seekCommand: SeekCommand?,
    availableVoiceovers: List<VoiceoverStreamOption>,
    currentVoiceoverName: String,
    hasNextEpisode: Boolean,
    hasSkipIntro: Boolean = false,
    headers: Map<String, String>?,
    qualityOptions: Map<String, String> = emptyMap(),
    onSkipIntro: () -> Unit = {},
    onPlaybackFailed: () -> Unit,
    onSwitchVoiceover: (VoiceoverStreamOption) -> Unit,
    onNextEpisode: () -> Unit,
    onDismiss: () -> Unit,
    onProgress: (Double, Double) -> Unit
) {
    val context = LocalContext.current
    val activity = remember(context) { context.findActivity() }
    val mainActivity = activity as? MainActivity
    val isInPipMode = mainActivity?.isInPipMode == true

    var showControls by remember { mutableStateOf(true) }
    var isPlaying by remember { mutableStateOf(false) }
    var isBuffering by remember { mutableStateOf(true) }
    var currentTime by remember { mutableDoubleStateOf(startTimeSeconds) }
    var duration by remember { mutableDoubleStateOf(0.0) }
    var bufferedFraction by remember { mutableFloatStateOf(0f) }
    var playbackRate by remember { mutableFloatStateOf(1.0f) }
    var isDraggingSlider by remember { mutableStateOf(false) }
    var sliderValue by remember { mutableFloatStateOf(startTimeSeconds.toFloat()) }
    var lastSeekId by remember { mutableStateOf<String?>(null) }
    var showVoiceoverMenu by remember { mutableStateOf(false) }
    var showSpeedMenu by remember { mutableStateOf(false) }
    var showQualityMenu by remember { mutableStateOf(false) }
    var controlsHideNonce by remember { mutableIntStateOf(0) }
    var rootHasFocus by remember { mutableStateOf(false) }
    // Гасит парный KeyUp после того, как центр пульта был обработан на корне:
    // иначе KeyUp «проваливается» в clickable сфокусированной кнопки и мгновенно нажимает её.
    var suppressCenterKeyUp by remember { mutableStateOf(false) }
    val anyMenuOpen = showVoiceoverMenu || showQualityMenu || showSpeedMenu

    // Выбор качества: либо отдельные URL (AniLibria / Kodik), либо дорожки HLS (DefaultTrackSelector)
    var activeUrl by remember(url, episodeKey) {
        val pref = PlayerSettings.preferredVideoQuality
        val initial = if (qualityOptions.size > 1 && pref != "auto") {
            val targetH = pref.toIntOrNull() ?: 0
            qualityOptions.entries.minByOrNull { e ->
                val h = e.key.filter { it.isDigit() }.toIntOrNull() ?: 0
                kotlin.math.abs(h - targetH)
            }?.value ?: url
        } else {
            url
        }
        mutableStateOf(initial)
    }
    var pendingQualityResumeMs by remember { mutableStateOf<Long?>(null) }
    var hlsQualities by remember { mutableStateOf<List<HlsQualityOption>>(emptyList()) }
    var selectedQualityLabel by remember(url, episodeKey) {
        val pref = PlayerSettings.preferredVideoQuality
        val label = if (qualityOptions.size > 1 && pref != "auto") {
            val targetH = pref.toIntOrNull() ?: 0
            qualityOptions.keys.minByOrNull { k ->
                kotlin.math.abs((k.filter { it.isDigit() }.toIntOrNull() ?: 0) - targetH)
            } ?: "Авто"
        } else if (qualityOptions.isNotEmpty() && pref == "auto") {
            qualityOptions.keys.firstOrNull() ?: "Авто"
        } else {
            "Авто"
        }
        mutableStateOf(label)
    }

    val latestOnProgress by rememberUpdatedState(onProgress)
    val latestOnPlaybackFailed by rememberUpdatedState(onPlaybackFailed)

    val speeds = remember { listOf(0.75f, 1.0f, 1.25f, 1.5f, 2.0f) }
    val playPauseFocusRequester = remember { FocusRequester() }
    val rootFocusRequester = remember { FocusRequester() }

    val sanitizedHeaders = remember(headers) {
        val clean = linkedMapOf<String, String>()
        headers?.forEach { (rawK, rawV) ->
            val k = rawK.trim()
            val v = rawV.filter { ch -> ch.code in 0x20..0x7E }.trim()
            if (k.isNotEmpty() && k.all { it.code in 0x21..0x7E && it != ':' } && v.isNotEmpty()) {
                clean[k] = v
            }
        }
        clean.toMap()
    }
    val headersKey = remember(sanitizedHeaders) {
        sanitizedHeaders.entries.sortedBy { it.key }.joinToString("|") { "${it.key}=${it.value}" }
    }

    val okHttpFactory = remember(headersKey) {
        val ua = sanitizedHeaders["User-Agent"] ?: HttpClientProvider.MOBILE_USER_AGENT
        val factory = OkHttpDataSource.Factory(HttpClientProvider.client)
            .setUserAgent(ua)
        if (sanitizedHeaders.isNotEmpty()) {
            factory.setDefaultRequestProperties(sanitizedHeaders)
        }
        factory
    }

    val trackSelector = remember(context) {
        DefaultTrackSelector(context).apply {
            parameters = buildUponParameters()
                .setPreferredAudioLanguages("ru", "rus")
                .setAllowVideoMixedMimeTypeAdaptiveness(true)
                .setAllowVideoNonSeamlessAdaptiveness(true)
                .build()
        }
    }

    val exoPlayer = remember(okHttpFactory, trackSelector) {
        val audioAttrs = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
            .build()
        ExoPlayer.Builder(context)
            .setTrackSelector(trackSelector)
            .setMediaSourceFactory(DefaultMediaSourceFactory(okHttpFactory))
            .setAudioAttributes(audioAttrs, true)
            .build()
            .apply {
                volume = 1f
            }
    }

    var didPickRussianAudio by remember(url, episodeKey) { mutableStateOf(false) }

    fun applyPreferredAudioTrack(groups: Tracks) {
        if (didPickRussianAudio) return
        data class AudCand(val groupIndex: Int, val trackIndex: Int, val score: Int)
        val cands = mutableListOf<AudCand>()
        for ((gIdx, group) in groups.groups.withIndex()) {
            if (group.type != C.TRACK_TYPE_AUDIO) continue
            for (tIdx in 0 until group.length) {
                if (!group.isTrackSupported(tIdx)) continue
                val fmt = group.getTrackFormat(tIdx)
                val label = (fmt.label.orEmpty() + " " + fmt.language.orEmpty()).lowercase()
                val codec = fmt.sampleMimeType.orEmpty().lowercase()
                var score = 0
                val isRu = fmt.language?.lowercase()?.startsWith("ru") == true ||
                    label.contains("(rus)") || label.contains("(ru)") ||
                    Regex("[а-яё]").containsMatchIn(label)
                if (label.contains("ukr") || label.contains("укр") || fmt.language?.lowercase()?.startsWith("uk") == true) score -= 300
                if (label.contains("(eng)") || label.contains("(de)") || label.contains("(fr)") ||
                    label.contains("(es)") || label.contains("(pt)") || label.contains("(it)") ||
                    label.contains("(jp)") || label.contains("(ja)") || label.contains("оригинал")) score -= 250
                if (isRu) score += 200
                if (label.contains("дубляж") || label.contains("дублир")) score += 60
                else if (label.contains("многогол") || label.contains("lostfilm") || label.contains("tvshows") ||
                    label.contains("jaskier") || label.contains("кубик") || label.contains("hdrezka")) score += 40
                if (label.contains("ac3") || label.contains("eac3") || codec.contains("ac3") || codec.contains("eac3")) score -= 80
                cands.add(AudCand(gIdx, tIdx, score))
            }
        }
        val best = cands.maxByOrNull { it.score }
        if (best != null && best.score > 0) {
            val tg = groups.groups.getOrNull(best.groupIndex)?.mediaTrackGroup
            if (tg != null) {
                trackSelector.parameters = trackSelector.buildUponParameters()
                    .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
                    .addOverride(TrackSelectionOverride(tg, listOf(best.trackIndex)))
                    .build()
                didPickRussianAudio = true
            }
        }
    }

    fun applyHlsQualityPreference(groups: Tracks) {
        if (qualityOptions.size > 1) return
        val pref = PlayerSettings.preferredVideoQuality
        val found = mutableListOf<HlsQualityOption>()
        var currentActiveHeight = 0
        for ((gIdx, group) in groups.groups.withIndex()) {
            if (group.type != C.TRACK_TYPE_VIDEO) continue
            for (tIdx in 0 until group.length) {
                if (!group.isTrackSupported(tIdx)) continue
                val fmt = group.getTrackFormat(tIdx)
                val h = fmt.height
                if (h > 0) {
                    found.add(HlsQualityOption("${h}p", h, gIdx, tIdx))
                    if (group.isTrackSelected(tIdx)) currentActiveHeight = h
                }
            }
        }
        val unique = found
            .sortedByDescending { it.height }
            .distinctBy { it.height }
        hlsQualities = unique

        if (unique.size > 1 && pref != "auto") {
            val targetH = pref.toIntOrNull() ?: 0
            val match = unique.minByOrNull { kotlin.math.abs(it.height - targetH) }
            if (match != null && selectedQualityLabel != match.label) {
                val trackGroup = groups.groups[match.groupIndex].mediaTrackGroup
                trackSelector.parameters = trackSelector.buildUponParameters()
                    .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
                    .addOverride(TrackSelectionOverride(trackGroup, listOf(match.trackIndex)))
                    .build()
                selectedQualityLabel = match.label
            }
        } else if (pref == "auto" && currentActiveHeight > 0 && selectedQualityLabel.startsWith("Авто")) {
            selectedQualityLabel = "Авто"
        }
    }

    // Иммерсивный полноэкранный режим на телефоне
    DisposableEffect(activity) {
        val window = activity?.window
        if (window != null) {
            val controller = WindowCompat.getInsetsController(window, window.decorView)
            controller.systemBarsBehavior =
                WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            controller.hide(WindowInsetsCompat.Type.systemBars())
        }
        if (mainActivity != null) {
            mainActivity.canAutoEnterPip = true
        }
        onDispose {
            if (window != null) {
                val controller = WindowCompat.getInsetsController(window, window.decorView)
                controller.show(WindowInsetsCompat.Type.systemBars())
            }
            if (mainActivity != null) {
                mainActivity.canAutoEnterPip = false
            }
        }
    }

    DisposableEffect(exoPlayer) {
        val listener = object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                isBuffering = playbackState == Player.STATE_BUFFERING
                if (playbackState == Player.STATE_READY) {
                    val durMs = exoPlayer.duration
                    if (durMs > 0) {
                        duration = durMs / 1000.0
                    }
                    pendingQualityResumeMs?.let { resumeMs ->
                        pendingQualityResumeMs = null
                        if (resumeMs > 0) exoPlayer.seekTo(resumeMs)
                    }
                }
            }

            override fun onTracksChanged(tracks: Tracks) {
                applyPreferredAudioTrack(tracks)
                applyHlsQualityPreference(tracks)
            }

            override fun onIsPlayingChanged(playing: Boolean) {
                isPlaying = playing
                if (playing) isBuffering = false
            }

            override fun onPlayerError(error: PlaybackException) {
                isBuffering = false
                latestOnPlaybackFailed()
            }
        }
        exoPlayer.addListener(listener)
        onDispose {
            exoPlayer.removeListener(listener)
            exoPlayer.release()
        }
    }

    // Загрузка медиа при смене URL, серии или качества
    LaunchedEffect(activeUrl, episodeKey, okHttpFactory) {
        isBuffering = true
        val resumeMs = pendingQualityResumeMs
        runCatching {
            val uri = Uri.parse(activeUrl)
            val low = activeUrl.lowercase()
            val itemBuilder = MediaItem.Builder().setUri(uri)
            when {
                low.contains(".m3u8") || low.contains("m3u8") || low.contains("/hls/") ->
                    itemBuilder.setMimeType(MimeTypes.APPLICATION_M3U8)
                low.substringBefore('?').endsWith(".mp4") ->
                    itemBuilder.setMimeType(MimeTypes.VIDEO_MP4)
            }
            exoPlayer.setMediaItem(itemBuilder.build())
            exoPlayer.prepare()
            if (resumeMs != null && resumeMs > 0L) {
                exoPlayer.seekTo(resumeMs)
            } else if (startTimeSeconds.isFinite() && startTimeSeconds > 3.0) {
                exoPlayer.seekTo((startTimeSeconds * 1000.0).toLong())
            }
            exoPlayer.setPlaybackSpeed(playbackRate)
            exoPlayer.playWhenReady = true
        }.onFailure {
            isBuffering = false
            latestOnPlaybackFailed()
        }
        controlsHideNonce++
    }

    // Периодический опрос времени, буфера и отчёт о прогрессе
    LaunchedEffect(exoPlayer) {
        while (true) {
            val durMs = exoPlayer.duration
            if (durMs > 0) {
                duration = durMs / 1000.0
                bufferedFraction = (exoPlayer.bufferedPosition.toFloat() / durMs.toFloat()).coerceIn(0f, 1f)
            }
            val posSec = (exoPlayer.currentPosition / 1000.0).coerceAtLeast(0.0)
            currentTime = posSec
            if (!isDraggingSlider) {
                sliderValue = posSec.toFloat()
            }
            if (exoPlayer.isPlaying && duration > 0.0) {
                latestOnProgress(posSec, duration)
            }
            delay(800)
        }
    }

    // Обработка внешних команд перемотки
    LaunchedEffect(seekCommand) {
        if (seekCommand != null && seekCommand.id != lastSeekId) {
            lastSeekId = seekCommand.id
            val clamped = seekCommand.seconds.coerceAtLeast(0.0)
            exoPlayer.seekTo((clamped * 1000.0).toLong())
            currentTime = clamped
            sliderValue = clamped.toFloat()
        }
    }

    // Автоскрытие контролов через 4 сек
    LaunchedEffect(showControls, isPlaying, isDraggingSlider, controlsHideNonce, showVoiceoverMenu, showSpeedMenu, showQualityMenu) {
        if (showControls && isPlaying && !isDraggingSlider && !showVoiceoverMenu && !showSpeedMenu && !showQualityMenu) {
            delay(4000)
            showControls = false
        }
    }

    LaunchedEffect(showControls) {
        delay(60)
        if (showControls) {
            runCatching { playPauseFocusRequester.requestFocus() }
        } else {
            runCatching { rootFocusRequester.requestFocus() }
        }
    }

    // После закрытия любого меню возвращаем фокус на кнопку паузы/воспроизведения,
    // чтобы пульт продолжал управлять плеером без лишнего нажатия.
    LaunchedEffect(showVoiceoverMenu, showQualityMenu, showSpeedMenu) {
        if (!anyMenuOpen && showControls) {
            delay(90)
            runCatching { playPauseFocusRequester.requestFocus() }
        }
    }

    fun seekBy(deltaSec: Double) {
        val target = (currentTime + deltaSec).coerceIn(0.0, if (duration > 0) duration else currentTime + deltaSec)
        exoPlayer.seekTo((target * 1000.0).toLong())
        currentTime = target
        sliderValue = target.toFloat()
        controlsHideNonce++
    }

    fun togglePlayPause() {
        if (exoPlayer.isPlaying) exoPlayer.pause() else exoPlayer.play()
        controlsHideNonce++
    }

    val hasQualityPicker = qualityOptions.size > 1 || hlsQualities.size > 1

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black)
            .focusRequester(rootFocusRequester)
            .focusable()
            .onFocusChanged { rootHasFocus = it.isFocused }
            .onPreviewKeyEvent { keyEvent ->
                val nativeKey = keyEvent.nativeKeyEvent.keyCode
                val isCenter = nativeKey == KeyEvent.KEYCODE_DPAD_CENTER ||
                    nativeKey == KeyEvent.KEYCODE_ENTER ||
                    nativeKey == KeyEvent.KEYCODE_NUMPAD_ENTER

                // Центральная кнопка пульта — самое важное место.
                if (isCenter) {
                    when (keyEvent.type) {
                        KeyEventType.KeyDown -> {
                            // Автоповтор удержания игнорируем, иначе пауза «мигает».
                            if (keyEvent.nativeKeyEvent.repeatCount > 0) return@onPreviewKeyEvent true
                            if (!showControls) {
                                showControls = true
                                controlsHideNonce++
                                suppressCenterKeyUp = true
                                true
                            } else if (rootHasFocus) {
                                // Контролы видны, но фокус всё ещё на корне (не на кнопке) — сами переключаем паузу.
                                togglePlayPause()
                                suppressCenterKeyUp = true
                                true
                            } else {
                                // Фокус на кнопке — пусть clickable сам обработает нажатие.
                                false
                            }
                        }
                        KeyEventType.KeyUp -> {
                            if (suppressCenterKeyUp) {
                                suppressCenterKeyUp = false
                                true
                            } else {
                                false
                            }
                        }
                        else -> false
                    }
                } else if (keyEvent.type != KeyEventType.KeyDown) {
                    false
                } else {
                    val repeat = keyEvent.nativeKeyEvent.repeatCount > 0
                    when (nativeKey) {
                        KeyEvent.KEYCODE_BACK -> {
                            if (showControls && !isInPipMode) {
                                showControls = false
                                true
                            } else {
                                false
                            }
                        }
                        KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE,
                        KeyEvent.KEYCODE_MEDIA_PLAY,
                        KeyEvent.KEYCODE_MEDIA_PAUSE -> {
                            if (!repeat) {
                                togglePlayPause()
                                showControls = true
                                controlsHideNonce++
                            }
                            true
                        }
                        KeyEvent.KEYCODE_MEDIA_REWIND -> {
                            if (!repeat) seekBy(-10.0)
                            showControls = true
                            true
                        }
                        KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> {
                            if (!repeat) seekBy(10.0)
                            showControls = true
                            true
                        }
                        KeyEvent.KEYCODE_DPAD_LEFT -> {
                            if (!showControls) {
                                if (!repeat) seekBy(-10.0)
                                showControls = true
                                controlsHideNonce++
                                true
                            } else false
                        }
                        KeyEvent.KEYCODE_DPAD_RIGHT -> {
                            if (!showControls) {
                                if (!repeat) seekBy(10.0)
                                showControls = true
                                controlsHideNonce++
                                true
                            } else false
                        }
                        KeyEvent.KEYCODE_DPAD_UP,
                        KeyEvent.KEYCODE_DPAD_DOWN -> {
                            if (!showControls) {
                                if (!repeat) {
                                    showControls = true
                                    controlsHideNonce++
                                }
                                true
                            } else false
                        }
                        else -> false
                    }
                }
            }
            // Тап/клик по видео — только сенсором/мышью; пультом управляет onPreviewKeyEvent выше.
            // Раньше здесь был clickable, из-за чего KeyUp центральной кнопки нажимал его и прятал контролы.
            .pointerInput(Unit) {
                detectTapGestures(onTap = {
                    showControls = !showControls
                    if (showControls) controlsHideNonce++
                })
            }
    ) {
        AndroidView(
            factory = { ctx ->
                PlayerView(ctx).apply {
                    player = exoPlayer
                    useController = false
                    resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
                    layoutParams = ViewGroup.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.MATCH_PARENT
                    )
                    setBackgroundColor(android.graphics.Color.BLACK)
                }
            },
            update = { view ->
                if (view.player !== exoPlayer) view.player = exoPlayer
            },
            modifier = Modifier.fillMaxSize()
        )

        if (isBuffering && !showControls && !isInPipMode) {
            Box(
                modifier = Modifier
                    .align(Alignment.Center)
                    .size(72.dp)
                    .kpGlass(CircleShape),
                contentAlignment = Alignment.Center
            ) {
                CircularProgressIndicator(color = KPTheme.accentOrangeLight, strokeWidth = 3.dp, modifier = Modifier.size(30.dp))
            }
        }

        AnimatedVisibility(
            visible = showControls && !isInPipMode,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier.fillMaxSize()
        ) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(
                        Brush.verticalGradient(
                            colors = listOf(
                                Color.Black.copy(alpha = 0.78f),
                                Color.Transparent,
                                Color.Transparent,
                                Color.Black.copy(alpha = 0.88f)
                            )
                        )
                    )
            ) {
                // ВЕРХНЯЯ ПАНЕЛЬ (в стиле ПК-плеера: круглая кнопка назад, название, бейдж источника)
                Row(
                    modifier = Modifier
                        .align(Alignment.TopCenter)
                        .fillMaxWidth()
                        .statusBarsPadding()
                        .padding(horizontal = 20.dp, vertical = 14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    GlassPlayerIconButton(onClick = onDismiss, size = 40.dp) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Назад", tint = Color.White, modifier = Modifier.size(20.dp))
                    }

                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = title,
                            color = Color.White,
                            fontSize = 17.sp,
                            fontWeight = FontWeight.Bold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        Text(
                            text = subtitle,
                            color = Color.White.copy(alpha = 0.74f),
                            fontSize = 12.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }

                    if (sourceName.isNotBlank()) {
                        Box(
                            modifier = Modifier
                                .kpGlass(RoundedCornerShape(50))
                                .padding(horizontal = 12.dp, vertical = 6.dp)
                        ) {
                            Text(
                                text = sourceName,
                                color = Color.White.copy(alpha = 0.88f),
                                fontSize = 11.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1
                            )
                        }
                    }

                    if (mainActivity?.isPipSupported() == true) {
                        GlassPlayerIconButton(
                            onClick = {
                                mainActivity.enterPipMode()
                                controlsHideNonce++
                            },
                            size = 40.dp
                        ) {
                            Icon(Icons.Filled.PictureInPictureAlt, contentDescription = "PiP", tint = Color.White, modifier = Modifier.size(18.dp))
                        }
                    }
                }

                // ЦЕНТРАЛЬНАЯ КНОПКА PLAY / ±10 СЕК (крупная стеклянная кнопка как на ПК)
                Row(
                    modifier = Modifier.align(Alignment.Center),
                    horizontalArrangement = Arrangement.spacedBy(38.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    FocusablePlayerIcon(onClick = { seekBy(-10.0) }) {
                        Icon(Icons.Filled.Replay10, contentDescription = "-10 сек", tint = Color.White, modifier = Modifier.size(34.dp))
                    }

                    if (isBuffering) {
                        Box(
                            modifier = Modifier
                                .size(78.dp)
                                .kpGlass(CircleShape),
                            contentAlignment = Alignment.Center
                        ) {
                            CircularProgressIndicator(color = KPTheme.accentOrangeLight, strokeWidth = 3.5.dp, modifier = Modifier.size(34.dp))
                        }
                    } else {
                        GlassPlayerIconButton(
                            onClick = { togglePlayPause() },
                            size = 78.dp,
                            modifier = Modifier.focusRequester(playPauseFocusRequester)
                        ) {
                            Icon(
                                imageVector = if (isPlaying) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                                contentDescription = if (isPlaying) "Пауза" else "Воспроизвести",
                                tint = Color.White,
                                modifier = Modifier.size(44.dp)
                            )
                        }
                    }

                    FocusablePlayerIcon(onClick = { seekBy(10.0) }) {
                        Icon(Icons.Filled.Forward10, contentDescription = "+10 сек", tint = Color.White, modifier = Modifier.size(34.dp))
                    }
                }

                // НИЖНЯЯ ПАНЕЛЬ (в стиле ПК-плеера: таймкоды по краям шкалы + ряд стеклянных кнопок снизу)
                Column(
                    modifier = Modifier
                        .align(Alignment.BottomCenter)
                        .fillMaxWidth()
                        .padding(horizontal = 22.dp, vertical = 18.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    val maxDur = if (duration.isFinite() && duration > 1.0) duration.toFloat() else 1f
                    val safeSlider = if (sliderValue.isFinite()) sliderValue.coerceIn(0f, maxDur) else 0f
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Text(
                            text = formatPlayerTime(safeSlider.toDouble()),
                            color = Color.White.copy(alpha = 0.88f),
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Medium
                        )
                        Box(modifier = Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
                            // Полоска буферизации под ползунком
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth(if (bufferedFraction.isFinite()) bufferedFraction.coerceIn(0f, 1f) else 0f)
                                    .height(4.dp)
                                    .clip(RoundedCornerShape(50))
                                    .background(Color.White.copy(alpha = 0.35f))
                            )
                            Slider(
                                value = safeSlider,
                                onValueChange = {
                                    isDraggingSlider = true
                                    sliderValue = it
                                },
                                onValueChangeFinished = {
                                    isDraggingSlider = false
                                    exoPlayer.seekTo((sliderValue * 1000f).toLong())
                                    currentTime = sliderValue.toDouble()
                                    controlsHideNonce++
                                },
                                valueRange = 0f..maxDur,
                                colors = SliderDefaults.colors(
                                    thumbColor = Color.White,
                                    activeTrackColor = KPTheme.accentOrange,
                                    inactiveTrackColor = Color.White.copy(alpha = 0.22f)
                                )
                            )
                        }
                        Text(
                            text = if (duration > 0) formatPlayerTime(duration) else "--:--",
                            color = Color.White.copy(alpha = 0.88f),
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Medium
                        )
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        GlassPlayerIconButton(onClick = { togglePlayPause() }, size = 38.dp) {
                            Icon(
                                imageVector = if (isPlaying) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                                contentDescription = null,
                                tint = Color.White,
                                modifier = Modifier.size(20.dp)
                            )
                        }

                        if (availableVoiceovers.size > 1) {
                            GlassPlayerPillButton(onClick = { showVoiceoverMenu = true }) {
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                                    Icon(Icons.Filled.GraphicEq, contentDescription = null, tint = Color.White, modifier = Modifier.size(15.dp))
                                    Text(
                                        text = currentVoiceoverName,
                                        color = Color.White,
                                        fontSize = 12.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                            }
                        }

                        Spacer(Modifier.weight(1f))

                        if (hasSkipIntro) {
                            GlassPlayerPillButton(onClick = onSkipIntro) {
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                    Icon(Icons.Filled.FastForward, contentDescription = null, tint = Color.White, modifier = Modifier.size(15.dp))
                                    Text("Интро", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                                }
                            }
                        }

                        if (hasNextEpisode) {
                            GlassPlayerPillButton(onClick = onNextEpisode) {
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                    Icon(Icons.Filled.SkipNext, contentDescription = null, tint = Color.White, modifier = Modifier.size(16.dp))
                                    Text("След. серия", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                                }
                            }
                        }

                        if (hasQualityPicker) {
                            GlassPlayerPillButton(onClick = { showQualityMenu = true }) {
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                    Icon(Icons.Filled.HighQuality, contentDescription = null, tint = KPTheme.accentOrangeLight, modifier = Modifier.size(16.dp))
                                    Text(selectedQualityLabel, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                                }
                            }
                        }

                        GlassPlayerPillButton(onClick = { showSpeedMenu = true }) {
                            val label = if (playbackRate == 1.0f) "1x" else "${playbackRate.toString().removeSuffix(".0")}x"
                            Text(label, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                        }
                    }
                }
            }
        }
    }

    // ---- TV-меню плеера: прокручиваются и выбираются пультом (D-pad + ОК) ----
    if (showVoiceoverMenu) {
        TvOptionDialog(
            title = "ОЗВУЧКА",
            options = availableVoiceovers.map { vo ->
                TvPickerOption(label = vo.name, selected = vo.name == currentVoiceoverName)
            },
            onDismiss = {
                showVoiceoverMenu = false
                controlsHideNonce++
            },
            onSelect = { idx ->
                val vo = availableVoiceovers.getOrNull(idx)
                showVoiceoverMenu = false
                controlsHideNonce++
                if (vo != null && vo.name != currentVoiceoverName) onSwitchVoiceover(vo)
            }
        )
    }

    if (showQualityMenu) {
        val options = if (qualityOptions.size > 1) {
            qualityOptions.entries.map { (qLabel, _) ->
                TvPickerOption(label = qLabel, selected = selectedQualityLabel == qLabel)
            }
        } else {
            listOf(TvPickerOption(label = "Авто", selected = selectedQualityLabel == "Авто")) +
                hlsQualities.map { opt -> TvPickerOption(label = opt.label, selected = selectedQualityLabel == opt.label) }
        }
        TvOptionDialog(
            title = "КАЧЕСТВО",
            options = options,
            onDismiss = {
                showQualityMenu = false
                controlsHideNonce++
            },
            onSelect = { idx ->
                showQualityMenu = false
                controlsHideNonce++
                if (qualityOptions.size > 1) {
                    val entry = qualityOptions.entries.toList().getOrNull(idx) ?: return@TvOptionDialog
                    val qLabel = entry.key
                    val qUrl = entry.value
                    val digits = qLabel.filter { it.isDigit() }
                    if (digits.isNotEmpty()) PlayerSettings.updatePreferredVideoQuality(digits)
                    if (qUrl != activeUrl) {
                        pendingQualityResumeMs = exoPlayer.currentPosition.coerceAtLeast(0L)
                        activeUrl = qUrl
                    }
                    selectedQualityLabel = qLabel
                } else if (idx == 0) {
                    PlayerSettings.updatePreferredVideoQuality("auto")
                    trackSelector.parameters = trackSelector.buildUponParameters()
                        .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
                        .clearVideoSizeConstraints()
                        .build()
                    selectedQualityLabel = "Авто"
                } else {
                    val opt = hlsQualities.getOrNull(idx - 1) ?: return@TvOptionDialog
                    PlayerSettings.updatePreferredVideoQuality(opt.height.toString())
                    val grp = exoPlayer.currentTracks.groups.getOrNull(opt.groupIndex)?.mediaTrackGroup
                    if (grp != null && opt.trackIndex in 0 until grp.length) {
                        trackSelector.parameters = trackSelector.buildUponParameters()
                            .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
                            .addOverride(TrackSelectionOverride(grp, listOf(opt.trackIndex)))
                            .build()
                    }
                    selectedQualityLabel = opt.label
                }
            }
        )
    }

    if (showSpeedMenu) {
        TvOptionDialog(
            title = "СКОРОСТЬ ВОСПРОИЗВЕДЕНИЯ",
            options = speeds.map { rate ->
                val label = if (rate == 1.0f) "Обычная (1x)" else "${rate.toString().removeSuffix(".0")}x"
                TvPickerOption(label = label, selected = playbackRate == rate)
            },
            onDismiss = {
                showSpeedMenu = false
                controlsHideNonce++
            },
            onSelect = { idx ->
                val rate = speeds.getOrNull(idx)
                showSpeedMenu = false
                controlsHideNonce++
                if (rate != null) {
                    playbackRate = rate
                    exoPlayer.setPlaybackSpeed(rate)
                }
            }
        )
    }
}

@Composable
private fun GlassPlayerIconButton(
    onClick: () -> Unit,
    size: androidx.compose.ui.unit.Dp,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit
) {
    var focused by remember { mutableStateOf(false) }
    Box(
        modifier = modifier
            .size(size)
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
private fun GlassPlayerPillButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit
) {
    var focused by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(50)
    Box(
        modifier = modifier
            .height(38.dp)
            .kpGlass(shape)
            .then(if (focused) Modifier.border(2.dp, KPTheme.accentOrangeLight, shape) else Modifier)
            .onFocusChanged { focused = it.isFocused }
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp),
        contentAlignment = Alignment.Center
    ) {
        content()
    }
}

@Composable
private fun FocusablePlayerIcon(
    onClick: () -> Unit,
    content: @Composable () -> Unit
) {
    var focused by remember { mutableStateOf(false) }
    Box(
        modifier = Modifier
            .size(52.dp)
            .clip(CircleShape)
            .then(if (focused) Modifier.background(Color.White.copy(alpha = 0.16f), CircleShape) else Modifier)
            .then(if (focused) Modifier.border(2.dp, KPTheme.accentOrangeLight, CircleShape) else Modifier)
            .onFocusChanged { focused = it.isFocused }
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center
    ) {
        content()
    }
}

private fun formatPlayerTime(seconds: Double): String {
    if (!seconds.isFinite() || seconds < 0.0) return "0:00"
    val total = seconds.toInt()
    val h = total / 3600
    val m = (total % 3600) / 60
    val s = total % 60
    return if (h > 0) String.format("%d:%02d:%02d", h, m, s) else String.format("%d:%02d", m, s)
}

tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}
