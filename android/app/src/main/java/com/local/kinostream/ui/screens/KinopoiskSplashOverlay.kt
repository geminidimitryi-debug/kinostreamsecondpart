package com.local.kinostream.ui.screens

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Анимация запуска в стиле Кинопоиска: три оранжево-янтарных шеврона логотипа
 * последовательно выезжают слева направо, появляется название KinoStream,
 * после чего сплеш плавно растворяется.
 */
@Composable
fun KinopoiskSplashOverlay(onFinished: () -> Unit) {
    val p1 = remember { Animatable(0f) }
    val p2 = remember { Animatable(0f) }
    val p3 = remember { Animatable(0f) }
    val textP = remember { Animatable(0f) }
    val glowP = remember { Animatable(0f) }
    val exitAlpha = remember { Animatable(1f) }
    val exitScale = remember { Animatable(1f) }

    LaunchedEffect(Unit) {
        launch { glowP.animateTo(1f, tween(900, easing = FastOutSlowInEasing)) }
        launch { p1.animateTo(1f, tween(480, delayMillis = 60, easing = FastOutSlowInEasing)) }
        launch { p2.animateTo(1f, tween(480, delayMillis = 200, easing = FastOutSlowInEasing)) }
        launch { p3.animateTo(1f, tween(480, delayMillis = 340, easing = FastOutSlowInEasing)) }
        launch { textP.animateTo(1f, tween(500, delayMillis = 480, easing = FastOutSlowInEasing)) }
        delay(1350)
        val fadeJob = launch { exitAlpha.animateTo(0f, tween(420, easing = FastOutSlowInEasing)) }
        val scaleJob = launch { exitScale.animateTo(1.06f, tween(420, easing = FastOutSlowInEasing)) }
        fadeJob.join()
        scaleJob.join()
        onFinished()
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .graphicsLayer {
                alpha = exitAlpha.value
                scaleX = exitScale.value
                scaleY = exitScale.value
            }
            .background(Color(0xFF070708)),
        contentAlignment = Alignment.Center
    ) {
        // Тёплое радиальное свечение за логотипом
        Canvas(modifier = Modifier.size(340.dp)) {
            drawCircle(
                brush = Brush.radialGradient(
                    colors = listOf(
                        Color(0xFFFF5500).copy(alpha = 0.28f * glowP.value),
                        Color(0xFFFF7A00).copy(alpha = 0.08f * glowP.value),
                        Color.Transparent
                    )
                ),
                radius = size.minDimension * 0.5f * (0.6f + 0.4f * glowP.value)
            )
        }

        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            Canvas(modifier = Modifier.size(128.dp)) {
                val s = size.minDimension / 200f

                // Часть 1: левый блок с отверстиями киноплёнки
                val dx1 = (1f - p1.value) * -32f * s
                val path1 = Path().apply {
                    moveTo(36f * s + dx1, 42f * s)
                    cubicTo(36f * s + dx1, 33f * s, 43f * s + dx1, 26f * s, 52f * s + dx1, 28f * s)
                    lineTo(66f * s + dx1, 36f * s)
                    lineTo(98f * s + dx1, 100f * s)
                    lineTo(66f * s + dx1, 164f * s)
                    lineTo(52f * s + dx1, 172f * s)
                    cubicTo(43f * s + dx1, 174f * s, 36f * s + dx1, 167f * s, 36f * s + dx1, 158f * s)
                    close()
                }
                drawPath(
                    path = path1,
                    brush = Brush.linearGradient(
                        listOf(Color(0xFFFF3D00), Color(0xFFFF7A00))
                    ),
                    alpha = p1.value
                )
                if (p1.value > 0.05f) {
                    val holeColor = Color(0xFF070708).copy(alpha = p1.value)
                    listOf(57f, 92f, 127f).forEach { y ->
                        drawRoundRect(
                            color = holeColor,
                            topLeft = Offset(46f * s + dx1, y * s),
                            size = Size(16f * s, 16f * s),
                            cornerRadius = CornerRadius(2f * s, 2f * s)
                        )
                    }
                }

                // Часть 2: средний шеврон
                val dx2 = (1f - p2.value) * -32f * s
                val path2 = Path().apply {
                    moveTo(77f * s + dx2, 33f * s)
                    lineTo(103f * s + dx2, 48f * s)
                    lineTo(131f * s + dx2, 100f * s)
                    lineTo(103f * s + dx2, 152f * s)
                    lineTo(77f * s + dx2, 167f * s)
                    lineTo(109f * s + dx2, 100f * s)
                    close()
                }
                drawPath(
                    path = path2,
                    brush = Brush.linearGradient(
                        listOf(Color(0xFFFF5E00), Color(0xFFFF9900))
                    ),
                    alpha = p2.value
                )

                // Часть 3: правый наконечник Play
                val dx3 = (1f - p3.value) * -32f * s
                val path3 = Path().apply {
                    moveTo(114f * s + dx3, 55f * s)
                    lineTo(168f * s + dx3, 89f * s)
                    cubicTo(176f * s + dx3, 94f * s, 176f * s + dx3, 106f * s, 168f * s + dx3, 111f * s)
                    lineTo(114f * s + dx3, 145f * s)
                    lineTo(139f * s + dx3, 100f * s)
                    close()
                }
                drawPath(
                    path = path3,
                    brush = Brush.linearGradient(
                        listOf(Color(0xFFFF8500), Color(0xFFFFB800))
                    ),
                    alpha = p3.value
                )
            }

            Text(
                text = buildAnnotatedString {
                    withStyle(SpanStyle(color = Color(0xFFF5F5F7), fontWeight = FontWeight.ExtraBold)) {
                        append("Kino")
                    }
                    withStyle(SpanStyle(color = Color(0xFFFF7A00), fontWeight = FontWeight.ExtraBold)) {
                        append("Stream")
                    }
                },
                fontSize = 30.sp,
                modifier = Modifier.graphicsLayer {
                    alpha = textP.value
                    translationY = (1f - textP.value) * 14f
                }
            )
        }
    }
}
