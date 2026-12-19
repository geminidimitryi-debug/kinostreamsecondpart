package com.local.kinostream.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Logout
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.local.kinostream.data.AccountSync
import com.local.kinostream.ui.player.darkTextFieldColors
import com.local.kinostream.ui.theme.KPTheme
import com.local.kinostream.ui.theme.kpGlass
import kotlinx.coroutines.launch
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

@Composable
fun AccountHeaderButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    val state by AccountSync.state.collectAsState()
    val shape = RoundedCornerShape(50)

    Row(
        modifier = modifier
            .kpGlass(shape)
            .clickable(onClick = onClick)
            .padding(
                start = if (state.isLoggedIn) 5.dp else 14.dp,
                end = 12.dp,
                top = 5.dp,
                bottom = 5.dp
            ),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        if (state.isLoggedIn) {
            val label = state.user?.email?.takeIf { it.isNotEmpty() } ?: state.user?.name ?: "Аккаунт"
            Box(
                modifier = Modifier
                    .size(26.dp)
                    .clip(CircleShape)
                    .background(KPTheme.orangeGradient),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    text = label.firstOrNull()?.uppercase() ?: "A",
                    color = Color.White,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Bold
                )
            }
            Text(
                text = label,
                color = Color.White,
                fontSize = 12.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.widthIn(max = 120.dp)
            )
            Box(
                modifier = Modifier
                    .size(7.dp)
                    .clip(CircleShape)
                    .background(if (state.serverUrl.isNotEmpty()) KPTheme.ratingGreen else KPTheme.ratingGray)
            )
        } else {
            Text(
                text = "Войти",
                color = Color.White,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold
            )
        }
    }
}

