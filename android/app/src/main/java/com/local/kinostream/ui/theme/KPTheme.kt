package com.local.kinostream.ui.theme

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Movie
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.text.PlatformTextStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import com.local.kinostream.R
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import android.os.Build
import androidx.compose.ui.draw.blur
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.SubcomposeAsyncImage

object KPTheme {
    val background = Color(0xFF0A0A0A)
    val surface = Color(0xFF1A1A1C)
    val surfaceElevated = Color(0xFF26262B)
    val accentOrange = Color(0xFFFF5500)
    val accentOrangeLight = Color(0xFFFF7A00)
    val ratingGreen = Color(0xFF3BB33B)
    val ratingGray = Color(0xFF787878)
    val textSecondary = Color(0xFF9E9E9E)

    val orangeGradient = Brush.horizontalGradient(
        colors = listOf(accentOrange, accentOrangeLight)
    )

    val goldRatingGradient = Brush.linearGradient(
        colors = listOf(
            Color(0xFFDEAE40),
            Color(0xFFB38024)
        )
    )

    val glassFill = Color(0x9E16161C)
    val glassFillStrong = Color(0xCF121218)
    val glassCardFill = Color(0xB818181F)
    val glassBorder = Color.White.copy(alpha = 0.16f)
    val glassCardBorder = Color.White.copy(alpha = 0.09f)
    val glassHighlight = Color.White.copy(alpha = 0.28f)
    val glassGradient = Brush.verticalGradient(
        colors = listOf(
            Color.White.copy(alpha = 0.16f),
            Color.White.copy(alpha = 0.05f),
            Color.White.copy(alpha = 0.02f)
        )
    )
    val glassCardGradient = Brush.verticalGradient(
        colors = listOf(
            Color.White.copy(alpha = 0.07f),
            Color.White.copy(alpha = 0.02f)
        )
    )
    val glassAccentFill = Color(0x38FF5500)
    val glassAccentBorder = Color(0x78FF7A00)
}

private val KinoDarkColorScheme = darkColorScheme(
    primary = KPTheme.accentOrange,
    secondary = KPTheme.accentOrangeLight,
    background = KPTheme.background,
    surface = KPTheme.surface,
    surfaceVariant = KPTheme.surfaceElevated,
    onPrimary = Color.White,
    onSecondary = Color.White,
    onBackground = Color.White,
    onSurface = Color.White,
    onSurfaceVariant = KPTheme.textSecondary
)

/**
 * Единый шрифт приложения на всех платформах — Inter (как на ПК и iPhone, где стоит SF Pro/Inter).
 */
val InterFontFamily = FontFamily(
    Font(R.font.inter_regular, FontWeight.Normal),
    Font(R.font.inter_medium, FontWeight.Medium),
    Font(R.font.inter_semibold, FontWeight.SemiBold),
    Font(R.font.inter_bold, FontWeight.Bold),
    Font(R.font.inter_extrabold, FontWeight.ExtraBold),
    // Явный маппинг для Black (900), чтобы Android не делал синтетический faux-bold
    // и не «ломал» начертание кириллицы на кнопках и заголовках.
    Font(R.font.inter_extrabold, FontWeight.Black)
)

private fun TextStyle.inter() = copy(
    fontFamily = InterFontFamily,
    platformStyle = PlatformTextStyle(includeFontPadding = false)
)

private val KinoTypography: Typography = Typography().let { t ->
    t.copy(
        displayLarge = t.displayLarge.inter(),
        displayMedium = t.displayMedium.inter(),
        displaySmall = t.displaySmall.inter(),
        headlineLarge = t.headlineLarge.inter(),
        headlineMedium = t.headlineMedium.inter(),
        headlineSmall = t.headlineSmall.inter(),
        titleLarge = t.titleLarge.inter(),
        titleMedium = t.titleMedium.inter(),
        titleSmall = t.titleSmall.inter(),
        bodyLarge = t.bodyLarge.inter(),
        bodyMedium = t.bodyMedium.inter(),
        bodySmall = t.bodySmall.inter(),
        labelLarge = t.labelLarge.inter(),
        labelMedium = t.labelMedium.inter(),
        labelSmall = t.labelSmall.inter()
    )
}

@Composable
fun KinoStreamTheme(content: @Composable () -> Unit) {
    val baseTextStyle = TextStyle(
        fontFamily = InterFontFamily,
        platformStyle = PlatformTextStyle(includeFontPadding = false)
    )
    MaterialTheme(
        colorScheme = KinoDarkColorScheme,
        typography = KinoTypography
    ) {
        CompositionLocalProvider(LocalTextStyle provides baseTextStyle, content = content)
    }
}

