package com.local.kinostream.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Remove
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.local.kinostream.data.MediaSourcePreference
import com.local.kinostream.data.PlayerSettings
import com.local.kinostream.services.SearchAggregator
import com.local.kinostream.ui.components.rememberIsWideScreen
import com.local.kinostream.ui.player.darkTextFieldColors
import com.local.kinostream.ui.theme.KPTheme
import com.local.kinostream.ui.theme.tvFocusableItem
import kotlinx.coroutines.launch

@Composable
fun SettingsScreen(
    bottomPadding: Dp = 96.dp
) {
    val isTv = rememberIsWideScreen()
    val scope = rememberCoroutineScope()
    var savedHint by remember { mutableStateOf(false) }
    val hPad = if (isTv) 28.dp else 16.dp

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(KPTheme.background)
            .statusBarsPadding()
    ) {
        Text(
            text = "Настройки",
            fontSize = 30.sp,
            fontWeight = FontWeight.Bold,
            color = Color.White,
            modifier = Modifier.padding(horizontal = hPad, vertical = 12.dp)
        )

        LazyColumn(
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(start = hPad, end = hPad, bottom = bottomPadding),
            verticalArrangement = Arrangement.spacedBy(20.dp)
        ) {
            // 1. Источники видео
            item(key = "sources") {
                SettingsSection(
                    header = "ИСТОЧНИКИ ВИДЕО",
                    footer = "Для «Бесстыжих», «Декстера» (все сезоны) и «Слово пацана» уже встроены рабочие источники. При желании шаблон можно заменить ссылкой с {season} и {episode}."
                ) {
                    Text(
                        text = "Источник по умолчанию",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = KPTheme.textSecondary
                    )
                    MediaSourcePreference.entries.forEach { pref ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .tvFocusableItem(RoundedCornerShape(8.dp), scaleOnFocus = 1.01f) {
                                    PlayerSettings.defaultSource = pref
                                }
                                .padding(vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            RadioButton(
                                selected = PlayerSettings.defaultSource == pref,
                                onClick = { PlayerSettings.defaultSource = pref },
                                colors = RadioButtonDefaults.colors(
                                    selectedColor = KPTheme.accentOrange,
                                    unselectedColor = KPTheme.textSecondary
                                )
                            )
                            Text(pref.title, color = Color.White, fontSize = 14.sp)
                        }
                    }

                    SettingsInputField(
                        label = "VK Access Token (необязательно)",
                        value = PlayerSettings.vkAccessToken,
                        onValueChange = { PlayerSettings.updateVkAccessToken(it) },
                        isSecret = true
                    )
                    SettingsInputField(
                        label = "Kodik Token (все озвучки аниме)",
                        value = PlayerSettings.kodikApiToken,
                        onValueChange = { PlayerSettings.updateKodikApiToken(it) },
                        isSecret = true
                    )
                    SettingsInputField(
                        label = "Сайт для «Бесстыжих» ({season}, {episode})",
                        value = PlayerSettings.shamelessSiteTemplate,
                        onValueChange = { PlayerSettings.updateShamelessSiteTemplate(it) }
                    )
                    SettingsInputField(
                        label = "Сайт для «Декстера» ({season}, {episode})",
                        value = PlayerSettings.dexterSiteTemplate,
                        onValueChange = { PlayerSettings.updateDexterSiteTemplate(it) }
                    )
                }
            }

            // 2. Заставки (Интро)
            item(key = "intro") {
                SettingsSection(header = "ЗАСТАВКИ (ИНТРО)") {
                    SettingsToggleRow(
                        title = "Показывать «Пропустить заставку»",
                        checked = PlayerSettings.skipIntroEnabled,
                        onCheckedChange = { PlayerSettings.updateSkipIntroEnabled(it) }
                    )

                    if (PlayerSettings.skipIntroEnabled) {
                        SettingsToggleRow(
                            title = "Автопропуск заставки",
                            checked = PlayerSettings.autoSkipIntro,
                            onCheckedChange = { PlayerSettings.updateAutoSkipIntro(it) }
                        )

                        SettingsStepperRow(
                            title = "Длительность заставки: ${PlayerSettings.introDurationSeconds} сек",
                            onDecrement = { PlayerSettings.updateIntroDurationSeconds(PlayerSettings.introDurationSeconds - 5) },
                            onIncrement = { PlayerSettings.updateIntroDurationSeconds(PlayerSettings.introDurationSeconds + 5) }
                        )

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Text("Быстрый выбор:", fontSize = 12.sp, color = KPTheme.textSecondary)
                            Spacer(Modifier.weight(1f))
                            PresetChip("60с", 60, PlayerSettings.introDurationSeconds) {
                                PlayerSettings.updateIntroDurationSeconds(60)
                            }
                            PresetChip("85с (Аниме)", 85, PlayerSettings.introDurationSeconds) {
                                PlayerSettings.updateIntroDurationSeconds(85)
                            }
                            PresetChip("90с", 90, PlayerSettings.introDurationSeconds) {
                                PlayerSettings.updateIntroDurationSeconds(90)
                            }
                        }
                    }
                }
            }

            // 3. Концовки и следующая серия
            item(key = "outro") {
                SettingsSection(header = "КОНЦОВКИ И СЛЕДУЮЩАЯ СЕРИЯ") {
                    SettingsToggleRow(
                        title = "Пропуск концовок (титров)",
                        checked = PlayerSettings.skipOutroEnabled,
                        onCheckedChange = { PlayerSettings.updateSkipOutroEnabled(it) }
                    )

                    SettingsToggleRow(
                        title = "Автопереход на следующую серию",
                        checked = PlayerSettings.autoPlayNextEpisode,
                        onCheckedChange = { PlayerSettings.updateAutoPlayNextEpisode(it) }
                    )

                    if (PlayerSettings.skipOutroEnabled) {
                        SettingsStepperRow(
                            title = "Титры начинаются за: ${PlayerSettings.outroDurationSeconds} сек",
                            onDecrement = { PlayerSettings.updateOutroDurationSeconds(PlayerSettings.outroDurationSeconds - 5) },
                            onIncrement = { PlayerSettings.updateOutroDurationSeconds(PlayerSettings.outroDurationSeconds + 5) }
                        )

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Text("Быстрый выбор:", fontSize = 12.sp, color = KPTheme.textSecondary)
                            Spacer(Modifier.weight(1f))
                            PresetChip("45с", 45, PlayerSettings.outroDurationSeconds) {
                                PlayerSettings.updateOutroDurationSeconds(45)
                            }
                            PresetChip("90с (Аниме)", 90, PlayerSettings.outroDurationSeconds) {
                                PlayerSettings.updateOutroDurationSeconds(90)
                            }
                            PresetChip("120с", 120, PlayerSettings.outroDurationSeconds) {
                                PlayerSettings.updateOutroDurationSeconds(120)
                            }
                        }
                    }
                }
            }

            // 4. Каталог фильмов и сериалов
            item(key = "catalog") {
                SettingsSection(
                    header = "КАТАЛОГ ФИЛЬМОВ И СЕРИАЛОВ",
                    footer = "Бесплатный ключ с kinopoiskapiunofficial.tech открывает все русские и зарубежные фильмы, сериалы и чёткие обложки без VPN."
                ) {
                    SettingsInputField(
                        label = "API-ключ Kinopoisk Unofficial (без VPN)",
                        value = PlayerSettings.kinopoiskApiKey,
                        onValueChange = { PlayerSettings.updateKinopoiskApiKey(it) },
                        isSecret = true
                    )
                    SettingsInputField(
                        label = "API-ключ TMDB v3 (необязательно)",
                        value = PlayerSettings.tmdbApiKey,
                        onValueChange = { PlayerSettings.updateTmdbApiKey(it) }
                    )

                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .tvFocusableItem(RoundedCornerShape(10.dp), scaleOnFocus = 1.01f) {
                                savedHint = true
                                scope.launch {
                                    SearchAggregator.reloadAllCategories()
                                }
                            }
                            .background(KPTheme.surfaceElevated, RoundedCornerShape(10.dp))
                            .padding(horizontal = 14.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = if (savedHint) "Каталог обновлён" else "Применить и обновить каталог",
                            color = KPTheme.accentOrangeLight,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.weight(1f)
                        )
                        Icon(Icons.Filled.Refresh, contentDescription = null, tint = KPTheme.accentOrange)
                    }
                }
            }
        }
    }
}

