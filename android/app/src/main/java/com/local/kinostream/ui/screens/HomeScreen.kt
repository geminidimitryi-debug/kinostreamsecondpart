package com.local.kinostream.ui.screens

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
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
import androidx.compose.material.icons.automirrored.filled.FormatListBulleted
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.BiasAlignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.local.kinostream.data.HomeCategory
import com.local.kinostream.data.KinoDatabase
import com.local.kinostream.data.MediaSearchResult
import com.local.kinostream.data.MediaShelf
import com.local.kinostream.data.PlaybackRequest
import com.local.kinostream.data.WatchHistoryItem
import com.local.kinostream.services.SearchAggregator
import com.local.kinostream.ui.components.rememberIsWideScreen
import com.local.kinostream.ui.theme.KPPosterImage
import com.local.kinostream.ui.theme.KPRatingBadge
import com.local.kinostream.ui.theme.KPTheme
import com.local.kinostream.ui.theme.kpGlass
import com.local.kinostream.ui.theme.tvFocusableItem
import kotlinx.coroutines.launch

@Composable
fun HomeScreen(
    onOpenDetail: (MediaSearchResult) -> Unit,
    onStartPlayback: (PlaybackRequest) -> Unit,
    bottomPadding: Dp = 96.dp
) {
    val isWide = rememberIsWideScreen()
    val scope = rememberCoroutineScope()
    val rawHistory by KinoDatabase.history.collectAsState()
    var selectedCategory by remember { mutableStateOf(HomeCategory.MOVIES) }

    val uniqueHistory = remember(rawHistory) {
        val seenKeys = mutableSetOf<String>()
        val seenTitles = mutableSetOf<String>()
        rawHistory.filter { item ->
            if (!seenKeys.add(item.normalizedMediaKey)) return@filter false
            val title = item.title.lowercase().replace('ё', 'е').replace(Regex("\\s+"), " ").trim()
            val year = item.year.trim()
            if (title.isNotEmpty() && !seenTitles.add("$title|$year")) return@filter false
            true
        }
    }

    val currentShelves = SearchAggregator.shelves(selectedCategory)
    val isLoading = SearchAggregator.isLoading(selectedCategory)

    LaunchedEffect(Unit) {
        launch { SearchAggregator.loadHomeCategory(HomeCategory.MOVIES) }
        launch { SearchAggregator.loadHomeCategory(HomeCategory.SERIES) }
        launch { SearchAggregator.loadHomeCategory(HomeCategory.ANIME) }
    }

    LaunchedEffect(selectedCategory) {
        SearchAggregator.loadHomeCategory(selectedCategory)
    }

    val hPad = if (isWide) 28.dp else 16.dp

    LazyColumn(
        modifier = Modifier
            .fillMaxSize()
            .background(KPTheme.background),
        contentPadding = PaddingValues(bottom = bottomPadding),
        verticalArrangement = Arrangement.spacedBy(22.dp)
    ) {
        // 1. Hero баннер
        item(key = "hero") {
            val latest = uniqueHistory.firstOrNull()
            val firstCatalogItem = currentShelves.firstOrNull()?.items?.firstOrNull()
            when {
                latest != null -> ContinueHeroBanner(
                    entry = latest,
                    isWide = isWide,
                    onContinue = { onStartPlayback(latest.toPlaybackRequest()) },
                    onOpenDetail = { onOpenDetail(latest.toMediaSearchResult()) }
                )
                firstCatalogItem != null -> CatalogHeroBanner(
                    item = firstCatalogItem,
                    isWide = isWide,
                    onOpenDetail = { onOpenDetail(firstCatalogItem) }
                )
                else -> HeroSkeleton(height = if (isWide) 300.dp else 420.dp)
            }
        }

        // 2. Вы недавно смотрели
        if (uniqueHistory.size > 1) {
            item(key = "continue_watching") {
                ContinueWatchingSection(
                    entries = uniqueHistory.drop(1),
                    horizontalPadding = hPad,
                    onContinue = { onStartPlayback(it.toPlaybackRequest()) },
                    onOpenDetail = { onOpenDetail(it.toMediaSearchResult()) }
                )
            }
        }

        // 3. Переключатель разделов: Фильмы / Сериалы / Аниме
        item(key = "category_tabs") {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = hPad),
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                HomeCategory.entries.forEach { category ->
                    val isSelected = category == selectedCategory
                    CategoryTabPill(
                        title = category.title,
                        isSelected = isSelected,
                        modifier = Modifier.weight(1f),
                        onClick = { selectedCategory = category }
                    )
                }
            }
        }

        // 4. Подборки по поджанрам
        if (isLoading && currentShelves.isEmpty()) {
            item(key = "loading") {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(vertical = 52.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    CircularProgressIndicator(color = KPTheme.accentOrange, strokeWidth = 3.dp)
                    Text("Загружаем подборки...", color = KPTheme.textSecondary, fontSize = 12.sp)
                }
            }
        } else if (currentShelves.isEmpty()) {
            item(key = "empty_retry") {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(vertical = 44.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Text(
                        text = "Не удалось загрузить подборки",
                        color = KPTheme.textSecondary,
                        fontSize = 13.sp
                    )
                    Row(
                        modifier = Modifier
                            .tvFocusableItem(RoundedCornerShape(50), scaleOnFocus = 1.04f) {
                                scope.launch { SearchAggregator.loadHomeCategory(selectedCategory, force = true) }
                            }
                            .kpGlass(RoundedCornerShape(50))
                            .padding(horizontal = 18.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Icon(Icons.Filled.Refresh, contentDescription = null, tint = Color.White, modifier = Modifier.size(16.dp))
                        Text("Повторить", color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.Bold)
                    }
                }
            }
        } else {
            items(currentShelves, key = { it.id }) { shelf ->
                ShelfCarousel(
                    shelf = shelf,
                    isWide = isWide,
                    onItemClick = onOpenDetail
                )
            }
        }
    }
}

