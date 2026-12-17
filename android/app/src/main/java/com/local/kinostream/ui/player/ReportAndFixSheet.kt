package com.local.kinostream.ui.player

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Send
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.local.kinostream.data.MediaSearchResult
import com.local.kinostream.data.MediaSourcePreference
import com.local.kinostream.data.ReportReason
import com.local.kinostream.data.ReportService
import com.local.kinostream.data.UserReportPayload
import com.local.kinostream.services.ResolvedVideo
import com.local.kinostream.ui.theme.KPTheme
import com.local.kinostream.ui.theme.tvFocusableItem
import kotlinx.coroutines.launch
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReportAndFixSheet(
    media: MediaSearchResult,
    season: Int,
    episode: Int,
    voiceover: String,
    activeVideo: ResolvedVideo?,
    currentSourcePreference: MediaSourcePreference,
    currentCustomURL: String?,
    onChangeSource: (MediaSourcePreference) -> Unit,
    onBlockCurrentVideo: () -> Unit,
    onSaveCustomURL: (String?) -> Unit,
    onDismiss: () -> Unit
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val scope = rememberCoroutineScope()

    var selectedTab by remember { mutableIntStateOf(0) }
    var chosenSource by remember(currentSourcePreference) { mutableStateOf(currentSourcePreference) }
    var customURLInput by remember(currentCustomURL) { mutableStateOf(currentCustomURL.orEmpty()) }

    var selectedReason by remember { mutableStateOf(ReportReason.WRONG_VERSION) }
    var commentText by remember { mutableStateOf("") }
    var isSending by remember { mutableStateOf(false) }
    var statusMessage by remember { mutableStateOf<String?>(null) }
    var isError by remember { mutableStateOf(false) }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = KPTheme.background,
        contentColor = Color.White
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = "Модерация видео",
                    fontSize = 18.sp,
                    fontWeight = FontWeight.Bold,
                    color = Color.White
                )
                TextButton(onClick = onDismiss) {
                    Text("Готово", color = KPTheme.accentOrangeLight, fontWeight = FontWeight.Bold)
                }
            }

            // Segmented tabs
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(KPTheme.surface, RoundedCornerShape(12.dp))
                    .padding(4.dp),
                horizontalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                listOf("Исправить самому", "Отправить репорт").forEachIndexed { idx, label ->
                    val selected = selectedTab == idx
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .tvFocusableItem(RoundedCornerShape(10.dp), scaleOnFocus = 1.02f) {
                                selectedTab = idx
                            }
                            .background(
                                if (selected) KPTheme.surfaceElevated else Color.Transparent,
                                RoundedCornerShape(10.dp)
                            )
                            .padding(vertical = 10.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            text = label,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = if (selected) Color.White else KPTheme.textSecondary
                        )
                    }
                }
            }

            if (selectedTab == 0) {
                // Вкладка 1: Исправить самому
                if (activeVideo != null) {
                    SheetSection(title = "ТЕКУЩЕЕ ВИДЕО") {
                        Text(
                            text = activeVideo.title,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Bold,
                            color = Color.White
                        )
                        Spacer(Modifier.height(4.dp))
                        Text(
                            text = "${activeVideo.sourceName} • ${activeVideo.formattedDuration}",
                            fontSize = 12.sp,
                            color = KPTheme.textSecondary
                        )
                        Spacer(Modifier.height(10.dp))
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .tvFocusableItem(RoundedCornerShape(10.dp), scaleOnFocus = 1.01f) {
                                    onBlockCurrentVideo()
                                    onDismiss()
                                }
                                .background(Color(0x26FF3B30), RoundedCornerShape(10.dp))
                                .padding(horizontal = 12.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Icon(Icons.Filled.VisibilityOff, contentDescription = null, tint = Color(0xFFFF453A), modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(8.dp))
                            Text(
                                text = "Скрыть это видео и включить следующее",
                                color = Color(0xFFFF453A),
                                fontSize = 14.sp,
                                fontWeight = FontWeight.Medium
                            )
                        }
                    }
                }

                SheetSection(
                    title = "ИСТОЧНИК",
                    footer = "Выбор запомнится для всего сериала «${media.title}». Чтобы работал VK Видео, укажите VK-токен в Настройках."
                ) {
                    MediaSourcePreference.entries.forEach { pref ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .tvFocusableItem(RoundedCornerShape(8.dp), scaleOnFocus = 1.01f) {
                                    chosenSource = pref
                                    onChangeSource(pref)
                                }
                                .padding(vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            RadioButton(
                                selected = chosenSource == pref,
                                onClick = {
                                    chosenSource = pref
                                    onChangeSource(pref)
                                },
                                colors = RadioButtonDefaults.colors(
                                    selectedColor = KPTheme.accentOrange,
                                    unselectedColor = KPTheme.textSecondary
                                )
                            )
                            Text(text = pref.title, color = Color.White, fontSize = 14.sp)
                        }
                    }
                }

                val epLabel = if (media.isSeries) "С$season Э$episode" else "фильм"
                SheetSection(
                    title = "РУЧНАЯ ССЫЛКА НА $epLabel",
                    footer = "Можно вставить обычную ссылку из VK Видео (vkvideo.ru/video...) или RuTube — приложение само откроет её в плеере и запомнит."
                ) {
                    OutlinedTextField(
                        value = customURLInput,
                        onValueChange = { customURLInput = it },
                        placeholder = { Text("Ссылка VK, RuTube или .m3u8/.mp4", color = KPTheme.textSecondary, fontSize = 13.sp) },
                        singleLine = true,
                        colors = darkTextFieldColors(),
                        modifier = Modifier.fillMaxWidth()
                    )
                    Spacer(Modifier.height(10.dp))
                    Button(
                        onClick = {
                            val clean = customURLInput.trim()
                            onSaveCustomURL(clean.ifEmpty { null })
                            onDismiss()
                        },
                        colors = ButtonDefaults.buttonColors(containerColor = KPTheme.accentOrange),
                        shape = RoundedCornerShape(10.dp),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text("Сохранить и запустить эту ссылку", fontWeight = FontWeight.Bold, color = Color.White)
                    }
                    if (currentCustomURL != null) {
                        Spacer(Modifier.height(6.dp))
                        TextButton(
                            onClick = {
                                customURLInput = ""
                                onSaveCustomURL(null)
                                onDismiss()
                            },
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Text("Сбросить ручную ссылку", color = Color(0xFFFF453A))
                        }
                    }
                }
            } else {
                // Вкладка 2: Отправить репорт
                SheetSection(title = "ЧТО ПОШЛО НЕ ТАК?") {
                    ReportReason.entries.forEach { reason ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .tvFocusableItem(RoundedCornerShape(8.dp), scaleOnFocus = 1.01f) {
                                    selectedReason = reason
                                }
                                .padding(vertical = 8.dp, horizontal = 4.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                text = reason.title,
                                color = Color.White,
                                fontSize = 14.sp,
                                modifier = Modifier.weight(1f)
                            )
                            if (selectedReason == reason) {
                                Icon(
                                    Icons.Filled.CheckCircle,
                                    contentDescription = null,
                                    tint = KPTheme.accentOrange,
                                    modifier = Modifier.size(20.dp)
                                )
                            }
                        }
                    }
                }

                SheetSection(title = "КОММЕНТАРИЙ (НЕОБЯЗАТЕЛЬНО)") {
                    OutlinedTextField(
                        value = commentText,
                        onValueChange = { commentText = it },
                        placeholder = {
                            Text("Например: открылись русские Бесстыжие вместо США", color = KPTheme.textSecondary, fontSize = 13.sp)
                        },
                        minLines = 2,
                        maxLines = 4,
                        colors = darkTextFieldColors(),
                        modifier = Modifier.fillMaxWidth()
                    )
                }

                Button(
                    onClick = {
                        scope.launch {
                            isSending = true
                            statusMessage = null
                            isError = false
                            val sdf = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US).apply {
                                timeZone = TimeZone.getTimeZone("UTC")
                            }
                            val payload = UserReportPayload(
                                mediaTitle = media.title,
                                originalTitle = media.originalTitle,
                                year = media.year,
                                isSeries = media.isSeries,
                                season = season,
                                episode = episode,
                                voiceover = voiceover,
                                reason = selectedReason.title,
                                comment = commentText.trim(),
                                currentSource = activeVideo?.sourceName ?: currentSourcePreference.title,
                                badVideoId = activeVideo?.id.orEmpty(),
                                badVideoTitle = activeVideo?.title.orEmpty(),
                                badVideoURL = activeVideo?.embedURL.orEmpty(),
                                timestamp = sdf.format(Date())
                            )
                            runCatching { ReportService.sendToGitHub(payload) }
                                .onSuccess {
                                    statusMessage = it
                                    isError = false
                                }
                                .onFailure {
                                    statusMessage = it.message ?: "Ошибка отправки"
                                    isError = true
                                }
                            isSending = false
                        }
                    },
                    enabled = !isSending,
                    colors = ButtonDefaults.buttonColors(containerColor = KPTheme.accentOrange),
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(48.dp)
                ) {
                    if (isSending) {
                        CircularProgressIndicator(color = Color.White, strokeWidth = 2.dp, modifier = Modifier.size(20.dp))
                    } else {
                        Icon(Icons.Filled.Send, contentDescription = null, tint = Color.White, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(8.dp))
                        Text("Отправить репорт", fontWeight = FontWeight.Bold, color = Color.White)
                    }
                }

                if (statusMessage != null) {
                    Text(
                        text = statusMessage.orEmpty(),
                        fontSize = 12.sp,
                        color = if (isError) Color(0xFFFF453A) else Color(0xFF34C759)
                    )
                }
            }
        }
    }
}

@Composable
private fun SheetSection(
    title: String,
    footer: String? = null,
    content: @Composable () -> Unit
) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(
            text = title,
            fontSize = 11.sp,
            fontWeight = FontWeight.Bold,
            color = KPTheme.textSecondary,
            modifier = Modifier.padding(horizontal = 4.dp)
        )
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .background(KPTheme.surface, RoundedCornerShape(12.dp))
                .padding(14.dp)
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
fun darkTextFieldColors() = OutlinedTextFieldDefaults.colors(
    focusedTextColor = Color.White,
    unfocusedTextColor = Color.White,
    focusedContainerColor = KPTheme.surfaceElevated,
    unfocusedContainerColor = KPTheme.surfaceElevated,
    focusedBorderColor = KPTheme.accentOrange,
    unfocusedBorderColor = Color.White.copy(alpha = 0.12f),
    cursorColor = KPTheme.accentOrange
)
