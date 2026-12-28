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
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.History
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.local.kinostream.data.AccountSync
import com.local.kinostream.data.KinoDatabase
import com.local.kinostream.data.MediaSearchResult
import com.local.kinostream.data.PlaybackRequest
import com.local.kinostream.ui.components.rememberIsWideScreen
import com.local.kinostream.ui.theme.KPPosterImage
import com.local.kinostream.ui.theme.KPTheme
import com.local.kinostream.ui.theme.kpGlassCard
import com.local.kinostream.ui.theme.tvFocusableItem

@Composable
fun MyLibraryScreen(
    onOpenDetail: (MediaSearchResult) -> Unit,
    onStartPlayback: (PlaybackRequest) -> Unit,
    bottomPadding: Dp = 96.dp
) {
    val isTv = rememberIsWideScreen()
    val history by KinoDatabase.history.collectAsState()
    val hPad = if (isTv) 28.dp else 16.dp

    // Подтягиваем актуальную историю с сервера при открытии раздела «Моё».
    LaunchedEffect(Unit) {
        runCatching { AccountSync.syncNow(silent = true) }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(KPTheme.background)
            .statusBarsPadding()
    ) {
        Text(
            text = "Моё",
            fontSize = 30.sp,
            fontWeight = FontWeight.Bold,
            color = Color.White,
            modifier = Modifier.padding(horizontal = hPad, vertical = 12.dp)
        )

        if (history.isEmpty()) {
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(horizontal = 40.dp),
                verticalArrangement = Arrangement.Center,
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Icon(
                    imageVector = Icons.Filled.History,
                    contentDescription = null,
                    tint = KPTheme.textSecondary.copy(alpha = 0.5f),
                    modifier = Modifier.size(48.dp)
                )
                Spacer(Modifier.height(12.dp))
                Text(
                    text = "История просмотров пуста",
                    fontSize = 18.sp,
                    fontWeight = FontWeight.Bold,
                    color = Color.White
                )
                Spacer(Modifier.height(6.dp))
                Text(
                    text = "Начните смотреть фильм или сериал — прогресс сохранится автоматически.",
                    fontSize = 13.sp,
                    color = KPTheme.textSecondary,
                    textAlign = TextAlign.Center
                )
            }
        } else {
            LazyColumn(
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(start = hPad, end = hPad, bottom = bottomPadding),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                items(history.distinctBy { it.contentKey }, key = { it.contentKey }) { item ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .kpGlassCard(RoundedCornerShape(14.dp))
                            .padding(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Row(
                            modifier = Modifier
                                .weight(1f)
                                .tvFocusableItem(RoundedCornerShape(10.dp), scaleOnFocus = 1.01f) {
                                    onStartPlayback(item.toPlaybackRequest())
                                }
                                .padding(2.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(14.dp)
                        ) {
                            KPPosterImage(
                                url = item.posterURLString,
                                cornerRadius = 8.dp,
                                modifier = Modifier.width(56.dp).height(82.dp)
                            )

                            Column(
                                modifier = Modifier.weight(1f),
                                verticalArrangement = Arrangement.spacedBy(5.dp)
                            ) {
                                Text(
                                    text = item.title,
                                    fontSize = 16.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = Color.White,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                Text(
                                    text = "${item.subtitleText} • ${item.formattedTimecode}",
                                    fontSize = 12.sp,
                                    color = KPTheme.accentOrangeLight
                                )
                                Text(
                                    text = item.voiceoverName,
                                    fontSize = 11.sp,
                                    color = KPTheme.textSecondary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                LinearProgressIndicator(
                                    progress = { item.progress },
                                    color = KPTheme.accentOrange,
                                    trackColor = Color.White.copy(alpha = 0.15f),
                                    modifier = Modifier.fillMaxWidth().height(3.dp)
                                )
                            }
                        }

                        Box(
                            modifier = Modifier
                                .size(36.dp)
                                .tvFocusableItem(CircleShape, scaleOnFocus = 1.08f) {
                                    onOpenDetail(item.toMediaSearchResult())
                                },
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(
                                Icons.AutoMirrored.Filled.KeyboardArrowRight,
                                contentDescription = "Карточка",
                                tint = KPTheme.textSecondary
                            )
                        }

                        Box(
                            modifier = Modifier
                                .size(36.dp)
                                .tvFocusableItem(CircleShape, scaleOnFocus = 1.08f) {
                                    KinoDatabase.deleteHistory(item.contentKey)
                                    AccountSync.recordDeletion(item.contentKey)
                                },
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(
                                Icons.Filled.DeleteOutline,
                                contentDescription = "Удалить",
                                tint = KPTheme.textSecondary
                            )
                        }
                    }
                }
            }
        }
    }
}
