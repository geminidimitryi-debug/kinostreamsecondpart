package com.local.kinostream.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.PlayCircleFilled
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.local.kinostream.data.AccountSync
import com.local.kinostream.data.MediaSearchResult
import com.local.kinostream.data.PlaybackRequest
import com.local.kinostream.services.AppUpdateInfo
import com.local.kinostream.services.AppUpdater
import com.local.kinostream.ui.components.AppUpdateDialog
import com.local.kinostream.ui.components.rememberIsTvDevice
import com.local.kinostream.ui.components.rememberIsWideScreen
import com.local.kinostream.ui.player.UniversalPlayerScreen
import com.local.kinostream.ui.theme.KPTheme
import com.local.kinostream.ui.theme.kpGlass
import com.local.kinostream.ui.theme.kpGlassAccent

private enum class MainTab(val title: String, val icon: ImageVector) {
    HOME("Главное", Icons.Filled.Home),
    SEARCH("Поиск", Icons.Filled.Search),
    LIBRARY("Моё", Icons.Filled.Bookmark),
    SETTINGS("Настройки", Icons.Filled.Settings)
}

@Composable
fun MainScreen() {
    val isWide = rememberIsWideScreen()
    var selectedTab by remember { mutableStateOf(MainTab.HOME) }
    var selectedDetailMedia by remember { mutableStateOf<MediaSearchResult?>(null) }
    var detailBackStack by remember { mutableStateOf<List<MediaSearchResult>>(emptyList()) }
    var activePlayback by remember { mutableStateOf<PlaybackRequest?>(null) }
    var showAccountDialog by remember { mutableStateOf(false) }
    var showSplash by remember { mutableStateOf(true) }
    var availableUpdate by remember { mutableStateOf<AppUpdateInfo?>(null) }
    var updateDismissed by remember { mutableStateOf(false) }

    // Синхронизация истории и тихая проверка обновлений на GitHub Releases при запуске.
    LaunchedEffect(Unit) {
        runCatching { AccountSync.syncNow(silent = true) }
        availableUpdate = runCatching { AppUpdater.checkForUpdate() }.getOrNull()
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(KPTheme.background)
    ) {
        if (isWide) {
            // Android TV / планшет / альбомный экран: левая панель навигации + контент
            Row(modifier = Modifier.fillMaxSize()) {
                TvNavigationSidebar(
                    selectedTab = selectedTab,
                    onSelectTab = {
                        selectedTab = it
                        selectedDetailMedia = null
                        detailBackStack = emptyList()
                    }
                )

                Box(modifier = Modifier.weight(1f).fillMaxHeight()) {
                    TabContent(
                        selectedTab = selectedTab,
                        bottomPadding = 32.dp,
                        onOpenDetail = {
                            detailBackStack = emptyList()
                            selectedDetailMedia = it
                        },
                        onStartPlayback = { activePlayback = it },
                        onOpenAccount = { showAccountDialog = true }
                    )
                }
            }
        } else {
            // Телефон / Планшет: контент + стеклянная нижняя панель табов
            TabContent(
                selectedTab = selectedTab,
                bottomPadding = 100.dp,
                onOpenDetail = {
                    detailBackStack = emptyList()
                    selectedDetailMedia = it
                },
                onStartPlayback = { activePlayback = it },
                onOpenAccount = { showAccountDialog = true }
            )

            if (selectedDetailMedia == null && activePlayback == null) {
                PhoneGlassBottomBar(
                    selectedTab = selectedTab,
                    onSelectTab = { selectedTab = it },
                    modifier = Modifier
                        .align(Alignment.BottomCenter)
                        .navigationBarsPadding()
                        .padding(horizontal = 16.dp, vertical = 10.dp)
                )
            }
        }

        // Кнопка аккаунта в правом верхнем углу (открывает панель входа/регистрации)
        if (selectedDetailMedia == null && activePlayback == null) {
            AccountHeaderButton(
                onClick = { showAccountDialog = true },
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .statusBarsPadding()
                    .padding(top = 12.dp, end = if (isWide) 24.dp else 16.dp)
            )
        }

        if (showAccountDialog) {
            AccountAuthDialog(onDismiss = { showAccountDialog = false })
        }

        // Карточка фильма/сериала
        selectedDetailMedia?.let { media ->
            MediaDetailScreen(
                media = media,
                onBack = {
                    if (detailBackStack.isNotEmpty()) {
                        selectedDetailMedia = detailBackStack.last()
                        detailBackStack = detailBackStack.dropLast(1)
                    } else {
                        selectedDetailMedia = null
                    }
                },
                onStartPlayback = { activePlayback = it },
                onOpenRelated = { related ->
                    detailBackStack = detailBackStack + media
                    selectedDetailMedia = related
                }
            )
        }

        // Полноэкранный плеер
        activePlayback?.let { request ->
            UniversalPlayerScreen(
                request = request,
                onDismiss = { activePlayback = null }
            )
        }

        // Анимация запуска в стиле Кинопоиска
        if (showSplash) {
            KinopoiskSplashOverlay(onFinished = { showSplash = false })
        }

        // Уведомление об обновлении (показывается поверх после заставки, если вышла новая сборка)
        val pendingUpdate = availableUpdate
        if (!showSplash && !updateDismissed && pendingUpdate != null && activePlayback == null) {
            AppUpdateDialog(
                update = pendingUpdate,
                onDismiss = { updateDismissed = true }
            )
        }
    }
}