@Composable
private fun SettingsSection(
    header: String,
    footer: String? = null,
    content: @Composable () -> Unit
) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(
            text = header,
            fontSize = 11.sp,
            fontWeight = FontWeight.Bold,
            color = KPTheme.textSecondary,
            modifier = Modifier.padding(horizontal = 4.dp)
        )
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .background(KPTheme.surface, RoundedCornerShape(12.dp))
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            content()
        }
        if (footer != null) {
            Text(
                text = footer,
                fontSize = 11.sp,
                color = KPTheme.textSecondary,
                modifier = Modifier.padding(horizontal = 4.dp)
            )
        }
    }
}

@Composable
private fun SettingsInputField(
    label: String,
    value: String,
    onValueChange: (String) -> Unit,
    isSecret: Boolean = false
) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(label, fontSize = 12.sp, color = KPTheme.textSecondary)
        OutlinedTextField(
            value = value,
            onValueChange = onValueChange,
            singleLine = true,
            visualTransformation = if (isSecret) PasswordVisualTransformation() else androidx.compose.ui.text.input.VisualTransformation.None,
            colors = darkTextFieldColors(),
            modifier = Modifier.fillMaxWidth()
        )
    }
}

@Composable
private fun SettingsToggleRow(
    title: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .tvFocusableItem(RoundedCornerShape(8.dp), scaleOnFocus = 1.01f) {
                onCheckedChange(!checked)
            }
            .padding(vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(title, color = Color.White, fontSize = 14.sp, modifier = Modifier.weight(1f))
        Switch(
            checked = checked,
            onCheckedChange = onCheckedChange,
            colors = SwitchDefaults.colors(
                checkedThumbColor = Color.White,
                checkedTrackColor = KPTheme.accentOrange,
                uncheckedThumbColor = Color.White,
                uncheckedTrackColor = KPTheme.surfaceElevated
            )
        )
    }
}

