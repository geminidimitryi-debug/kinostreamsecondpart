package com.local.kinostream.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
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
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Cancel
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Keyboard
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.local.kinostream.data.MediaSearchResult
import com.local.kinostream.data.SearchHistoryStore
import com.local.kinostream.services.SearchAggregator
import com.local.kinostream.ui.components.TvOnScreenKeyboard
import com.local.kinostream.ui.components.rememberIsTvDevice
import com.local.kinostream.ui.components.rememberIsWideScreen
import com.local.kinostream.ui.theme.KPPosterImage
import com.local.kinostream.ui.theme.KPRatingBadge
import com.local.kinostream.ui.theme.KPTheme
import com.local.kinostream.ui.theme.kpGlass
import com.local.kinostream.ui.theme.kpGlassAccent
import com.local.kinostream.ui.theme.kpGlassCard
import com.local.kinostream.ui.theme.tvFocusableItem
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SearchScreen(
    onOpenDetail: (MediaSearchResult) -> Unit,
    bottomPadding: Dp = 96.dp
) {
    val isTv = rememberIsWideScreen()
    val isTvDevice = rememberIsTvDevice()
    val scope = rememberCoroutineScope()
    val keyboardController = LocalSoftwareKeyboardController.current

    var query by remember { mutableStateOf("") }
    var selectedFilter by remember { mutableStateOf("Все") }
    var searchHistory by remember { mutableStateOf(SearchHistoryStore.load()) }
    var debounceJob by remember { mutableStateOf<Job?>(null) }
    var showTvKeyboard by remember { mutableStateOf(isTvDevice) }

    val filterTabs = remember { listOf("Все", "Фильмы", "Сериалы", "Аниме") }
    val quickSuggestions = remember {
        listOf(
            "ДжоДжо", "Бесстыжие", "Во все тяжкие",
            "Интерстеллар", "Атака титанов", "Человек-бензопила"
        )
    }

    val trimmedQuery = query.trim()
    val filteredResults = if (selectedFilter == "Все") {
        SearchAggregator.results
    } else {
        SearchAggregator.results.filter { it.providerName == selectedFilter }
    }

    fun runImmediateSearch(text: String, saveToHistory: Boolean) {
        debounceJob?.cancel()
        val cleaned = text.trim()
        if (cleaned.isEmpty()) return
        if (saveToHistory) {
            searchHistory = SearchHistoryStore.add(cleaned)
        }
        debounceJob = scope.launch {
            SearchAggregator.searchAll(cleaned)
        }
    }

    LaunchedEffect(query) {
        debounceJob?.cancel()
        val cleaned = query.trim()
        if (cleaned.length < 2) {
            if (cleaned.isEmpty()) {
                SearchAggregator.results = emptyList()
                SearchAggregator.isSearching = false
            }
            return@LaunchedEffect
        }
        debounceJob = launch {
            delay(320)
            SearchAggregator.searchAll(cleaned)
        }
    }

    val hPad = if (isTv) 28.dp else 16.dp

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(KPTheme.background)
            .statusBarsPadding()
    ) {
        Text(
            text = "Поиск",
            fontSize = 30.sp,
            fontWeight = FontWeight.Bold,
            color = Color.White,
            modifier = Modifier.padding(horizontal = hPad, vertical = 12.dp)
        )

        // Строка поиска + кнопки «RU/EN» (встроенная клавиатура) и «Поиск» для пульта TV
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = hPad)
                .padding(bottom = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                modifier = Modifier
                    .weight(1f)
                    .kpGlassCard(RoundedCornerShape(14.dp))
                    .padding(horizontal = 14.dp, vertical = 11.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Icon(Icons.Filled.Search, contentDescription = null, tint = KPTheme.textSecondary)

                Box(modifier = Modifier.weight(1f)) {
                    if (query.isEmpty()) {
                        Text(
                            text = "Фильм, сериал или аниме",
                            color = KPTheme.textSecondary,
                            fontSize = 15.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    BasicTextField(
                        value = query,
                        onValueChange = { query = it },
                        singleLine = true,
                        textStyle = TextStyle(color = Color.White, fontSize = 15.sp),
                        cursorBrush = SolidColor(KPTheme.accentOrange),
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                        keyboardActions = KeyboardActions(
                            onSearch = {
                                keyboardController?.hide()
                                showTvKeyboard = false
                                runImmediateSearch(trimmedQuery, saveToHistory = true)
                            }
                        ),
                        modifier = Modifier
                            .fillMaxWidth()
                            .onFocusChanged { state ->
                                if (state.isFocused && isTvDevice) {
                                    keyboardController?.hide()
                                    showTvKeyboard = true
                                }
                            }
                    )
                }

                if (query.isNotEmpty()) {
                    var clearFocused by remember { mutableStateOf(false) }
                    Icon(
                        imageVector = Icons.Filled.Cancel,
                        contentDescription = "Очистить",
                        tint = if (clearFocused) Color.White else KPTheme.textSecondary,
                        modifier = Modifier
                            .size(24.dp)
                            .clip(CircleShape)
                            .then(if (clearFocused) Modifier.border(1.5.dp, KPTheme.accentOrangeLight, CircleShape) else Modifier)
                            .onFocusChanged { clearFocused = it.isFocused }
                            .clickable {
                                debounceJob?.cancel()
                                query = ""
                                SearchAggregator.results = emptyList()
                                SearchAggregator.isSearching = false
                            }
                    )
                }
            }

            // Кнопка открытия встроенной русской/английской клавиатуры для Android TV
            var kbFocused by remember { mutableStateOf(false) }
            val kbShape = RoundedCornerShape(14.dp)
            Row(
                modifier = Modifier
                    .height(46.dp)
                    .clip(kbShape)
                    .then(if (showTvKeyboard) Modifier.kpGlassAccent(kbShape) else Modifier.kpGlass(kbShape))
                    .then(if (kbFocused) Modifier.border(2.dp, Color.White, kbShape) else Modifier)
                    .onFocusChanged { kbFocused = it.isFocused }
                    .clickable {
                        keyboardController?.hide()
                        showTvKeyboard = !showTvKeyboard
                    }
                    .padding(horizontal = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp)
            ) {
                Icon(Icons.Filled.Keyboard, contentDescription = "Клавиатура РУС/ENG", tint = Color.White, modifier = Modifier.size(18.dp))
                if (isTv) {
                    Text("РУС/EN", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                }
            }

            // Явная кнопка «Поиск» — удобно нажимается пультом (ОК)
            var searchBtnFocused by remember { mutableStateOf(false) }
            val searchShape = RoundedCornerShape(14.dp)
            Box(
                modifier = Modifier
                    .height(46.dp)
                    .clip(searchShape)
                    .background(KPTheme.orangeGradient, searchShape)
                    .border(
                        width = if (searchBtnFocused) 2.5.dp else 1.dp,
                        color = if (searchBtnFocused) Color.White else Color.White.copy(alpha = 0.24f),
                        shape = searchShape
                    )
                    .onFocusChanged { searchBtnFocused = it.isFocused }
                    .clickable {
                        keyboardController?.hide()
                        showTvKeyboard = false
                        runImmediateSearch(trimmedQuery, saveToHistory = true)
                    }
                    .padding(horizontal = 18.dp),
                contentAlignment = Alignment.Center
            ) {
                Text("Поиск", color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.Bold)
            }
        }

        // Встроенная экранная клавиатура РУС / ENG / 123 (для пультов Android TV)
        if (showTvKeyboard) {
            TvOnScreenKeyboard(
                onChar = { ch -> query += ch },
                onBackspace = { if (query.isNotEmpty()) query = query.dropLast(1) },
                onClear = {
                    debounceJob?.cancel()
                    query = ""
                    SearchAggregator.results = emptyList()
                    SearchAggregator.isSearching = false
                },
                onSearch = {
                    keyboardController?.hide()
                    showTvKeyboard = false
                    runImmediateSearch(trimmedQuery, saveToHistory = true)
                },
                onHide = { showTvKeyboard = false },
                modifier = Modifier
                    .padding(horizontal = hPad)
                    .padding(bottom = 12.dp)
            )
        }

        if (trimmedQuery.isEmpty()) {
            LazyColumn(
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(start = hPad, end = hPad, top = 4.dp, bottom = bottomPadding),
                verticalArrangement = Arrangement.spacedBy(22.dp)
            ) {
                if (searchHistory.isNotEmpty()) {
                    item(key = "history_header") {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text("Вы искали ранее", fontSize = 17.sp, fontWeight = FontWeight.Bold, color = Color.White)
                            Text(
                                text = "Очистить",
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Bold,
                                color = KPTheme.accentOrangeLight,
                                modifier = Modifier
                                    .clip(RoundedCornerShape(8.dp))
                                    .clickable {
                                        searchHistory = emptyList()
                                        SearchHistoryStore.clear()
                                    }
                                    .padding(horizontal = 8.dp, vertical = 4.dp)
                            )
                        }
                    }

                    items(searchHistory, key = { "hist_$it" }) { term ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .tvFocusableItem(RoundedCornerShape(10.dp), scaleOnFocus = 1.01f) {
                                    query = term
                                    runImmediateSearch(term, saveToHistory = true)
                                }
                                .kpGlassCard(RoundedCornerShape(12.dp))
                                .padding(horizontal = 14.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Icon(Icons.Filled.History, contentDescription = null, tint = KPTheme.textSecondary, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(10.dp))
                            Text(term, color = Color.White, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                            Icon(
                                imageVector = Icons.Filled.Close,
                                contentDescription = "Удалить",
                                tint = KPTheme.textSecondary,
                                modifier = Modifier
                                    .size(22.dp)
                                    .clip(CircleShape)
                                    .clickable { searchHistory = SearchHistoryStore.remove(term) }
                                    .padding(3.dp)
                            )
                        }
                    }
                }

                item(key = "suggestions") {
                    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Text("Популярные запросы", fontSize = 17.sp, fontWeight = FontWeight.Bold, color = Color.White)
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            quickSuggestions.forEach { suggestion ->
                                Box(
                                    modifier = Modifier
                                        .tvFocusableItem(RoundedCornerShape(50), scaleOnFocus = 1.03f) {
                                            query = suggestion
                                            runImmediateSearch(suggestion, saveToHistory = true)
                                        }
                                        .background(KPTheme.surface, RoundedCornerShape(50))
                                        .padding(horizontal = 14.dp, vertical = 10.dp)
                                ) {
                                    Text(
                                        text = suggestion,
                                        fontSize = 13.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        color = Color.White,
                                        maxLines = 1
                                    )
                                }
                            }
                        }
                    }
                }
            }
        } else {
            // Вкладки фильтрации результатов
            LazyRow(
                contentPadding = PaddingValues(horizontal = hPad),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.padding(bottom = 10.dp)
            ) {
                items(filterTabs, key = { it }) { tab ->
                    val isSelected = selectedFilter == tab
                    val shape = RoundedCornerShape(50)
                    var focused by remember { mutableStateOf(false) }
                    val bgModifier = if (isSelected) Modifier.background(KPTheme.accentOrange, shape) else Modifier.kpGlass(shape)
                    Box(
                        modifier = Modifier
                            .clip(shape)
                            .then(bgModifier)
                            .then(if (focused) Modifier.border(2.dp, Color.White, shape) else Modifier)
                            .onFocusChanged { focused = it.isFocused }
                            .clickable { selectedFilter = tab }
                            .padding(horizontal = 14.dp, vertical = 7.dp)
                    ) {
                        Text(
                            text = tab,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Bold,
                            color = if (isSelected) Color.White else KPTheme.textSecondary
                        )
                    }
                }
            }

            when {
                SearchAggregator.isSearching && filteredResults.isEmpty() -> {
                    Column(
                        modifier = Modifier.fillMaxSize(),
                        verticalArrangement = Arrangement.Center,
                        horizontalAlignment = Alignment.CenterHorizontally
                    ) {
                        CircularProgressIndicator(color = KPTheme.accentOrange, strokeWidth = 3.dp)
                        Spacer(Modifier.height(12.dp))
                        Text("Ищем «$trimmedQuery»...", fontSize = 13.sp, color = KPTheme.textSecondary)
                    }
                }
                filteredResults.isEmpty() -> {
                    Column(
                        modifier = Modifier.fillMaxSize().padding(horizontal = 24.dp),
                        verticalArrangement = Arrangement.Center,
                        horizontalAlignment = Alignment.CenterHorizontally
                    ) {
                        Icon(
                            Icons.Filled.Search,
                            contentDescription = null,
                            tint = KPTheme.textSecondary.copy(alpha = 0.5f),
                            modifier = Modifier.size(40.dp)
                        )
                        Spacer(Modifier.height(10.dp))
                        Text("Ничего не найдено", fontSize = 17.sp, fontWeight = FontWeight.Bold, color = Color.White)
                        Spacer(Modifier.height(4.dp))
                        Text(
                            "Попробуйте изменить запрос или выбрать вкладку «Все».",
                            fontSize = 12.sp,
                            color = KPTheme.textSecondary
                        )
                    }
                }
                else -> {
                    LazyColumn(
                        modifier = Modifier.fillMaxSize(),
                        contentPadding = PaddingValues(start = hPad, end = hPad, bottom = bottomPadding),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        if (SearchAggregator.isSearching) {
                            item(key = "loading_more") {
                                Row(
                                    modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
                                    horizontalArrangement = Arrangement.Center,
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    CircularProgressIndicator(
                                        color = KPTheme.accentOrange,
                                        strokeWidth = 2.dp,
                                        modifier = Modifier.size(16.dp)
                                    )
                                    Spacer(Modifier.width(8.dp))
                                    Text("Догружаем остальные результаты...", fontSize = 11.sp, color = KPTheme.textSecondary)
                                }
                            }
                        }

                        items(filteredResults.distinctBy { it.id }, key = { it.id }) { item ->
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .tvFocusableItem(RoundedCornerShape(12.dp), scaleOnFocus = 1.01f) {
                                        searchHistory = SearchHistoryStore.add(item.title)
                                        onOpenDetail(item)
                                    }
                                    .background(KPTheme.surface, RoundedCornerShape(12.dp))
                                    .padding(10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(12.dp)
                            ) {
                                KPPosterImage(
                                    url = item.posterURL,
                                    cornerRadius = 8.dp,
                                    modifier = Modifier.width(58.dp).height(84.dp)
                                )

                                Column(
                                    modifier = Modifier.weight(1f),
                                    verticalArrangement = Arrangement.spacedBy(5.dp)
                                ) {
                                    Text(
                                        text = item.title,
                                        fontSize = 14.sp,
                                        fontWeight = FontWeight.Bold,
                                        color = Color.White,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis
                                    )

                                    Row(
                                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        Text(
                                            text = item.providerName,
                                            fontSize = 11.sp,
                                            fontWeight = FontWeight.Bold,
                                            color = KPTheme.accentOrangeLight,
                                            modifier = Modifier
                                                .background(KPTheme.accentOrange.copy(alpha = 0.18f), RoundedCornerShape(50))
                                                .padding(horizontal = 7.dp, vertical = 2.dp)
                                        )
                                        Text(item.year, fontSize = 12.sp, color = KPTheme.textSecondary)
                                        KPRatingBadge(rating = item.rating)
                                    }

                                    Text(
                                        text = item.genre,
                                        fontSize = 11.sp,
                                        color = KPTheme.textSecondary,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }

                                Icon(
                                    Icons.AutoMirrored.Filled.KeyboardArrowRight,
                                    contentDescription = null,
                                    tint = KPTheme.textSecondary.copy(alpha = 0.6f)
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}
