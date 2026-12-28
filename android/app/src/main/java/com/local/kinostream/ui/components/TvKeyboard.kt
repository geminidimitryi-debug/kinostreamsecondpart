package com.local.kinostream.ui.components

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.local.kinostream.ui.theme.KPTheme
import com.local.kinostream.ui.theme.kpGlassCard

private enum class TvKeyboardLayout { RU, EN, NUM }

private val ruRows = listOf(
    listOf("й", "ц", "у", "к", "е", "н", "г", "ш", "щ", "з", "х", "ъ"),
    listOf("ф", "ы", "в", "а", "п", "р", "о", "л", "д", "ж", "э"),
    listOf("я", "ч", "с", "м", "и", "т", "ь", "б", "ю", "ё")
)

private val enRows = listOf(
    listOf("q", "w", "e", "r", "t", "y", "u", "i", "o", "p"),
    listOf("a", "s", "d", "f", "g", "h", "j", "k", "l"),
    listOf("z", "x", "c", "v", "b", "n", "m")
)

private val numRows = listOf(
    listOf("1", "2", "3", "4", "5", "6", "7", "8", "9", "0"),
    listOf("-", ":", ".", ",", "!", "?", "'", "+", "/")
)

/**
 * Встроенная экранная клавиатура РУС / ENG / 123 для Android TV.
 * Решает проблему телевизоров и приставок, где системная клавиатура только на английском.
 * Полностью управляется стрелками и кнопкой ОК пульта.
 */
@Composable
fun TvOnScreenKeyboard(
    onChar: (String) -> Unit,
    onBackspace: () -> Unit,
    onClear: () -> Unit,
    onSearch: () -> Unit,
    onHide: () -> Unit,
    modifier: Modifier = Modifier
) {
    var layout by remember { mutableStateOf(TvKeyboardLayout.RU) }
    val rows = when (layout) {
        TvKeyboardLayout.RU -> ruRows
        TvKeyboardLayout.EN -> enRows
        TvKeyboardLayout.NUM -> numRows
    }

    Column(
        modifier = modifier
            .fillMaxWidth()
            .kpGlassCard(RoundedCornerShape(18.dp))
            .padding(horizontal = 12.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(7.dp)
    ) {
        // Буквенные / цифровые ряды
        rows.forEach { row ->
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally)
            ) {
                row.forEach { ch ->
                    TvKeyButton(
                        label = ch.uppercase(),
                        modifier = Modifier.weight(1f),
                        onClick = { onChar(ch) }
                    )
                }
            }
        }

        // Ряд действий: RU/EN, 123, Пробел, Backspace, Очистить, Скрыть, Поиск
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            TvKeyButton(
                label = if (layout == TvKeyboardLayout.EN) "РУС" else "ENG",
                modifier = Modifier.weight(1.25f),
                isSpecial = true,
                onClick = {
                    layout = if (layout == TvKeyboardLayout.EN) TvKeyboardLayout.RU else TvKeyboardLayout.EN
                }
            )
            TvKeyButton(
                label = if (layout == TvKeyboardLayout.NUM) "АБВ" else "123",
                modifier = Modifier.weight(1.1f),
                isSpecial = true,
                onClick = {
                    layout = if (layout == TvKeyboardLayout.NUM) TvKeyboardLayout.RU else TvKeyboardLayout.NUM
                }
            )
            TvKeyButton(
                label = "ПРОБЕЛ",
                modifier = Modifier.weight(2.8f),
                isSpecial = true,
                onClick = { onChar(" ") }
            )
            TvKeyButton(
                label = "⌫",
                modifier = Modifier.weight(1.15f),
                isSpecial = true,
                onClick = onBackspace
            )
            TvKeyButton(
                label = "Очистить",
                modifier = Modifier.weight(1.45f),
                isSpecial = true,
                onClick = onClear
            )
            TvKeyButton(
                label = "Скрыть",
                modifier = Modifier.weight(1.25f),
                isSpecial = true,
                onClick = onHide
            )
            TvKeyButton(
                label = "Поиск",
                modifier = Modifier.weight(1.75f),
                isAccent = true,
                onClick = onSearch
            )
        }
    }
}

@Composable
private fun TvKeyButton(
    label: String,
    modifier: Modifier = Modifier,
    isSpecial: Boolean = false,
    isAccent: Boolean = false,
    onClick: () -> Unit
) {
    var focused by remember { mutableStateOf(false) }
    val scale by animateFloatAsState(targetValue = if (focused) 1.08f else 1f, label = "tvKeyScale")
    val shape = RoundedCornerShape(10.dp)

    val bgModifier = when {
        isAccent -> Modifier.background(KPTheme.orangeGradient, shape)
        focused -> Modifier.background(Color.White.copy(alpha = 0.22f), shape)
        isSpecial -> Modifier.background(Color.White.copy(alpha = 0.11f), shape)
        else -> Modifier.background(Color(0xA6202028), shape)
    }

    val borderColor = when {
        focused -> Color.White
        isAccent -> Color.White.copy(alpha = 0.26f)
        else -> Color.White.copy(alpha = 0.10f)
    }

    Box(
        modifier = modifier
            .scale(scale)
            .height(40.dp)
            .clip(shape)
            .then(bgModifier)
            .border(if (focused) 2.dp else 1.dp, borderColor, shape)
            .onFocusChanged { focused = it.isFocused }
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = label,
            fontSize = if (isSpecial || isAccent) 12.sp else 14.sp,
            fontWeight = if (isAccent || focused) FontWeight.Bold else FontWeight.SemiBold,
            color = Color.White,
            maxLines = 1
        )
    }
}