@Composable
private fun ContinueHeroBanner(
    entry: WatchHistoryItem,
    isWide: Boolean,
    onContinue: () -> Unit,
    onOpenDetail: () -> Unit
) {
    val posterUrl = entry.posterURLString ?: entry.effectiveBackdropURL
    if (isWide) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(310.dp)
        ) {
            KPPosterImage(
                url = entry.effectiveBackdropURL,
                cornerRadius = 0.dp,
                alignment = BiasAlignment(0f, -0.3f),
                blurRadius = 22.dp,
                modifier = Modifier.fillMaxSize()
            )
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(KPTheme.background.copy(alpha = 0.62f))
            )
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(
                        Brush.verticalGradient(
                            colors = listOf(
                                KPTheme.background.copy(alpha = 0.25f),
                                KPTheme.background.copy(alpha = 0.5f),
                                KPTheme.background
                            )
                        )
                    )
            )

            Row(
                modifier = Modifier
                    .fillMaxSize()
                    .statusBarsPadding()
                    .padding(horizontal = 28.dp, vertical = 16.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(24.dp)
            ) {
                KPPosterImage(
                    url = posterUrl,
                    cornerRadius = 12.dp,
                    modifier = Modifier
                        .width(146.dp)
                        .height(219.dp)
                        .border(BorderStroke(1.dp, Color.White.copy(alpha = 0.16f)), RoundedCornerShape(12.dp))
                )

                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(
                        text = "ПРОДОЛЖИТЬ ПРОСМОТР",
                        fontSize = 11.sp,
                        fontWeight = FontWeight.ExtraBold,
                        letterSpacing = 1.2.sp,
                        color = KPTheme.accentOrangeLight,
                        modifier = Modifier
                            .background(KPTheme.accentOrange.copy(alpha = 0.2f), RoundedCornerShape(50))
                            .padding(horizontal = 10.dp, vertical = 4.dp)
                    )

                    Text(
                        text = entry.title,
                        fontSize = 28.sp,
                        fontWeight = FontWeight.Black,
                        color = Color.White,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )

                    val meta = if (entry.isSeries) {
                        "Сезон ${entry.season}, Серия ${entry.episode} • ${entry.voiceoverName}"
                    } else {
                        entry.voiceoverName
                    }
                    Text(
                        text = meta,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = Color.White.copy(alpha = 0.9f)
                    )

                    Column(
                        modifier = Modifier.fillMaxWidth(0.85f),
                        verticalArrangement = Arrangement.spacedBy(5.dp)
                    ) {
                        Row(modifier = Modifier.fillMaxWidth()) {
                            Text(
                                text = "Остановились на ${entry.formattedTimecode}",
                                fontSize = 12.sp,
                                color = KPTheme.textSecondary
                            )
                            Spacer(Modifier.weight(1f))
                            Text(
                                text = entry.subtitleText,
                                fontSize = 12.sp,
                                color = KPTheme.textSecondary
                            )
                        }
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(4.dp)
                                .clip(RoundedCornerShape(50))
                                .background(Color.White.copy(alpha = 0.22f))
                        ) {
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth(entry.progress.coerceAtLeast(0.03f))
                                    .height(4.dp)
                                    .clip(RoundedCornerShape(50))
                                    .background(KPTheme.orangeGradient)
                            )
                        }
                    }

                    Row(
                        modifier = Modifier.padding(top = 4.dp),
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        HeroGradientButton(
                            text = "Продолжить",
                            modifier = Modifier.width(220.dp),
                            onClick = onContinue
                        )

                        var listFocused by remember { mutableStateOf(false) }
                        Box(
                            modifier = Modifier
                                .size(48.dp)
                                .kpGlass(CircleShape)
                                .then(if (listFocused) Modifier.border(2.dp, KPTheme.accentOrangeLight, CircleShape) else Modifier)
                                .onFocusChanged { listFocused = it.isFocused }
                                .focusable()
                                .clickable(onClick = onOpenDetail),
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(
                                imageVector = Icons.AutoMirrored.Filled.FormatListBulleted,
                                contentDescription = "Карточка",
                                tint = Color.White
                            )
                        }
                    }
                }
            }
        }
        return
    }

    // Портретный телефон: как на iOS, но с верхним фокусом, чтобы лица не обрезались
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .height(420.dp)
    ) {
        KPPosterImage(
            url = entry.effectiveBackdropURL,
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
                            KPTheme.background.copy(alpha = 0.25f),
                            KPTheme.background.copy(alpha = 0.55f),
                            KPTheme.background
                        )
                    )
                )
        )

        Column(
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Text(
                text = "ПРОДОЛЖИТЬ ПРОСМОТР",
                fontSize = 11.sp,
                fontWeight = FontWeight.ExtraBold,
                letterSpacing = 1.2.sp,
                color = KPTheme.accentOrangeLight,
                modifier = Modifier
                    .background(KPTheme.accentOrange.copy(alpha = 0.18f), RoundedCornerShape(50))
                    .padding(horizontal = 10.dp, vertical = 4.dp)
            )

            Text(
                text = entry.title,
                fontSize = 28.sp,
                fontWeight = FontWeight.Black,
                color = Color.White,
                textAlign = TextAlign.Center,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis
            )

            val meta = if (entry.isSeries) {
                "Сезон ${entry.season}, Серия ${entry.episode} • ${entry.voiceoverName}"
            } else {
                entry.voiceoverName
            }
            Text(
                text = meta,
                fontSize = 12.sp,
                fontWeight = FontWeight.SemiBold,
                color = Color.White.copy(alpha = 0.9f)
            )

            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Row(modifier = Modifier.fillMaxWidth()) {
                    Text(
                        text = "Остановились на ${entry.formattedTimecode}",
                        fontSize = 11.sp,
                        color = KPTheme.textSecondary
                    )
                    Spacer(Modifier.weight(1f))
                    Text(
                        text = entry.subtitleText,
                        fontSize = 11.sp,
                        color = KPTheme.textSecondary
                    )
                }
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(4.dp)
                        .clip(RoundedCornerShape(50))
                        .background(Color.White.copy(alpha = 0.2f))
                ) {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth(entry.progress.coerceAtLeast(0.03f))
                            .height(4.dp)
                            .clip(RoundedCornerShape(50))
                            .background(KPTheme.orangeGradient)
                    )
                }
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                HeroGradientButton(
                    text = "Продолжить",
                    modifier = Modifier.weight(1f),
                    onClick = onContinue
                )

                var listFocused by remember { mutableStateOf(false) }
                Box(
                    modifier = Modifier
                        .size(50.dp)
                        .kpGlass(CircleShape)
                        .then(if (listFocused) Modifier.border(2.dp, KPTheme.accentOrangeLight, CircleShape) else Modifier)
                        .onFocusChanged { listFocused = it.isFocused }
                        .focusable()
                        .clickable(onClick = onOpenDetail),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Filled.FormatListBulleted,
                        contentDescription = "Карточка",
                        tint = Color.White
                    )
                }
            }
        }
    }
}

