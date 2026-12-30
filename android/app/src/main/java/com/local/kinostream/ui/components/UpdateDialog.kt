package com.local.kinostream.ui.components

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.SystemUpdate
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.local.kinostream.services.AppUpdateInfo
import com.local.kinostream.services.AppUpdater
import com.local.kinostream.ui.theme.KPTheme
import com.local.kinostream.ui.theme.kpGlass
import com.local.kinostream.ui.theme.kpGlassCard
import kotlinx.coroutines.launch
import java.io.File

@Composable
fun AppUpdateDialog(
    update: AppUpdateInfo,
    onDismiss: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val primaryFocus = remember { FocusRequester() }

    var isDownloading by remember { mutableStateOf(false) }
    var progress by remember { mutableFloatStateOf(0f) }
    var downloadedApk by remember { mutableStateOf<File?>(null) }
    var errorText by remember { mutableStateOf<String?>(null) }
    var needsInstallPerm by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) {
        runCatching { primaryFocus.requestFocus() }
    }

    fun startUpdate() {
        errorText = null
        needsInstallPerm = false
        val ready = downloadedApk
        if (ready != null && ready.exists()) {
            if (!AppUpdater.canInstallPackages(context)) {
                needsInstallPerm = true
                AppUpdater.openInstallPermissionSettings(context)
                return
            }
            if (!AppUpdater.installApk(context, ready)) {
                errorText = "Не удалось открыть установщик Android"
            }
            return
        }
        isDownloading = true
        progress = 0f
        scope.launch {
            val res = AppUpdater.downloadApk(context, update.downloadUrl) { p ->
                progress = p
            }
            isDownloading = false
            res.onSuccess { file ->
                downloadedApk = file
                if (!AppUpdater.canInstallPackages(context)) {
                    needsInstallPerm = true
                    AppUpdater.openInstallPermissionSettings(context)
                } else if (!AppUpdater.installApk(context, file)) {
                    errorText = "Не удалось запустить установщик"
                }
            }.onFailure { err ->
                errorText = "Ошибка загрузки: ${err.message ?: "проверьте интернет"}"
            }
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.72f))
            .clickable(enabled = !isDownloading) { onDismiss() },
        contentAlignment = Alignment.Center
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = 460.dp)
                .fillMaxWidth(0.92f)
                .kpGlassCard(RoundedCornerShape(22.dp))
                .clickable(enabled = false) {}
                .padding(horizontal = 24.dp, vertical = 22.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Box(
                modifier = Modifier
                    .size(54.dp)
                    .background(KPTheme.accentOrange.copy(alpha = 0.2f), RoundedCornerShape(16.dp)),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Filled.SystemUpdate,
                    contentDescription = null,
                    tint = KPTheme.accentOrangeLight,
                    modifier = Modifier.size(30.dp)
                )
            }

            Text(
                text = "Доступно обновление ${update.versionName}",
                fontSize = 19.sp,
                fontWeight = FontWeight.Bold,
                color = Color.White,
                textAlign = TextAlign.Center
            )

            Text(
                text = "Установлена: ${AppUpdater.currentVersionName}" +
                    if (update.sha.isNotEmpty()) "  •  Сборка: ${update.sha}" else "",
                fontSize = 12.sp,
                color = KPTheme.textSecondary,
                textAlign = TextAlign.Center
            )

            if (update.notes.isNotEmpty()) {
                Text(
                    text = update.notes,
                    fontSize = 13.sp,
                    color = Color.White.copy(alpha = 0.86f),
                    textAlign = TextAlign.Center,
                    lineHeight = 18.sp
                )
            }

            if (isDownloading) {
                Spacer(Modifier.height(2.dp))
                LinearProgressIndicator(
                    progress = { progress },
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(6.dp)
                        .clip(RoundedCornerShape(50)),
                    color = KPTheme.accentOrange,
                    trackColor = Color.White.copy(alpha = 0.14f)
                )
                Text(
                    text = "Загрузка обновления… ${(progress * 100).toInt()}%",
                    fontSize = 12.sp,
                    color = KPTheme.accentOrangeLight
                )
            }

            if (needsInstallPerm) {
                Text(
                    text = "Разрешите установку из этого источника в открывшихся настройках, затем снова нажмите «Установить».",
                    fontSize = 12.sp,
                    color = KPTheme.accentOrangeLight,
                    textAlign = TextAlign.Center,
                    lineHeight = 17.sp
                )
            }

            errorText?.let { err ->
                Text(
                    text = err,
                    fontSize = 12.sp,
                    color = Color(0xFFFF6B6B),
                    textAlign = TextAlign.Center
                )
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                var laterFocused by remember { mutableStateOf(false) }
                val laterShape = RoundedCornerShape(50)
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .height(46.dp)
                        .clip(laterShape)
                        .kpGlass(laterShape)
                        .then(if (laterFocused) Modifier.border(2.dp, Color.White, laterShape) else Modifier)
                        .onFocusChanged { laterFocused = it.isFocused }
                        .clickable(enabled = !isDownloading) { onDismiss() },
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        text = "Позже",
                        fontSize = 14.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = Color.White
                    )
                }

                var updateFocused by remember { mutableStateOf(false) }
                val updateShape = RoundedCornerShape(50)
                Box(
                    modifier = Modifier
                        .weight(1.35f)
                        .height(46.dp)
                        .clip(updateShape)
                        .background(KPTheme.orangeGradient, updateShape)
                        .border(
                            BorderStroke(
                                width = if (updateFocused) 2.5.dp else 1.dp,
                                color = if (updateFocused) Color.White else Color.White.copy(alpha = 0.25f)
                            ),
                            updateShape
                        )
                        .focusRequester(primaryFocus)
                        .onFocusChanged { updateFocused = it.isFocused }
                        .clickable(enabled = !isDownloading) { startUpdate() },
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        text = when {
                            isDownloading -> "Загрузка…"
                            downloadedApk != null -> "Установить"
                            else -> "Обновить сейчас"
                        },
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Bold,
                        color = Color.White
                    )
                }
            }
        }
    }
}
