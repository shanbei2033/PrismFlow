package io.github.shanbei2033.prismwave.nativeapp.ui

import android.icu.text.BreakIterator
import android.os.SystemClock
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.LongState
import androidx.compose.runtime.MutableLongState
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.drawscope.ContentDrawScope
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.ResolvedTextDirection
import androidx.compose.ui.unit.sp
import java.util.Locale

/**
 * PrismWave LyricsSceneController's presentation clock, bounded to one 400 ms
 * NativePlayback tick plus jitter. Only bridge real playing samples: never let a
 * disconnected player, a pause or a seek continue an old animation indefinitely.
 */
@Composable
internal fun rememberLyricClock(state: PrismUiState, wordTimed: Boolean, active: Boolean = true): LongState {
    val trackId = state.current?.id
    val clock = remember(trackId) { mutableLongStateOf(state.positionMs - state.lyricOffsetMs) }
    if (!active) return clock
    return rememberLyricClockCore(
        clock = clock,
        trackId = trackId,
        position = state.positionMs,
        offset = state.lyricOffsetMs,
        playing = state.playing,
        buffering = state.buffering,
        wordTimed = wordTimed,
    )
}

@Composable
internal fun rememberLyricClock(
    clockState: State<PrismPlaybackClock>,
    trackId: String?,
    wordTimed: Boolean,
    active: Boolean = true,
): LongState {
    val clock = remember(trackId) { mutableLongStateOf(0L) }
    if (!active) return clock
    val sample = clockState.value
    return rememberLyricClockCore(
        clock = clock,
        trackId = trackId,
        position = sample.positionMs,
        offset = sample.lyricOffsetMs,
        playing = sample.playing,
        buffering = sample.buffering,
        wordTimed = wordTimed,
    )
}

private class LyricClockAnchor(
    var position: Long = Long.MIN_VALUE,
    var offset: Long = Long.MIN_VALUE,
    var anchorElapsedMs: Long = 0L,
)

@Composable
private fun rememberLyricClockCore(
    clock: MutableLongState,
    trackId: String?,
    position: Long,
    offset: Long,
    playing: Boolean,
    buffering: Boolean,
    wordTimed: Boolean,
): LongState {
    val running = wordTimed && playing && !buffering
    val anchor = remember(trackId) { LyricClockAnchor() }

    // Read/write clock & anchor strictly inside SideEffect (never during composition) so
    // LyricsPage never subscribes to 120 Hz clock.longValue updates; only derivedStateOf
    // activeLyricIndex and PrismWordLyric's drawWithContent observe clock.
    SideEffect {
        val target = position - offset
        if (anchor.position != position || anchor.offset != offset) {
            val hadPrior = anchor.position != Long.MIN_VALUE
            val current = clock.longValue
            // Avoid tiny backward jitter when a Media3 poll tick arrives slightly behind local extrapolation,
            // while immediately snapping on initial activation, explicit seeks, pauses, or offset edits.
            val isMinorLag = hadPrior && running && anchor.offset == offset &&
                current > target && current - target <= 180L
            anchor.position = position
            anchor.offset = offset
            anchor.anchorElapsedMs = SystemClock.elapsedRealtime()
            if (!isMinorLag) clock.longValue = target
        } else if (!running && clock.longValue != target) {
            clock.longValue = target
        }
    }

    LaunchedEffect(trackId, running) {
        if (!running) {
            val basePos = if (anchor.position != Long.MIN_VALUE) anchor.position else position
            val baseOff = if (anchor.offset != Long.MIN_VALUE) anchor.offset else offset
            clock.longValue = basePos - baseOff
            return@LaunchedEffect
        }
        if (anchor.position == Long.MIN_VALUE) {
            anchor.position = position
            anchor.offset = offset
        }
        clock.longValue = anchor.position - anchor.offset
        anchor.anchorElapsedMs = SystemClock.elapsedRealtime()
        while (true) {
            withFrameMillis { }
            val elapsed = (SystemClock.elapsedRealtime() - anchor.anchorElapsedMs).coerceIn(0L, 500L)
            val next = anchor.position + elapsed - anchor.offset
            if (next >= clock.longValue || clock.longValue - next > 180L) {
                clock.longValue = next
            }
        }
    }
    return clock
}

internal fun activeLyricIndex(lines: List<PrismLyric>, playbackMs: Long): Int {
    var low = 0
    var high = lines.size
    while (low < high) {
        val mid = (low + high) ushr 1
        if (lines[mid].atMs <= playbackMs) low = mid + 1 else high = mid
    }
    return low - 1
}

/**
 * Keep one shaped Text for wrapping, semantics and hit testing. The moving layer
 * reuses that layout, not a collection of individual words with different metrics.
 * No real timings (including ordinary LRC) means ordinary line highlighting only.
 */