@Composable
fun KPRatingBadge(
    rating: Double,
    isLarge: Boolean = false,
    modifier: Modifier = Modifier
) {
    val shape = RoundedCornerShape(if (isLarge) 6.dp else 4.dp)
    val bgModifier = when {
        rating >= 8.2 -> Modifier.background(KPTheme.goldRatingGradient, shape)
        rating >= 7.0 -> Modifier.background(KPTheme.ratingGreen, shape)
        else -> Modifier.background(KPTheme.ratingGray, shape)
    }

    Box(
        modifier = modifier
            .then(bgModifier)
            .padding(
                horizontal = if (isLarge) 8.dp else 6.dp,
                vertical = if (isLarge) 4.dp else 2.dp
            ),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = String.format("%.1f", rating),
            fontSize = if (isLarge) 14.sp else 11.sp,
            fontWeight = FontWeight.ExtraBold,
            color = Color.White
        )
    }
}

@Composable
fun KPPosterImage(
    url: String?,
    cornerRadius: Dp = 10.dp,
    alignment: Alignment = Alignment.Center,
    blurRadius: Dp = 0.dp,
    modifier: Modifier = Modifier
) {
    val shape = RoundedCornerShape(cornerRadius)
    val blurMod = if (blurRadius > 0.dp && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        Modifier.blur(blurRadius)
    } else {
        Modifier
    }
    Box(
        modifier = modifier
            .clip(shape)
            .background(KPTheme.surface),
        contentAlignment = Alignment.Center
    ) {
        if (url.isNullOrBlank()) {
            Icon(
                imageVector = Icons.Filled.Movie,
                contentDescription = null,
                tint = KPTheme.textSecondary.opacity(0.4f)
            )
        } else {
            SubcomposeAsyncImage(
                model = url,
                contentDescription = null,
                contentScale = ContentScale.Crop,
                alignment = alignment,
                modifier = Modifier
                    .fillMaxSize()
                    .then(blurMod),
                loading = {
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .background(KPTheme.surface),
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            imageVector = Icons.Filled.Movie,
                            contentDescription = null,
                            tint = KPTheme.textSecondary.opacity(0.25f)
                        )
                    }
                },
                error = {
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .background(KPTheme.surface),
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            imageVector = Icons.Filled.Movie,
                            contentDescription = null,
                            tint = KPTheme.textSecondary.opacity(0.4f)
                        )
                    }
                }
            )
        }
    }
}

fun Color.opacity(alpha: Float): Color = this.copy(alpha = alpha)

/**
 * Стеклянная поверхность в стиле PC / Liquid Glass для пилюль, кнопок,
 * плеера, бокового меню TV и нижней панели.
 */
fun Modifier.kpGlass(shape: Shape): Modifier =
    this
        .clip(shape)
        .background(KPTheme.glassFill, shape)
        .background(KPTheme.glassGradient, shape)
        .border(
            BorderStroke(
                width = 1.dp,
                brush = Brush.verticalGradient(
                    colors = listOf(KPTheme.glassHighlight, KPTheme.glassBorder, Color.White.copy(alpha = 0.06f))
                )
            ),
            shape
        )

/**
 * Полупрозрачная матовая карточка (как на ПК): глубина и тонкая светлая грань
 * без лишней нагрузки на GPU Android TV.
 */
fun Modifier.kpGlassCard(shape: Shape): Modifier =
    this
        .clip(shape)
        .background(KPTheme.glassCardFill, shape)
        .background(KPTheme.glassCardGradient, shape)
        .border(
            BorderStroke(
                width = 1.dp,
                brush = Brush.verticalGradient(
                    colors = listOf(Color.White.copy(alpha = 0.14f), KPTheme.glassCardBorder, Color.White.copy(alpha = 0.04f))
                )
            ),
            shape
        )

/**
 * Акцентное оранжевое стекло (для активных вкладок, чипов и навигации).
 */
fun Modifier.kpGlassAccent(shape: Shape): Modifier =
    this
        .clip(shape)
        .background(KPTheme.glassAccentFill, shape)
        .background(KPTheme.glassGradient, shape)
        .border(BorderStroke(1.dp, KPTheme.glassAccentBorder), shape)

/**
 * Универсальный фокус-эффект для Android TV (D-Pad) и клавиатуры:
 * при фокусе подсвечивает элемент оранжевой рамкой и слегка увеличивает масштаб.
 */
fun Modifier.tvFocusableItem(
    shape: Shape = RoundedCornerShape(10.dp),
    scaleOnFocus: Float = 1.04f,
    onClick: () -> Unit
): Modifier = composed {
    var focused by remember { mutableStateOf(false) }
    val scale by animateFloatAsState(
        targetValue = if (focused) scaleOnFocus else 1f,
        label = "tvFocusScale"
    )
    this
        .scale(scale)
        .clip(shape)
        .then(
            if (focused) {
                Modifier.border(BorderStroke(2.5.dp, KPTheme.accentOrangeLight), shape)
            } else {
                Modifier
            }
        )
        .onFocusChanged { focused = it.isFocused }
        // ВАЖНО: только clickable (он сам является focus target и обрабатывает DPAD_CENTER/Enter).
        // Раньше здесь было focusable().clickable() — два focus target, из-за чего пульт фокусировал
        // внешний узел, а нажатие «ОК» не срабатывало.
        .clickable(onClick = onClick)
}
