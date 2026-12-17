package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import kotlinx.coroutines.delay

@Composable
internal fun PrismVisibleEnrichment(trackIds: List<String>, action: (PrismAction) -> Unit) {
    val latest by rememberUpdatedState(action)
    LaunchedEffect(trackIds) {
        delay(180)
        latest(PrismAction.EnrichVisible(trackIds))
    }
    DisposableEffect(Unit) {
        onDispose { latest(PrismAction.EnrichVisible(emptyList())) }
    }
}
