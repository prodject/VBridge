package com.prodject.vbridge.android

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

@Immutable
internal data class ConnectorDisplayLayout(
    val largePortrait: Boolean = false,
    val horizontalPadding: Dp = 24.dp,
)

internal val LocalConnectorDisplay = staticCompositionLocalOf { ConnectorDisplayLayout() }

// Measure the actual app window, including split-screen on a head unit. Do not
// change system density: WebViews, the keyboard and dialogs retain native sizing.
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
            Box(Modifier.widthIn(max = 840.dp).fillMaxWidth().fillMaxHeight()) {
                content()
            }
        }
    }
}