@Composable
private fun CatalogHeroBanner(
    item: MediaSearchResult,
    isWide: Boolean,
    onOpenDetail: () -> Unit
) {
    if (isWide) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(300.dp)
        ) {
            KPPosterImage(
                url = item.backdropURL ?: item.posterURL,
                cornerRadius = 0.dp,
                alignment = BiasAlignment(0f, -0.3f),
                blurRadius = 22.dp,
                modifier = Modifier.fillMaxSize()
            )
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(KPTheme.background.copy(alpha = 0.62f))
            )
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(
                        Brush.verticalGradient(
                            colors = listOf(
                                KPTheme.background.copy(alpha = 0.25f),
                                KPTheme.background.copy(alpha = 0.55f),
                                KPTheme.background
                            )
                        )
                    )
            )

            Row(
                modifier = Modifier
                    .fillMaxSize()
                    .statusBarsPadding()
                    .padding(horizontal = 28.dp, vertical = 16.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(24.dp)
            ) {
                KPPosterImage(
                    url = item.posterURL ?: item.backdropURL,
                    cornerRadius = 12.dp,
                    modifier = Modifier
                        .width(142.dp)
                        .height(213.dp)
                        .border(BorderStroke(1.dp, Color.White.copy(alpha = 0.16f)), RoundedCornerShape(12.dp))
                )

                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        KPRatingBadge(rating = item.rating, isLarge = true)
                        Text(
                            text = "${item.year} • ${item.genre}",
                            fontSize = 13.sp,
                            fontWeight = FontWeight.Medium,
                            color = Color.White.copy(alpha = 0.85f),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }

                    Text(
                        text = item.title,
                        fontSize = 28.sp,
                        fontWeight = FontWeight.Black,
                        color = Color.White,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )

                    Text(
                        text = item.description,
                        fontSize = 13.sp,
                        color = Color.White.copy(alpha = 0.78f),
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )

                    HeroGradientButton(
                        text = "Смотреть",
                        modifier = Modifier.width(220.dp),
                        onClick = onOpenDetail
                    )
                }
            }
        }
        return
    }

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .height(420.dp)
    ) {
        KPPosterImage(
            url = item.backdropURL ?: item.posterURL,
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
                            KPTheme.background.copy(alpha = 0.25f),
                            KPTheme.background.copy(alpha = 0.65f),
                            KPTheme.background
                        )
                    )
                )
        )

        Column(
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                KPRatingBadge(rating = item.rating, isLarge = true)
                Text(
                    text = "${item.year} • ${item.genre}",
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium,
                    color = Color.White.copy(alpha = 0.85f),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }

            Text(
                text = item.title,
                fontSize = 28.sp,
                fontWeight = FontWeight.Black,
                color = Color.White,
                textAlign = TextAlign.Center,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis
            )

            HeroGradientButton(
                text = "Смотреть",
                modifier = Modifier.width(240.dp),
                onClick = onOpenDetail
            )
        }
    }
}