@Composable
private fun SettingsStepperRow(
    title: String,
    onDecrement: () -> Unit,
    onIncrement: () -> Unit
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(title, color = Color.White, fontSize = 14.sp, modifier = Modifier.weight(1f))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Box(
                modifier = Modifier
                    .size(34.dp)
                    .tvFocusableItem(CircleShape, scaleOnFocus = 1.08f, onClick = onDecrement)
                    .background(KPTheme.surfaceElevated, CircleShape),
                contentAlignment = Alignment.Center
            ) {
                Icon(Icons.Filled.Remove, contentDescription = "Меньше", tint = Color.White, modifier = Modifier.size(18.dp))
            }
            Box(
                modifier = Modifier
                    .size(34.dp)
                    .tvFocusableItem(CircleShape, scaleOnFocus = 1.08f, onClick = onIncrement)
                    .background(KPTheme.surfaceElevated, CircleShape),
                contentAlignment = Alignment.Center
            ) {
                Icon(Icons.Filled.Add, contentDescription = "Больше", tint = Color.White, modifier = Modifier.size(18.dp))
            }
        }
    }
}

@Composable
private fun PresetChip(
    title: String,
    value: Int,
    current: Int,
    onClick: () -> Unit
) {
    val selected = value == current
    Box(
        modifier = Modifier
            .tvFocusableItem(RoundedCornerShape(50), scaleOnFocus = 1.05f, onClick = onClick)
            .background(if (selected) KPTheme.accentOrange else KPTheme.surfaceElevated, RoundedCornerShape(50))
            .padding(horizontal = 10.dp, vertical = 5.dp)
    ) {
        Text(
            text = title,
            fontSize = 12.sp,
            fontWeight = FontWeight.SemiBold,
            color = if (selected) Color.White else KPTheme.textSecondary
        )
    }
}
