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
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Forward10
import androidx.compose.material.icons.filled.GraphicEq
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PictureInPictureAlt
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Replay10
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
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
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import com.local.kinostream.MainActivity
import com.local.kinostream.data.HttpClientProvider
import com.local.kinostream.data.SeekCommand
import com.local.kinostream.data.VoiceoverStreamOption
import com.local.kinostream.ui.theme.KPTheme
import com.local.kinostream.ui.theme.kpGlass
import kotlinx.coroutines.delay

@OptIn(UnstableApi::class)
@Composable
fun NativeExoPlayerView(
    url: String,
    title: String,
    subtitle: String,
    episodeKey: String,
    startTimeSeconds: Double,
    seekCommand: SeekCommand?,
    availableVoiceovers: List<VoiceoverStreamOption>,
    currentVoiceoverName: String,
    hasNextEpisode: Boolean,
    headers: Map<String, String>?,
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
    var playbackRate by remember { mutableFloatStateOf(1.0f) }
    var isDraggingSlider by remember { mutableStateOf(false) }
    var sliderValue by remember { mutableFloatStateOf(startTimeSeconds.toFloat()) }
    var lastSeekId by remember { mutableStateOf<String?>(null) }
    var showVoiceoverMenu by remember { mutableStateOf(false) }
    var showSpeedMenu by remember { mutableStateOf(false) }
    var controlsHideNonce by remember { mutableStateOf(0) }

    val latestOnProgress by rememberUpdatedState(onProgress)
    val latestOnPlaybackFailed by rememberUpdatedState(onPlaybackFailed)

    val speeds = remember { listOf(0.75f, 1.0f, 1.25f, 1.5f, 2.0f) }
    val playPauseFocusRequester = remember { FocusRequester() }
    val rootFocusRequester = remember { FocusRequester() }

    val okHttpFactory = remember(headers) {
        val ua = headers?.get("User-Agent") ?: HttpClientProvider.MOBILE_USER_AGENT
        val factory = OkHttpDataSource.Factory(HttpClientProvider.client)
            .setUserAgent(ua)
        if (!headers.isNullOrEmpty()) {
            factory.setDefaultRequestProperties(headers)
        }
        factory
    }

    val exoPlayer = remember(okHttpFactory) {
        ExoPlayer.Builder(context)
            .setMediaSourceFactory(DefaultMediaSourceFactory(okHttpFactory))
            .build()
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
                }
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

    // Загрузка медиа при смене URL или серии
    LaunchedEffect(url, episodeKey, okHttpFactory) {
        isBuffering = true
        val mediaItem = MediaItem.fromUri(Uri.parse(url))
        exoPlayer.setMediaItem(mediaItem)
        exoPlayer.prepare()
        if (startTimeSeconds > 3.0) {
            exoPlayer.seekTo((startTimeSeconds * 1000.0).toLong())
        }
        exoPlayer.setPlaybackSpeed(playbackRate)
        exoPlayer.playWhenReady = true
        controlsHideNonce++
    }

    // Периодический опрос времени и отчёт о прогрессе
    LaunchedEffect(exoPlayer) {
        while (true) {
            val durMs = exoPlayer.duration
            if (durMs > 0) {
                duration = durMs / 1000.0
            }
            val posSec = (exoPlayer.currentPosition / 1000.0).coerceAtLeast(0.0)
            currentTime = posSec
            if (!isDraggingSlider) {
                sliderValue = posSec.toFloat()
            }
            if (exoPlayer.isPlaying && duration > 0.0) {
                latestOnProgress(posSec, duration)
            }
            delay(1000)
        }
    }

    // Обработка внешних команд перемотки (например, «Пропустить заставку»)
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
    LaunchedEffect(showControls, isPlaying, isDraggingSlider, controlsHideNonce, showVoiceoverMenu, showSpeedMenu) {
        if (showControls && isPlaying && !isDraggingSlider && !showVoiceoverMenu && !showSpeedMenu) {
            delay(4000)
            showControls = false
        }
    }

    // На Android TV при показе контролов фокусируем кнопку Play/Pause
    LaunchedEffect(showControls) {
        if (showControls) {
            runCatching { playPauseFocusRequester.requestFocus() }
        } else {
            runCatching { rootFocusRequester.requestFocus() }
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
        if (exoPlayer.isPlaying) {
            exoPlayer.pause()
        } else {
            exoPlayer.play()
        }
        controlsHideNonce++
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black)
            .focusRequester(rootFocusRequester)
            .focusable()
            .onPreviewKeyEvent { keyEvent ->
                if (keyEvent.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                when (keyEvent.nativeKeyEvent.keyCode) {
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
                        togglePlayPause()
                        showControls = true
                        true
                    }
                    KeyEvent.KEYCODE_MEDIA_REWIND -> {
                        seekBy(-10.0)
                        showControls = true
                        true
                    }
                    KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> {
                        seekBy(10.0)
                        showControls = true
                        true
                    }
                    KeyEvent.KEYCODE_DPAD_CENTER,
                    KeyEvent.KEYCODE_ENTER -> {
                        if (!showControls) {
                            showControls = true
                            true
                        } else {
                            false
                        }
                    }
                    KeyEvent.KEYCODE_DPAD_LEFT -> {
                        if (!showControls) {
                            seekBy(-10.0)
                            showControls = true
                            true
                        } else {
                            false
                        }
                    }
                    KeyEvent.KEYCODE_DPAD_RIGHT -> {
                        if (!showControls) {
                            seekBy(10.0)
                            showControls = true
                            true
                        } else {
                            false
                        }
                    }
                    KeyEvent.KEYCODE_DPAD_UP,
                    KeyEvent.KEYCODE_DPAD_DOWN -> {
                        if (!showControls) {
                            showControls = true
                            true
                        } else {
                            false
                        }
                    }
                    else -> false
                }
            }
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null
            ) {
                showControls = !showControls
                if (showControls) controlsHideNonce++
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
                if (view.player !== exoPlayer) {
                    view.player = exoPlayer
                }
            },
            modifier = Modifier.fillMaxSize()
        )

        if (isBuffering && !showControls && !isInPipMode) {
            Box(
                modifier = Modifier
                    .align(Alignment.Center)
                    .size(68.dp)
                    .kpGlass(CircleShape),
                contentAlignment = Alignment.Center
            ) {
                CircularProgressIndicator(color = Color.White, strokeWidth = 3.dp, modifier = Modifier.size(30.dp))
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
                                Color.Black.copy(alpha = 0.72f),
                                Color.Transparent,
                                Color.Transparent,
                                Color.Black.copy(alpha = 0.82f)
                            )
                        )
                    )
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .statusBarsPadding()
                        .padding(horizontal = 16.dp, vertical = 12.dp),
                    verticalArrangement = Arrangement.SpaceBetween
                ) {
                    // Верхняя панель
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        GlassPlayerIconButton(
                            onClick = onDismiss,
                            size = 38.dp
                        ) {
                            Icon(Icons.Filled.Close, contentDescription = "Закрыть", tint = Color.White, modifier = Modifier.size(18.dp))
                        }

                        Spacer(Modifier.width(12.dp))

                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = title,
                                color = Color.White,
                                fontSize = 15.sp,
                                fontWeight = FontWeight.Bold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                            Text(
                                text = subtitle,
                                color = Color.White.copy(alpha = 0.75f),
                                fontSize = 12.sp,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }

                        if (mainActivity?.isPipSupported() == true) {
                            Spacer(Modifier.width(8.dp))
                            GlassPlayerIconButton(
                                onClick = {
                                    mainActivity.enterPipMode()
                                    controlsHideNonce++
                                },
                                size = 38.dp
                            ) {
                                Icon(
                                    Icons.Filled.PictureInPictureAlt,
                                    contentDescription = "Картинка в картинке",
                                    tint = Color.White,
                                    modifier = Modifier.size(17.dp)
                                )
                            }
                        }

                        if (availableVoiceovers.size > 1) {
                            Spacer(Modifier.width(8.dp))
                            Box {
                                GlassPlayerIconButton(
                                    onClick = { showVoiceoverMenu = true },
                                    size = 38.dp
                                ) {
                                    Icon(
                                        Icons.Filled.GraphicEq,
                                        contentDescription = "Озвучка",
                                        tint = Color.White,
                                        modifier = Modifier.size(18.dp)
                                    )
                                }
                                DropdownMenu(
                                    expanded = showVoiceoverMenu,
                                    onDismissRequest = { showVoiceoverMenu = false },
                                    containerColor = KPTheme.surface
                                ) {
                                    availableVoiceovers.forEach { vo ->
                                        DropdownMenuItem(
                                            text = { Text(vo.name, color = Color.White) },
                                            trailingIcon = if (vo.name == currentVoiceoverName) {
                                                { Icon(Icons.Filled.Check, contentDescription = null, tint = KPTheme.accentOrange) }
                                            } else null,
                                            onClick = {
                                                showVoiceoverMenu = false
                                                onSwitchVoiceover(vo)
                                            }
                                        )
                                    }
                                }
                            }
                        }

                        Spacer(Modifier.width(8.dp))
                        Box {
                            GlassPlayerPillButton(
                                onClick = { showSpeedMenu = true }
                            ) {
                                val label = if (playbackRate == 1.0f) "1x" else "${playbackRate.toString().removeSuffix(".0")}x"
                                Text(
                                    text = label,
                                    color = Color.White,
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Bold
                                )
                            }
                            DropdownMenu(
                                expanded = showSpeedMenu,
                                onDismissRequest = { showSpeedMenu = false },
                                containerColor = KPTheme.surface
                            ) {
                                speeds.forEach { rate ->
                                    val label = if (rate == 1.0f) "Обычная (1x)" else "${rate.toString().removeSuffix(".0")}x"
                                    DropdownMenuItem(
                                        text = { Text(label, color = Color.White) },
                                        trailingIcon = if (playbackRate == rate) {
                                            { Icon(Icons.Filled.Check, contentDescription = null, tint = KPTheme.accentOrange) }
                                        } else null,
                                        onClick = {
                                            playbackRate = rate
                                            exoPlayer.setPlaybackSpeed(rate)
                                            showSpeedMenu = false
                                            controlsHideNonce++
                                        }
                                    )
                                }
                            }
                        }
                    }

                    // Центральные кнопки
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(40.dp, Alignment.CenterHorizontally),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        FocusablePlayerIcon(onClick = { seekBy(-10.0) }) {
                            Icon(
                                Icons.Filled.Replay10,
                                contentDescription = "-10 сек",
                                tint = Color.White,
                                modifier = Modifier.size(36.dp)
                            )
                        }

                        if (isBuffering) {
                            Box(
                                modifier = Modifier
                                    .size(68.dp)
                                    .kpGlass(CircleShape),
                                contentAlignment = Alignment.Center
                            ) {
                                CircularProgressIndicator(
                                    color = Color.White,
                                    strokeWidth = 3.dp,
                                    modifier = Modifier.size(30.dp)
                                )
                            }
                        } else {
                            GlassPlayerIconButton(
                                onClick = { togglePlayPause() },
                                size = 68.dp,
                                modifier = Modifier.focusRequester(playPauseFocusRequester)
                            ) {
                                Icon(
                                    imageVector = if (isPlaying) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                                    contentDescription = if (isPlaying) "Пауза" else "Воспроизвести",
                                    tint = Color.White,
                                    modifier = Modifier.size(40.dp)
                                )
                            }
                        }

                        FocusablePlayerIcon(onClick = { seekBy(10.0) }) {
                            Icon(
                                Icons.Filled.Forward10,
                                contentDescription = "+10 сек",
                                tint = Color.White,
                                modifier = Modifier.size(36.dp)
                            )
                        }
                    }

                    // Нижняя шкала перемотки
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(bottom = 10.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        val maxDur = maxOf(duration.toFloat(), 1f)
                        Slider(
                            value = sliderValue.coerceIn(0f, maxDur),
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
                                thumbColor = KPTheme.accentOrange,
                                activeTrackColor = KPTheme.accentOrange,
                                inactiveTrackColor = Color.White.copy(alpha = 0.25f)
                            )
                        )

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                text = formatPlayerTime(sliderValue.toDouble()),
                                color = Color.White.copy(alpha = 0.85f),
                                fontSize = 12.sp
                            )

                            Spacer(Modifier.weight(1f))

                            if (hasNextEpisode) {
                                GlassPlayerPillButton(onClick = onNextEpisode) {
                                    Row(verticalAlignment = Alignment.CenterVertically) {
                                        Icon(
                                            Icons.Filled.SkipNext,
                                            contentDescription = null,
                                            tint = Color.White,
                                            modifier = Modifier.size(16.dp)
                                        )
                                        Spacer(Modifier.width(4.dp))
                                        Text(
                                            text = "Следующая серия",
                                            color = Color.White,
                                            fontSize = 12.sp,
                                            fontWeight = FontWeight.Bold
                                        )
                                    }
                                }
                            }

                            Spacer(Modifier.weight(1f))

                            Text(
                                text = formatPlayerTime(duration),
                                color = Color.White.copy(alpha = 0.85f),
                                fontSize = 12.sp
                            )
                        }
                    }
                }
            }
        }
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
            .then(
                if (focused) Modifier.border(2.dp, KPTheme.accentOrangeLight, CircleShape) else Modifier
            )
            .onFocusChanged { focused = it.isFocused }
            .focusable()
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
            .then(
                if (focused) Modifier.border(2.dp, KPTheme.accentOrangeLight, shape) else Modifier
            )
            .onFocusChanged { focused = it.isFocused }
            .focusable()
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
            .then(
                if (focused) Modifier.background(Color.White.copy(alpha = 0.18f), CircleShape) else Modifier
            )
            .then(
                if (focused) Modifier.border(2.dp, KPTheme.accentOrangeLight, CircleShape) else Modifier
            )
            .onFocusChanged { focused = it.isFocused }
            .focusable()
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
    return if (h > 0) {
        String.format("%d:%02d:%02d", h, m, s)
    } else {
        String.format("%d:%02d", m, s)
    }
}

tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}