@Composable
private fun TabContent(
    selectedTab: MainTab,
    bottomPadding: androidx.compose.ui.unit.Dp,
    onOpenDetail: (MediaSearchResult) -> Unit,
    onStartPlayback: (PlaybackRequest) -> Unit,
    onOpenAccount: () -> Unit
) {
    when (selectedTab) {
        MainTab.HOME -> HomeScreen(
            onOpenDetail = onOpenDetail,
            onStartPlayback = onStartPlayback,
            bottomPadding = bottomPadding
        )
        MainTab.SEARCH -> SearchScreen(
            onOpenDetail = onOpenDetail,
            bottomPadding = bottomPadding
        )
        MainTab.LIBRARY -> MyLibraryScreen(
            onOpenDetail = onOpenDetail,
            onStartPlayback = onStartPlayback,
            bottomPadding = bottomPadding
        )
        MainTab.SETTINGS -> SettingsScreen(
            bottomPadding = bottomPadding,
            onOpenAccount = onOpenAccount
        )
    }
}

@Composable
private fun PhoneGlassBottomBar(
    selectedTab: MainTab,
    onSelectTab: (MainTab) -> Unit,
    modifier: Modifier = Modifier
) {
    val shape = RoundedCornerShape(28.dp)
    Row(
        modifier = modifier
            .fillMaxWidth()
            .kpGlass(shape)
            .padding(horizontal = 8.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.SpaceEvenly,
        verticalAlignment = Alignment.CenterVertically
    ) {
        MainTab.entries.forEach { tab ->
            val selected = tab == selectedTab
            Column(
                modifier = Modifier
                    .weight(1f)
                    .clip(RoundedCornerShape(20.dp))
                    .then(
                        if (selected) Modifier.kpGlassAccent(RoundedCornerShape(20.dp)) else Modifier
                    )
                    .clickable { onSelectTab(tab) }
                    .padding(vertical = 6.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(2.dp)
            ) {
                Icon(
                    imageVector = tab.icon,
                    contentDescription = tab.title,
                    tint = if (selected) KPTheme.accentOrange else KPTheme.textSecondary,
                    modifier = Modifier.size(22.dp)
                )
                Text(
                    text = tab.title,
                    fontSize = 11.sp,
                    fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
                    color = if (selected) KPTheme.accentOrange else KPTheme.textSecondary
                )
            }
        }
    }
}

@Composable
private fun TvNavigationSidebar(
    selectedTab: MainTab,
    onSelectTab: (MainTab) -> Unit
) {
    Row(
        modifier = Modifier
            .width(196.dp)
            .fillMaxHeight()
    ) {
        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxHeight()
                .background(
                    Brush.verticalGradient(
                        colors = listOf(
                            Color(0xD8131318),
                            Color(0xCC0E0E13)
                        )
                    )
                )
                .padding(horizontal = 14.dp, vertical = 28.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.padding(horizontal = 8.dp, vertical = 8.dp)
            ) {
                Icon(
                    imageVector = Icons.Filled.PlayCircleFilled,
                    contentDescription = null,
                    tint = KPTheme.accentOrange,
                    modifier = Modifier.size(28.dp)
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    text = "KinoStream",
                    color = Color.White,
                    fontSize = 18.sp,
                    fontWeight = FontWeight.ExtraBold
                )
            }

            Spacer(Modifier.height(10.dp))

            MainTab.entries.forEach { tab ->
                val selected = tab == selectedTab
                var focused by remember { mutableStateOf(false) }
                val shape = RoundedCornerShape(14.dp)

                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(shape)
                        .then(
                            when {
                                selected -> Modifier.kpGlassAccent(shape)
                                focused -> Modifier.kpGlass(shape)
                                else -> Modifier
                            }
                        )
                        .then(
                            if (focused) Modifier.border(2.dp, KPTheme.accentOrangeLight, shape) else Modifier
                        )
                        .onFocusChanged { focused = it.isFocused }
                        .clickable { onSelectTab(tab) }
                        .padding(horizontal = 12.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Icon(
                        imageVector = tab.icon,
                        contentDescription = tab.title,
                        tint = if (selected || focused) KPTheme.accentOrangeLight else KPTheme.textSecondary,
                        modifier = Modifier.size(22.dp)
                    )
                    Text(
                        text = tab.title,
                        fontSize = 14.sp,
                        fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
                        color = if (selected || focused) Color.White else KPTheme.textSecondary
                    )
                }
            }
        }
        // Тонкая стеклянная грань справа (как на ПК)
        Box(
            modifier = Modifier
                .width(1.dp)
                .fillMaxHeight()
                .background(Color.White.copy(alpha = 0.09f))
        )
    }
}