@Composable
fun AccountAuthDialog(
    onDismiss: () -> Unit
) {
    val state by AccountSync.state.collectAsState()
    val scope = rememberCoroutineScope()
    var mode by remember { mutableIntStateOf(0) } // 0 - вход, 1 - регистрация
    var email by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var name by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        val cardShape = RoundedCornerShape(24.dp)
        Column(
            modifier = Modifier
                .fillMaxWidth(0.92f)
                .widthIn(max = 440.dp)
                .clip(cardShape)
                .background(Color(0xEE141418), cardShape)
                .border(1.dp, Color.White.copy(alpha = 0.16f), cardShape)
                .verticalScroll(rememberScrollState())
                .padding(22.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "Аккаунт KinoStream",
                        color = Color.White,
                        fontSize = 20.sp,
                        fontWeight = FontWeight.Bold
                    )
                    Text(
                        text = "Синхронизация истории между Android, iOS и ПК",
                        color = KPTheme.textSecondary,
                        fontSize = 12.sp
                    )
                }
                Box(
                    modifier = Modifier
                        .size(36.dp)
                        .kpGlass(CircleShape)
                        .clickable(onClick = onDismiss),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(Icons.Filled.Close, contentDescription = "Закрыть", tint = Color.White, modifier = Modifier.size(18.dp))
                }
            }

            if (state.isLoggedIn) {
                val user = state.user
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(16.dp))
                        .background(KPTheme.surfaceElevated)
                        .padding(14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Box(
                        modifier = Modifier
                            .size(44.dp)
                            .clip(CircleShape)
                            .background(KPTheme.orangeGradient),
                        contentAlignment = Alignment.Center
                    ) {
                        val init = (user?.email?.firstOrNull() ?: user?.name?.firstOrNull() ?: 'A').uppercase()
                        Text(init, color = Color.White, fontSize = 18.sp, fontWeight = FontWeight.Bold)
                    }
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = user?.email?.takeIf { it.isNotEmpty() } ?: "Вы вошли",
                            color = Color.White,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        if (!user?.name.isNullOrEmpty()) {
                            Text(user?.name.orEmpty(), color = KPTheme.textSecondary, fontSize = 12.sp)
                        }
                        if (state.lastSyncAt > 0L) {
                            val sdf = SimpleDateFormat("dd.MM.yyyy HH:mm", Locale.getDefault())
                            Text(
                                "Синхр.: ${sdf.format(Date(state.lastSyncAt))}",
                                color = KPTheme.textSecondary,
                                fontSize = 11.sp
                            )
                        }
                    }
                }

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .height(44.dp)
                            .clip(RoundedCornerShape(12.dp))
                            .background(KPTheme.orangeGradient)
                            .clickable(enabled = !state.isSyncing && state.serverUrl.isNotEmpty()) {
                                scope.launch { AccountSync.syncNow(silent = false) }
                            },
                        horizontalArrangement = Arrangement.Center,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        if (state.isSyncing) {
                            CircularProgressIndicator(color = Color.White, strokeWidth = 2.dp, modifier = Modifier.size(16.dp))
                        } else {
                            Icon(Icons.Filled.Refresh, contentDescription = null, tint = Color.White, modifier = Modifier.size(16.dp))
                        }
                        Spacer(Modifier.size(6.dp))
                        Text(
                            if (state.isSyncing) "Синхр…" else "Синхронизировать",
                            color = Color.White,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.Bold
                        )
                    }
                    Box(
                        modifier = Modifier
                            .height(44.dp)
                            .kpGlass(RoundedCornerShape(12.dp))
                            .clickable(enabled = !state.busy) {
                                scope.launch { AccountSync.logout() }
                            }
                            .padding(horizontal = 14.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(Icons.Filled.Logout, contentDescription = "Выйти", tint = Color.White, modifier = Modifier.size(18.dp))
                    }
                }
            } else {
                // Переключатель Вход / Регистрация
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .background(Color(0xFF1F1F25))
                        .padding(4.dp),
                    horizontalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    listOf("Вход", "Регистрация").forEachIndexed { idx, label ->
                        val active = mode == idx
                        Box(
                            modifier = Modifier
                                .weight(1f)
                                .height(36.dp)
                                .clip(RoundedCornerShape(9.dp))
                                .then(if (active) Modifier.background(KPTheme.orangeGradient) else Modifier)
                                .clickable { mode = idx },
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                text = label,
                                color = if (active) Color.White else KPTheme.textSecondary,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.SemiBold
                            )
                        }
                    }
                }

                if (mode == 1) {
                    DialogInputField("Имя (необязательно)", name) { name = it }
                }
                DialogInputField("Email", email) { email = it }
                DialogInputField("Пароль (от 6 символов)", password, isSecret = true) { password = it }

                val canSubmit = !state.busy && state.serverUrl.isNotEmpty() && email.trim().isNotEmpty() && password.length >= 6
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(46.dp)
                        .clip(RoundedCornerShape(12.dp))
                        .background(
                            if (canSubmit) KPTheme.orangeGradient
                            else androidx.compose.ui.graphics.SolidColor(Color.White.copy(alpha = 0.14f))
                        )
                        .clickable(enabled = canSubmit) {
                            scope.launch {
                                if (mode == 0) AccountSync.login(email, password)
                                else AccountSync.register(email, password, name)
                            }
                        },
                    contentAlignment = Alignment.Center
                ) {
                    if (state.busy) {
                        CircularProgressIndicator(color = Color.White, strokeWidth = 2.dp, modifier = Modifier.size(18.dp))
                    } else {
                        Text(
                            text = if (mode == 0) "Войти" else "Зарегистрироваться",
                            color = if (canSubmit) Color.White else Color.White.copy(alpha = 0.5f),
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Bold
                        )
                    }
                }

                val sentTo = state.codeSentTo
                if (sentTo != null) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(12.dp))
                            .background(Color(0xFF1D1D23))
                            .border(1.dp, Color.White.copy(alpha = 0.1f), RoundedCornerShape(12.dp))
                            .padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Text("Код отправлен на $sentTo", color = KPTheme.textSecondary, fontSize = 12.sp)
                        if (state.debugCode != null) {
                            Text(
                                "Код (режим отладки): ${state.debugCode}",
                                color = KPTheme.accentOrangeLight,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Bold
                            )
                        }
                        DialogInputField("Код из письма", code) { code = it }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(
                                modifier = Modifier
                                    .weight(1f)
                                    .height(40.dp)
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(KPTheme.orangeGradient)
                                    .clickable(enabled = !state.busy && code.trim().length >= 4) {
                                        scope.launch {
                                            AccountSync.verify(sentTo, code)
                                            if (AccountSync.state.value.isLoggedIn) {
                                                code = ""
                                                password = ""
                                            }
                                        }
                                    },
                                contentAlignment = Alignment.Center
                            ) {
                                Text("Подтвердить", color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.Bold)
                            }
                            Box(
                                modifier = Modifier
                                    .height(40.dp)
                                    .kpGlass(RoundedCornerShape(10.dp))
                                    .clickable(enabled = !state.busy) {
                                        scope.launch { AccountSync.resendCode(sentTo) }
                                    }
                                    .padding(horizontal = 12.dp),
                                contentAlignment = Alignment.Center
                            ) {
                                Text("Ещё раз", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                            }
                        }
                    }
                }
            }

            state.message?.let { msg ->
                Text(
                    text = msg,
                    color = if (state.isError) Color(0xFFFF7B78) else KPTheme.textSecondary,
                    fontSize = 12.sp
                )
            }
        }
    }
}

@Composable
private fun DialogInputField(
    label: String,
    value: String,
    isSecret: Boolean = false,
    onValueChange: (String) -> Unit
) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(label, fontSize = 12.sp, color = KPTheme.textSecondary)
        OutlinedTextField(
            value = value,
            onValueChange = onValueChange,
            singleLine = true,
            visualTransformation = if (isSecret) PasswordVisualTransformation() else VisualTransformation.None,
            colors = darkTextFieldColors(),
            shape = RoundedCornerShape(12.dp),
            modifier = Modifier.fillMaxWidth()
        )
    }
}
