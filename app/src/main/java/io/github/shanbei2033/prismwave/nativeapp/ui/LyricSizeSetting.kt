package io.github.shanbei2033.prismwave.nativeapp.ui

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

private const val SIZE = "lyrics-font-size-sp"
private const val MIN = 20
private const val MAX = 44

@Composable
private fun lyricPreferences(): SharedPreferences {
    val context = LocalContext.current.applicationContext
    return remember(context) { context.getSharedPreferences("native-lyrics-v1", Context.MODE_PRIVATE) }
}

private fun SharedPreferences.lyricSize() = getInt(SIZE, 30).coerceIn(MIN, MAX)

// The playback sheet is a separate composition. Keep the underlying viewer in sync
// immediately rather than waiting for a track change or a settings round trip.
@Composable
internal fun rememberLyricSizeSp(): Int {
    val prefs = lyricPreferences()
    var size by remember(prefs) { mutableIntStateOf(prefs.lyricSize()) }
    DisposableEffect(prefs) {
        val changes = SharedPreferences.OnSharedPreferenceChangeListener { _, key ->
            if (key == SIZE || key == null) size = prefs.lyricSize()
        }
        prefs.registerOnSharedPreferenceChangeListener(changes)
        size = prefs.lyricSize()
        onDispose { prefs.unregisterOnSharedPreferenceChangeListener(changes) }
    }
    return size
}

@Composable
internal fun LyricSizeSetting() {
    val prefs = lyricPreferences()
    val size = rememberLyricSizeSp()
    fun change(step: Int) {
        prefs.edit().putInt(SIZE, (prefs.lyricSize() + step).coerceIn(MIN, MAX)).apply()
    }
    val decrease = tr("缩小歌词字号", "Decrease lyric size")
    val increase = tr("放大歌词字号", "Increase lyric size")
    Row(Modifier.fillMaxWidth().padding(horizontal = 22.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Text(tr("歌词字号", "Lyric size"), Modifier.weight(1f))
        TextButton(onClick = { change(-2) }, enabled = size > MIN,
            modifier = Modifier.semantics { contentDescription = decrease }) { Text("A−", fontSize = 14.sp) }
        Text("$size sp", style = MaterialTheme.typography.labelLarge)
        TextButton(onClick = { change(2) }, enabled = size < MAX,
            modifier = Modifier.semantics { contentDescription = increase }) { Text("A+", fontSize = 18.sp) }
    }
}
