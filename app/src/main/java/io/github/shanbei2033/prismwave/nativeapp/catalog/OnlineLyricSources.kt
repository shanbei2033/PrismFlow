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
    private val sourceTimeoutMs: Long = 8_000L,
    private val lineGraceMs: Long = 3_800L,
    private val providerNames: List<String> = sources.indices.map { "lyric-source-$it" },
    private val fallbackProviderNames: List<String> = lineFallbacks.indices.map { "lyric-fallback-$it" },
) {
    private suspend fun request(provider: String, source: LyricLookup, key: OnlineLyricKey): OnlineLyricResult {
        fun issue(problem: OnlineLyricIssue) = OnlineLyricResult.Unavailable(problem)
        val startedAt = System.nanoTime()
        fun report(result: OnlineLyricResult, retry: String = "none") {
            OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(provider, parse = when {
                (result as? OnlineLyricResult.Unavailable)?.issue == OnlineLyricIssue.INVALID_RESPONSE -> "invalid"
                result is OnlineLyricResult.Found -> "valid"
                else -> "n/a"
            }, cache = "bypass", retry = retry,
                elapsedMs = (System.nanoTime() - startedAt) / 1_000_000L,
                failure = when (result) {
                    is OnlineLyricResult.Found -> OnlineLookupFailure.NONE
                    is OnlineLyricResult.Unavailable -> when (result.issue) {
                        OnlineLyricIssue.NOT_FOUND, OnlineLyricIssue.INSTRUMENTAL,
                        OnlineLyricIssue.NOT_SYNCHRONIZED -> OnlineLookupFailure.NO_MATCH
                        OnlineLyricIssue.ACCESS_DENIED -> OnlineLookupFailure.PERMISSION
                        OnlineLyricIssue.THROTTLED -> OnlineLookupFailure.RATE_LIMIT
                        OnlineLyricIssue.INVALID_RESPONSE -> OnlineLookupFailure.PARSE
                        OnlineLyricIssue.NETWORK, OnlineLyricIssue.TIMEOUT, OnlineLyricIssue.PROVIDER ->
                            OnlineLookupFailure.TRANSIENT
                        else -> OnlineLookupFailure.OTHER
                    }
                }))
        }
        return try {
            val result = withTimeoutOrNull(sourceTimeoutMs) { source(key) } ?: issue(OnlineLyricIssue.TIMEOUT)
            report(result, if (result is OnlineLyricResult.Unavailable &&
                result.issue in setOf(OnlineLyricIssue.TIMEOUT, OnlineLyricIssue.NETWORK, OnlineLyricIssue.PROVIDER))
                "scheduled" else "none")
            result
        } catch (cancelled: CancellationException) {
            currentCoroutineContext().ensureActive()
            issue(OnlineLyricIssue.TIMEOUT).also { report(it, "scheduled") }
        } catch (_: SocketTimeoutException) {
            issue(OnlineLyricIssue.TIMEOUT).also { report(it, "scheduled") }
        } catch (_: IOException) {
            issue(OnlineLyricIssue.NETWORK).also { report(it, "scheduled") }
        } catch (_: Exception) {
            issue(OnlineLyricIssue.INVALID_RESPONSE).also { report(it) }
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
                launch { done.trySend(i to request(providerNames.getOrElse(i) { "lyric-source-$i" }, lookup, key)) }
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
        val retryableIssues = setOf(OnlineLyricIssue.NETWORK, OnlineLyricIssue.TIMEOUT, OnlineLyricIssue.PROVIDER)
        fun collect(value: OnlineLyricResult): OnlineLyricResult.Found? {
            when (value) {
                is OnlineLyricResult.Found -> when {
                    value.lines.any { it.text.isNotBlank() } -> return value
                    value.plainLines.any { it.isNotBlank() } -> if (plain == null) plain = value
                    else -> if (uncertain == null) uncertain = OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
                }
                is OnlineLyricResult.Unavailable -> when {
                    value.issue.definitive -> if (definitive == null) definitive = value
                    uncertain == null ||
                        uncertain?.issue == OnlineLyricIssue.MISMATCH ||
                        uncertain?.issue == OnlineLyricIssue.AMBIGUOUS ||
                        (value.issue in retryableIssues && uncertain?.issue !in retryableIssues &&
                            uncertain?.issue != OnlineLyricIssue.THROTTLED) ->
                        uncertain = value
                }
            }
            return null
        }
        if (local != null) collect(local)?.let { return it }
        for (value in outcomes.filterNotNull()) collect(value)?.let { return it }
        for ((index, lookup) in lineFallbacks.withIndex()) {
            currentCoroutineContext().ensureActive()
            collect(request(fallbackProviderNames.getOrElse(index) { "lyric-fallback-$index" }, lookup, key))?.let { return it }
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
            gdStudio: GdStudioApi? = null,
        ): OnlineLyricSources {
            val primary = mutableListOf<LyricLookup>()
            val fallback = mutableListOf<LyricLookup>()
            val primaryNames = mutableListOf<String>()
            val fallbackNames = mutableListOf<String>()
            if (amll != null) { primary.add { key -> amll.get(key, amllIds) }; primaryNames.add("amll") }
            if (netEase != null) { primary.add { key -> netEase.lookup(key, providerTrackId).result }; primaryNames.add("netease-lyrics") }
            if (qqTransport != null) {
                val qq = DesktopQqLyrics(qqTransport)
                if (qqTransport.supportsWords) { primary.add(qq::word); primaryNames.add("qq-lyrics") }
                fallback.add(qq::line)
                fallbackNames.add("qq-lyrics")
            }
            primary.add(lrclib)
            primaryNames.add("lrclib")
            if (gdStudio != null) { fallback.add(gdStudio::lookupLyrics); fallbackNames.add("gdstudio-lyrics") }
            if (unison != null) { fallback.add(unison::get); fallbackNames.add("unison") }
            return OnlineLyricSources(primary, fallback, providerNames = primaryNames,
                fallbackProviderNames = fallbackNames)
        }
    }
}