@Composable
private fun HeroGradientButton(
    text: String,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    var focused by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(50)
    Row(
        modifier = modifier
            .height(48.dp)
            .clip(shape)
            .background(KPTheme.orangeGradient, shape)
            .then(if (focused) Modifier.border(2.5.dp, Color.White, shape) else Modifier)
            .onFocusChanged { focused = it.isFocused }
            .focusable()
            .clickable(onClick = onClick),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(Icons.Filled.PlayArrow, contentDescription = null, tint = Color.White)
        Spacer(Modifier.width(6.dp))
        Text(text = text, fontSize = 16.sp, fontWeight = FontWeight.Bold, color = Color.White)
    }
}

@Composable
private fun HeroSkeleton(height: Dp) {
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .height(height)
            .background(Brush.verticalGradient(listOf(KPTheme.surface, KPTheme.background))),
        contentAlignment = Alignment.Center
    ) {
        CircularProgressIndicator(color = KPTheme.accentOrange, strokeWidth = 3.dp)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ContinueWatchingSection(
    entries: List<WatchHistoryItem>,
    horizontalPadding: Dp,
    onContinue: (WatchHistoryItem) -> Unit,
    onOpenDetail: (WatchHistoryItem) -> Unit
) {
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(
            text = "Вы недавно смотрели",
            fontSize = 19.sp,
            fontWeight = FontWeight.Bold,
            color = Color.White,
            modifier = Modifier.padding(horizontal = horizontalPadding)
        )

        LazyRow(
            contentPadding = PaddingValues(horizontal = horizontalPadding),
            horizontalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            items(entries.distinctBy { it.contentKey }, key = { it.contentKey }) { entry ->
                var showMenu by remember { mutableStateOf(false) }
                var focused by remember { mutableStateOf(false) }

                Box {
                    Column(
                        modifier = Modifier
                            .width(210.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .then(
                                if (focused) Modifier.border(2.dp, KPTheme.accentOrangeLight, RoundedCornerShape(10.dp)) else Modifier
                            )
                            .onFocusChanged { focused = it.isFocused }
                            .focusable()
                            .combinedClickable(
                                onClick = { onContinue(entry) },
                                onLongClick = { showMenu = true }
                            ),
                        verticalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Box(
                            modifier = Modifier
                                .width(210.dp)
                                .height(120.dp)
                        ) {
                            KPPosterImage(
                                url = entry.effectiveBackdropURL,
                                cornerRadius = 10.dp,
                                alignment = BiasAlignment(0f, -0.35f),
                                modifier = Modifier.fillMaxSize()
                            )
                            Box(
                                modifier = Modifier
                                    .align(Alignment.BottomStart)
                                    .fillMaxWidth()
                                    .padding(horizontal = 8.dp, vertical = 8.dp)
                                    .height(3.5.dp)
                                    .clip(RoundedCornerShape(2.dp))
                                    .background(Color.White.copy(alpha = 0.25f))
                            ) {
                                Box(
                                    modifier = Modifier
                                        .fillMaxWidth(entry.progress.coerceAtLeast(0.03f))
                                        .height(3.5.dp)
                                        .background(KPTheme.accentOrange)
                                )
                            }
                        }

                        Text(
                            text = entry.title,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Bold,
                            color = Color.White,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )

                        Text(
                            text = "${entry.subtitleText} • ${entry.voiceoverName}",
                            fontSize = 12.sp,
                            color = KPTheme.textSecondary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }

                    DropdownMenu(
                        expanded = showMenu,
                        onDismissRequest = { showMenu = false },
                        containerColor = KPTheme.surface
                    ) {
                        DropdownMenuItem(
                            text = { Text("Продолжить с ${entry.formattedTimecode}", color = Color.White) },
                            leadingIcon = { Icon(Icons.Filled.PlayArrow, contentDescription = null, tint = KPTheme.accentOrange) },
                            onClick = {
                                showMenu = false
                                onContinue(entry)
                            }
                        )
                        DropdownMenuItem(
                            text = { Text("Открыть карточку", color = Color.White) },
                            leadingIcon = { Icon(Icons.Filled.Info, contentDescription = null, tint = Color.White) },
                            onClick = {
                                showMenu = false
                                onOpenDetail(entry)
                            }
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun CategoryTabPill(
    title: String,
    isSelected: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    val shape = RoundedCornerShape(50)
    var focused by remember { mutableStateOf(false) }
    val base = if (isSelected) {
        Modifier.background(KPTheme.accentOrange, shape)
    } else {
        Modifier.kpGlass(shape)
    }
    Box(
        modifier = modifier
            .clip(shape)
            .then(base)
            .then(if (focused) Modifier.border(2.dp, Color.White, shape) else Modifier)
            .onFocusChanged { focused = it.isFocused }
            .focusable()
            .clickable(onClick = onClick)
            .padding(vertical = 10.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = title,
            fontSize = 14.sp,
            fontWeight = FontWeight.Bold,
            color = if (isSelected) Color.White else KPTheme.textSecondary
        )
    }
}

@Composable
private fun ShelfCarousel(
    shelf: MediaShelf,
    isWide: Boolean,
    onItemClick: (MediaSearchResult) -> Unit
) {
    val cardWidth = if (isWide) 144.dp else 130.dp
    val posterHeight = if (isWide) 216.dp else 195.dp
    val horizontalPad = if (isWide) 28.dp else 16.dp

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(
            text = shelf.title,
            fontSize = 19.sp,
            fontWeight = FontWeight.Bold,
            color = Color.White,
            modifier = Modifier.padding(horizontal = horizontalPad)
        )

        LazyRow(
            contentPadding = PaddingValues(horizontal = horizontalPad),
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            items(shelf.items.distinctBy { it.id }, key = { it.id }) { item ->
                Column(
                    modifier = Modifier
                        .width(cardWidth)
                        .tvFocusableItem(RoundedCornerShape(10.dp), scaleOnFocus = 1.05f) {
                            onItemClick(item)
                        }
                        .padding(2.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Box(
                        modifier = Modifier
                            .width(cardWidth)
                            .height(posterHeight)
                    ) {
                        KPPosterImage(
                            url = item.posterURL,
                            cornerRadius = 10.dp,
                            modifier = Modifier.fillMaxSize()
                        )
                        KPRatingBadge(
                            rating = item.rating,
                            modifier = Modifier
                                .align(Alignment.TopStart)
                                .padding(6.dp)
                        )
                    }

                    Text(
                        text = item.title,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = Color.White,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )

                    Text(
                        text = "${item.year}, ${item.genre}",
                        fontSize = 11.sp,
                        color = KPTheme.textSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
        }
    }
}