@Composable
internal fun PrismWordLyric(
    line: PrismLyric,
    clock: LongState,
    modifier: Modifier,
    color: Color,
    shadow: Shadow?,
    size: Int,
) {
    var layout by remember(line.text, size) { mutableStateOf<TextLayoutResult?>(null) }
    val timing = remember(line) { WordTiming.from(line) }
    val reveal = remember(layout, timing) {
        if (timing == null) null else layout?.let { WordReveal(it, timing) }
    }
    val unsungColor = Color.White.copy(alpha = color.alpha * PRISM_FULL_PLAY_LYRIC_UNSUNG_ALPHA)
    val baseShadow = if (timing == null) shadow else null
    Text(
        line.text, fontSize = size.sp, lineHeight = (size + 8).sp, fontWeight = FontWeight.Bold,
        style = TextStyle(shadow = baseShadow),
        color = if (timing == null) color else unsungColor,
        onTextLayout = { layout = it },
        modifier = modifier.drawWithContent {
            drawContent()
            reveal?.draw(this, clock.longValue, color, shadow)
        },
    )
}

// Port of LyricsSceneController.KaraokeTiming. Stops in gaps; use the first
// unfinished segment even for overlapping/out-of-order provider timestamps.
private class WordTiming private constructor(private val words: List<PrismLyricWord>) {
    private val counts = IntArray(words.size + 1)
    private var ordered = true
    init {
        words.forEachIndexed { i, word ->
            counts[i + 1] = counts[i] + word.text.count { !it.isWhitespace() }
            if (i > 0 && words[i - 1].endMs > word.endMs) ordered = false
        }
    }

    fun revealedUnits(ms: Long): Float {
        var i = 0
        if (ordered) {
            var high = words.size
            while (i < high) {
                val mid = (i + high) ushr 1
                if (ms >= words[mid].endMs) i = mid + 1 else high = mid
            }
        } else {
            while (i < words.size && ms >= words[i].endMs) i++
        }
        val word = words.getOrNull(i) ?: return counts.last().toFloat()
        if (ms <= word.startMs) return counts[i].toFloat()
        val fraction = (ms - word.startMs).toFloat() / (word.endMs - word.startMs)
        return counts[i] + (counts[i + 1] - counts[i]) * fraction.coerceIn(0f, 1f)
    }

    companion object {
        fun from(line: PrismLyric): WordTiming? {
            if (line.words.isEmpty() || line.text.isBlank() ||
                line.words.any { it.startMs < 0 || it.endMs < it.startMs } ||
                line.words.none { it.endMs > it.startMs && it.text.isNotBlank() }) return null
            // Do not paint timings over a translation or an incompatible line.
            val text = line.text.filterNot(Char::isWhitespace)
            val timed = line.words.joinToString("") { it.text }.filterNot(Char::isWhitespace)
            return if (text == timed) WordTiming(line.words) else null
        }
    }
}

// PrismWave.Avalonia LyricsKaraokeReveal: cumulative non-space UTF-16 weights,
// clipped to actual grapheme geometry. Cache the two paths until the glyph changes.
private class WordReveal(
    private val layout: TextLayoutResult,
    private val timing: WordTiming,
) {
    private data class Glyph(val start: Int, val end: Int, val before: Int, val after: Int)
    private val glyphs = buildList {
        val text = layout.layoutInput.text.text
        val it = BreakIterator.getCharacterInstance(Locale.ROOT)
        it.setText(text)
        var start = it.first()
        var end = it.next()
        var count = 0
        while (end != BreakIterator.DONE) {
            val before = count
            for (i in start until end) if (!text[i].isWhitespace()) count++
            if (count > before) add(Glyph(start, end, before, count))
            start = end
            end = it.next()
        }
    }
    private var index = -1
    private var prefix: Path? = null
    private var current: Path? = null
    private var rtl = false

    fun draw(scope: ContentDrawScope, ms: Long, color: Color, shadow: Shadow?): Unit = with(scope) {
        val progress = timing.revealedUnits(ms)
        if (progress <= 0f || glyphs.isEmpty()) return@with
        if (progress >= glyphs.last().after) {
            drawText(layout, color = color, shadow = shadow)
            return@with
        }
        var low = 0
        var high = glyphs.size - 1
        while (low < high) {
            val mid = (low + high) ushr 1
            if (progress >= glyphs[mid].after) low = mid + 1 else high = mid
        }
        val glyph = glyphs[low]
        if (index != low) {
            index = low
            prefix = if (glyph.start > 0) layout.getPathForRange(0, glyph.start) else null
            current = layout.getPathForRange(glyph.start, glyph.end)
            rtl = layout.getBidiRunDirection(glyph.start) == ResolvedTextDirection.Rtl
        }
        prefix?.let { clipPath(it) { drawText(layout, color = color, shadow = shadow) } }
        val partial = current ?: return@with
        val rect = partial.getBounds()
        val width = rect.width * ((progress - glyph.before) / (glyph.after - glyph.before)).coerceIn(0f, 1f)
        if (width > 0f) {
            val left = if (rtl) rect.right - width else rect.left
            clipRect(left, rect.top, left + width, rect.bottom) {
                clipPath(partial) { drawText(layout, color = color, shadow = shadow) }
            }
        }
    }
}
