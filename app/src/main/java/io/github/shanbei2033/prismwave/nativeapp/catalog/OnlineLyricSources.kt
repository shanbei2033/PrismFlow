package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.io.IOException
import java.net.SocketTimeoutException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

internal typealias LyricLookup = suspend (OnlineLyricKey) -> OnlineLyricResult

internal data class OnlineLyricCandidate(
    val id: String,
    val title: String,
    val artist: String,
    val album: String = "",
    val source: String,
    val durationMs: Long = 0L,
    val hasWordTiming: Boolean = false,
    val synced: Boolean = true,
    val previewLine: String = "",
    val lines: List<TimedLyric> = emptyList(),
    val plainLines: List<String> = emptyList(),
    val credit: OnlineLyricCredit? = null,
    val fetchLyrics: (suspend () -> OnlineLyricResult)? = null,
)

/**
 * Pure cross-source interleaving, deduplication, and ranking for manual & artist-only lyric searches.
 * When [artistOnly] is true, never filters out songs whose titles differ (e.g. original Japanese/Korean titles
 * for a track whose local title was translated into English/Chinese).
 */
internal fun mergeCustomLyricCandidates(
    batches: List<List<OnlineLyricCandidate>>,
    queryTitle: String,
    queryArtist: String,
    artistOnly: Boolean,
    limit: Int = 20,
): List<OnlineLyricCandidate> {
    val cleanTitle = if (artistOnly) null else OnlineLyricKey.sanitizeField(queryTitle)
    val cleanArtist = OnlineLyricKey.sanitizeField(queryArtist)
    val normTitle = cleanTitle?.let(::canonical)
    val normArtist = cleanArtist?.let(::canonical)

    fun rankScore(item: OnlineLyricCandidate): Int {
        var score = 0
        if (normArtist != null) {
            if (sameArtistEntity(cleanArtist, item.artist)) score += 45
            else if (canonical(item.artist).contains(normArtist) || normArtist.contains(canonical(item.artist))) score += 22
        }
        if (!artistOnly && normTitle != null) {
            val candTitle = canonical(item.title)
            if (candTitle == normTitle) score += 50
            else if (candTitle.contains(normTitle) || normTitle.contains(candTitle)) score += 24
        }
        if (item.hasWordTiming) score += 12
        else if (item.synced) score += 6
        if (!isCoverOrTributeNoise(item.title, item.album, item.artist)) score += 8
        return score
    }

    val sortedBatches = batches.map { batch ->
        batch.filter { it.title.isNotBlank() }.sortedByDescending(::rankScore)
    }.filter { it.isNotEmpty() }
    if (sortedBatches.isEmpty()) return emptyList()

    val merged = ArrayList<OnlineLyricCandidate>(limit.coerceAtLeast(1))
    val seen = LinkedHashSet<Triple<String, String, String>>()
    var depth = 0
    while (merged.size < limit) {
        var addedAtDepth = false
        for (batch in sortedBatches) {
            if (depth < batch.size) {
                val cand = batch[depth]
                val dedupeKey = Triple(canonical(cand.title), canonical(cand.artist), canonical(cand.source))
                if (seen.add(dedupeKey)) {
                    merged.add(cand)
                    if (merged.size >= limit) break
                }
                addedAtDepth = true
            }
        }
        if (!addedAtDepth) break
        depth++
    }
    return merged
}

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
    private val translationGraceMs: Long = 1_200L,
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

    private fun extractChineseTranslations(result: OnlineLyricResult?): List<TimedLyric> {
        val found = result as? OnlineLyricResult.Found ?: return emptyList()
        val trans = found.lines.mapNotNull { row ->
            val t = row.translation?.trim()?.takeIf(String::isNotEmpty) ?: return@mapNotNull null
            TimedLyric(row.startMs, t)
        }
        return if (trans.isNotEmpty() && containsHanCharacters(trans)) trans else emptyList()
    }

    private fun applyChineseBackfill(
        winner: OnlineLyricResult.Found,
        candidate: OnlineLyricResult?,
    ): OnlineLyricResult.Found {
        val trans = extractChineseTranslations(candidate)
        if (trans.isEmpty()) return winner
        val merged = attachTranslationsByTimestamp(winner.lines, trans)
        return if (merged.any { !it.translation.isNullOrBlank() }) winner.copy(lines = merged) else winner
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
                val translatorIndices = sources.indices.filter { idx ->
                    providerNames.getOrElse(idx) { "lyric-source-$idx" } != "lrclib"
                }.toSet()
                var remainingTranslators = translatorIndices.size
                var received = 0
                while (received < sources.size) {
                    val (i, value) = done.receive()
                    received++
                    if (i in translatorIndices) remainingTranslators--
                    outcomes[i] = value
                    if (value is OnlineLyricResult.Found && value.lines.hasWordTiming) {
                        var best: OnlineLyricResult.Found = value
                        if (needsChineseTranslationBackfill(best.lines)) {
                            for (prior in outcomes) {
                                if (prior != null && prior !== value) {
                                    best = applyChineseBackfill(best, prior)
                                    if (!needsChineseTranslationBackfill(best.lines)) break
                                }
                            }
                        }
                        if (needsChineseTranslationBackfill(best.lines) &&
                            remainingTranslators > 0 &&
                            translationGraceMs > 0L
                        ) {
                            previewJob?.cancel()
                            previewJob = null
                            preview(best)
                            val remaining = sources.size - received
                            withTimeoutOrNull(translationGraceMs) {
                                repeat(remaining) {
                                    val (idx, extra) = done.receive()
                                    if (idx in translatorIndices) remainingTranslators--
                                    outcomes[idx] = extra
                                    val enriched = applyChineseBackfill(best, extra)
                                    if (enriched !== best) {
                                        best = enriched
                                        return@withTimeoutOrNull
                                    }
                                    if (remainingTranslators <= 0) return@withTimeoutOrNull
                                }
                            }
                        }
                        return@coroutineScope best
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
        /** The caller opts in each enabled provider. Strictly Tier-1 public sources (zero proprietary keys). */
        fun desktop(
            netEase: DesktopNetEaseLyrics? = null,
            providerTrackId: String? = null,
            qqTransport: QqLyricsTransport? = null,
            unison: UnisonOnlineLyrics? = null,
            lrclib: LyricLookup? = OfficialOnlineLyrics.shared::get,
            amll: AmllOnlineLyrics? = null,
            amllIds: AmllIds = AmllIds(),
            gdStudio: GdStudioApi? = null,
            amllStatic: AmllStaticTtmlLyrics? = null,
            lunaBeat: LunaBeatTtmlLyrics? = null,
            zennmn: ZennmnTtmlLyrics? = null,
            qqPublicLrc: PublicQqLrcLyrics? = null,
            qqSongMid: String? = null,
            kugouPublicLrc: PublicKugouLrcLyrics? = null,
        ): OnlineLyricSources {
            val primary = mutableListOf<LyricLookup>()
            val fallback = mutableListOf<LyricLookup>()
            val primaryNames = mutableListOf<String>()
            val fallbackNames = mutableListOf<String>()
            if (amll != null) {
                primary.add { key -> amll.get(key, amllIds, ItunesAppleMusicIdLookup.shared) }
                primaryNames.add("amll")
            }
            if (amllStatic != null) {
                primary.add { key -> amllStatic.get(key, amllIds) }
                primaryNames.add("amll-static")
            }
            if (lunaBeat != null) { primary.add { key -> lunaBeat.get(key) }; primaryNames.add("lunabeat") }
            if (zennmn != null) { primary.add { key -> zennmn.get(key) }; primaryNames.add("zennmn") }
            if (netEase != null) { primary.add { key -> netEase.lookup(key, providerTrackId).result }; primaryNames.add("netease-lyrics") }
            if (qqTransport != null) {
                val qq = DesktopQqLyrics(qqTransport)
                if (qqTransport.supportsWords) { primary.add(qq::word); primaryNames.add("qq-lyrics") }
                fallback.add(qq::line)
                fallbackNames.add("qq-lyrics")
            }
            if (lrclib != null) {
                primary.add(lrclib)
                primaryNames.add("lrclib")
            }
            if (qqPublicLrc != null) { fallback.add { key -> qqPublicLrc.get(key, qqSongMid) }; fallbackNames.add("qq-lrc") }
            if (kugouPublicLrc != null) { fallback.add { key -> kugouPublicLrc.get(key) }; fallbackNames.add("kugou-lrc") }
            if (gdStudio != null) { fallback.add(gdStudio::lookupLyrics); fallbackNames.add("gdstudio-lyrics") }
            if (unison != null) { fallback.add(unison::get); fallbackNames.add("unison") }
            return OnlineLyricSources(primary, fallback, providerNames = primaryNames,
                fallbackProviderNames = fallbackNames)
        }

        /**
         * Queries all enabled lyric providers in parallel for editable Title/Artist or 1-tap artist-only
         * candidate picking, returning interleaved deduplicated candidates up to [limit].
         */
        suspend fun searchCustomCandidates(
            title: String,
            artist: String,
            artistOnly: Boolean,
            netEase: DesktopNetEaseLyrics? = null,
            qqPublicLrc: PublicQqLrcLyrics? = null,
            kugouPublicLrc: PublicKugouLrcLyrics? = null,
            lrclib: OfficialOnlineLyrics? = OfficialOnlineLyrics.shared,
            timeoutMs: Long = 8_000L,
            limit: Int = 20,
        ): List<OnlineLyricCandidate> {
            val effectiveArtistOnly = artistOnly || (title.isBlank() && artist.isNotBlank())
            val effectiveTitle = if (effectiveArtistOnly) "" else title.trim()
            val effectiveArtist = artist.trim()
            if (effectiveTitle.isEmpty() && effectiveArtist.isEmpty()) return emptyList()

            val providers: List<suspend () -> List<OnlineLyricCandidate>> = buildList {
                if (netEase != null) add { netEase.searchCandidates(effectiveTitle, effectiveArtist, effectiveArtistOnly) }
                if (qqPublicLrc != null) add { qqPublicLrc.searchCustomCandidates(effectiveTitle, effectiveArtist, effectiveArtistOnly) }
                if (lrclib != null) add { lrclib.searchCandidates(effectiveTitle, effectiveArtist, effectiveArtistOnly) }
                if (kugouPublicLrc != null) add { kugouPublicLrc.searchCustomCandidates(effectiveTitle, effectiveArtist, effectiveArtistOnly) }
            }
            if (providers.isEmpty()) return emptyList()

            val batches = coroutineScope {
                providers.map { search ->
                    async {
                        try {
                            withTimeoutOrNull(timeoutMs) { search() }.orEmpty()
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                            emptyList()
                        }
                    }
                }.map { it.await() }
            }
            return mergeCustomLyricCandidates(
                batches = batches,
                queryTitle = effectiveTitle,
                queryArtist = effectiveArtist,
                artistOnly = effectiveArtistOnly,
                limit = limit,
            )
        }
    }
}
