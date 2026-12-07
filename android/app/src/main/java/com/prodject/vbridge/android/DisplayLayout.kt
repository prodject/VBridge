package com.prodject.vbridge.android

import android.content.Context
import android.content.res.Configuration
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlin.math.roundToInt

@Immutable
internal data class ConnectorDisplayLayout(
    val largePortrait: Boolean = false,
    val horizontalPadding: Dp = 24.dp,
)

internal val LocalConnectorDisplay = staticCompositionLocalOf { ConnectorDisplayLayout() }

// Some head units expose a portrait panel as a very wide, low-density window.
// Use an activity-local density so text, touch targets, sheets and WebViews all
// grow together. The display and other apps keep their original configuration.
internal fun portraitDisplayContext(base: Context): Context {
    val original = base.resources.configuration
    val width = original.screenWidthDp
    val height = original.screenHeightDp
    if (width < 600 || height <= width) return base

    val scale = (width / 640f).coerceIn(1f, 3f)
    if (scale == 1f) return base
    val originalDpi = original.densityDpi.takeIf { it > 0 }
        ?: base.resources.displayMetrics.densityDpi
    if (originalDpi <= 0) return base
    val configuration = Configuration(original)
    configuration.densityDpi = (originalDpi * scale).roundToInt()
    val actualScale = configuration.densityDpi.toFloat() / originalDpi
    configuration.screenWidthDp = (width / actualScale).roundToInt()
    configuration.screenHeightDp = (height / actualScale).roundToInt()
    if (original.smallestScreenWidthDp > 0) {
        configuration.smallestScreenWidthDp = (original.smallestScreenWidthDp / actualScale).roundToInt()
    }
    return base.createConfigurationContext(configuration)
}

// Always use the entire available width; sizing is handled by local density,
// rather than a narrow, centered phone frame on the head unit's display.
@Composable
internal fun PortraitDisplay(content: @Composable () -> Unit) {
    BoxWithConstraints(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background), contentAlignment = Alignment.TopCenter) {
        val largePortrait = maxWidth >= 600.dp && maxHeight > maxWidth
        val layout = ConnectorDisplayLayout(
            largePortrait = largePortrait,
            horizontalPadding = when {
                maxWidth < 360.dp -> 16.dp
                largePortrait -> 32.dp
                else -> 24.dp
            },
        )
        CompositionLocalProvider(LocalConnectorDisplay provides layout) {
            Box(Modifier.fillMaxSize()) {
                content()
            }
        }
    }
}
