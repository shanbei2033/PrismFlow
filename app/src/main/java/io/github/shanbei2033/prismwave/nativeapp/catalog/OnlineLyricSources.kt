package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.io.IOException
import java.net.SocketTimeoutException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

internal typealias LyricLookup = suspend (OnlineLyricKey) -> OnlineLyricResult

internal fun netEaseTrackId(track: CatalogTrack?): String? = track?.takeIf {
    it.provider.equals("netease", true)
}?.providerTrackId?.takeIf { it.length in 1..20 && it[0] != '0' && it.all { ch -> ch in '0'..'9' } }

/**
 * One request per eligible source for this recording; no track URIs or library scans.
 * Local picks never enter this class. An automatically discovered local line is only the
 * fallback: don't let a fast line result win the desktop word-timing race. Sources that
 * can only provide lines (QQ when word support is absent) are queried last, on demand.
 */
internal class OnlineLyricSources(
    private val sources: List<LyricLookup>,
    private val lineFallbacks: List<LyricLookup> = emptyList(),
    private val sourceTimeoutMs: Long = 12_500L,
    private val lineGraceMs: Long = 3_800L,
) {
    private suspend fun request(source: LyricLookup, key: OnlineLyricKey): OnlineLyricResult {
        fun issue(problem: OnlineLyricIssue) = OnlineLyricResult.Unavailable(problem)
        return try {
            withTimeoutOrNull(sourceTimeoutMs) { source(key) } ?: issue(OnlineLyricIssue.TIMEOUT)
        } catch (cancelled: CancellationException) {
            currentCoroutineContext().ensureActive()
            issue(OnlineLyricIssue.TIMEOUT)
        } catch (_: SocketTimeoutException) {
            issue(OnlineLyricIssue.TIMEOUT)
        } catch (_: IOException) {
            issue(OnlineLyricIssue.NETWORK)
        } catch (_: Exception) {
            issue(OnlineLyricIssue.INVALID_RESPONSE)
        }
    }

    suspend fun get(
        key: OnlineLyricKey,
        local: OnlineLyricResult.Found? = null,
        preview: suspend (OnlineLyricResult.Found) -> Unit = {}
    ): OnlineLyricResult {
        if (local?.lines?.hasWordTiming == true) return local
        val outcomes = arrayOfNulls<OnlineLyricResult>(sources.size)
        // Keep ordering for fallback quality ties; completion order matters only for valid word data.
        val words = coroutineScope {
            val done = Channel<Pair<Int, OnlineLyricResult>>(sources.size)
            val jobs = sources.mapIndexed { i, lookup ->
                launch { done.trySend(i to request(lookup, key)) }
            }
            // One provisional line window, never a cutoff for authentic word timing.
            // The same structured scope owns preview + providers, so an early winner
            // or a track change cancels the timer and all remaining work.
            var previewJob: Job? = null
            fun offer(value: OnlineLyricResult.Found?) {
                if (previewJob != null || value == null || value.lines.none { it.text.isNotBlank() }) return
                previewJob = launch {
                    delay(lineGraceMs)
                    preview(value)
                }
            }
            try {
                offer(local)
                repeat(sources.size) {
                    val (i, value) = done.receive()
                    outcomes[i] = value
                    if (value is OnlineLyricResult.Found && value.lines.hasWordTiming) {
                        return@coroutineScope value
                    }
                    if (value is OnlineLyricResult.Found) offer(value)
                }
                null
            } finally {
                previewJob?.cancel()
                jobs.forEach { it.cancel() }
                done.cancel()
            }
        }
        if (words != null) return words

        var plain: OnlineLyricResult.Found? = null
        var uncertain: OnlineLyricResult.Unavailable? = null
        var definitive: OnlineLyricResult.Unavailable? = null
        fun collect(value: OnlineLyricResult): OnlineLyricResult.Found? {
            when (value) {
                is OnlineLyricResult.Found -> when {
                    value.lines.any { it.text.isNotBlank() } -> return value
                    value.plainLines.any { it.isNotBlank() } -> if (plain == null) plain = value
                    else -> if (uncertain == null) uncertain = OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
                }
                is OnlineLyricResult.Unavailable -> when {
                    value.issue.definitive -> if (definitive == null) definitive = value
                    uncertain == null || uncertain?.issue == OnlineLyricIssue.MISMATCH || uncertain?.issue == OnlineLyricIssue.AMBIGUOUS ->
                        uncertain = value
                }
            }
            return null
        }
        if (local != null) collect(local)?.let { return it }
        for (value in outcomes.filterNotNull()) collect(value)?.let { return it }
        for (lookup in lineFallbacks) {
            currentCoroutineContext().ensureActive()
            collect(request(lookup, key))?.let { return it }
        }
        return plain ?: uncertain ?: definitive ?: OnlineLyricResult.Unavailable(OnlineLyricIssue.PROVIDER)
    }

    companion object {
        /** The caller must opt in each additional provider. No dummy QQ source or client-side key. */
        fun desktop(
            netEase: DesktopNetEaseLyrics? = null,
            providerTrackId: String? = null,
            qqTransport: QqLyricsTransport? = null,
            unison: UnisonOnlineLyrics? = null,
            lrclib: LyricLookup = OfficialOnlineLyrics.shared::get,
            amll: AmllOnlineLyrics? = null,
            amllIds: AmllIds = AmllIds(),
        ): OnlineLyricSources {
            val primary = mutableListOf<LyricLookup>()
            val fallback = mutableListOf<LyricLookup>()
            if (amll != null) primary.add { key -> amll.get(key, amllIds) }
            if (netEase != null) primary.add { key -> netEase.lookup(key, providerTrackId).result }
            if (qqTransport != null) {
                val qq = DesktopQqLyrics(qqTransport)
                if (qqTransport.supportsWords) primary.add(qq::word)
                fallback.add(qq::line)
            }
            primary.add(lrclib)
            if (unison != null) fallback.add(unison::get)
            return OnlineLyricSources(primary, fallback)
        }
    }
}
