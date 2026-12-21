package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.net.URL
import java.net.URLEncoder
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject
import kotlin.math.abs

private const val AMLL_HOST = "api.amll.dev"
private const val MAX_ID = 9_007_199_254_740_991L
private val isrcPattern = Regex("[A-Z]{2}[A-Z0-9]{3}[0-9]{7}")

internal data class AmllIds(
    val qqMid: String? = null,
    val ncm: String? = null,
    val isrc: String? = null,
    val appleMusicIds: List<String> = emptyList(),
) {
    fun lookups(): List<Pair<String, String>> = buildList {
        qqMid?.takeIf { it.matches(Regex("[A-Za-z0-9]{14}")) }?.let { add("qqMusicId" to it) }
        ncm?.takeIf { it.matches(Regex("[1-9][0-9]{0,19}")) }?.let { add("ncmMusicId" to it) }
        isrc?.replace("-", "")?.uppercase()?.takeIf(isrcPattern::matches)?.let { add("isrc" to it) }
        appleMusicIds.asSequence()
            .filter { it.matches(Regex("[1-9][0-9]{0,19}")) }
            .distinct()
            .take(3)
            .forEach { add("appleMusicId" to it) }
    }
    companion object {
        fun from(track: CatalogTrack?) = AmllIds(
            qqMid = track?.takeIf { it.provider.equals("qq", true) }?.providerTrackId,
            ncm = netEaseTrackId(track),
            isrc = track?.isrc,
        )
    }
}

private fun JSONObject.names(field: String): List<String> {
    val array = optJSONArray(field) ?: return emptyList()
    return (0 until minOf(array.length(), 128)).mapNotNull { i ->
        (array.opt(i) as? String)?.trim()?.takeIf { it.length in 1..300 && it.none(Char::isISOControl) }
    }
}

private val amllArtistSplit = Regex("""(?:\s*(?:[,，、;；&＆~～]|\b(?:feat\.?|ft\.?|featuring)\b)\s*|\s*/\s*)""", RegexOption.IGNORE_CASE)

private fun JSONObject.accepts(key: OnlineLyricKey): Boolean {
    val targetTitle = canonical(foldToSimplifiedChinese(key.title))
    val targetCore = ttmlNormalizedKey(key.title)
    val targetVersions = ttmlVersionTags(key.title)
    val titleOk = names("musicNames").any { cand ->
        val folded = canonical(foldToSimplifiedChinese(cand))
        folded == targetTitle || (key.artist != null && targetCore.isNotEmpty() &&
            ttmlNormalizedKey(cand) == targetCore && ttmlVersionTags(cand) == targetVersions)
    }
    if (!titleOk) return false
    val rawArtists = names("artistNames")
    val artists = rawArtists.map { canonical(foldToSimplifiedChinese(it)) }
    if (artists.isEmpty()) return false
    val artist = key.artist ?: return true
    val foldedArtist = canonical(foldToSimplifiedChinese(artist))
    if (foldedArtist in artists) return true
    val parts = artist.split(amllArtistSplit).map { canonical(foldToSimplifiedChinese(it)) }.filter { it.isNotEmpty() }
    if (parts.isNotEmpty() && artists.containsAll(parts)) return true
    val joinedUpstream = rawArtists.joinToString(", ")
    return sameArtistEntity(foldToSimplifiedChinese(artist), foldToSimplifiedChinese(joinedUpstream))
}

private fun JSONObject.anchors() = sequenceOf("qqMusicIds", "ncmMusicIds", "isrcs", "spotifyIds", "appleMusicIds")
    .flatMap { field -> names(field).map { "$field:$it" } }.toSet()

private class AmllFault(val issue: OnlineLyricIssue = OnlineLyricIssue.INVALID_RESPONSE) : Exception()
private fun malformed(): Nothing = throw AmllFault()
private fun failed(issue: OnlineLyricIssue) = OnlineLyricResult.Unavailable(issue)
private fun requestUrl(route: String, arguments: List<Pair<String, String>>) =
    URL("https://$AMLL_HOST/v1/lyrics/$route?" + arguments.joinToString("&") { (field, value) ->
        field + "=" + URLEncoder.encode(value, Charsets.UTF_8.name())
    })

/** Public community API only, not a Tencent/NetEase proxy. Lookup covers one consented, current song. */
internal class AmllOnlineLyrics(
    private val transport: suspend (URL) -> LyricHttpResult = { requestLyricsHttps(it, AMLL_HOST) },
    private val clock: () -> Long = { System.nanoTime() / 1_000_000 }
) {
    private val lock = Mutex()
    private val cache = LinkedHashMap<Pair<OnlineLyricKey, AmllIds>, Pair<Long, OnlineLyricResult.Found>>(12, .75f, true)
    private var nextRequest: Long? = null
    private var blockedUntil: Long? = null
    suspend fun clear() = lock.withLock { cache.clear() }

    private suspend fun read(url: URL): JSONObject? {
        currentCoroutineContext().ensureActive()
        val now = clock()
        if (blockedUntil?.let { now < it } == true) throw AmllFault(OnlineLyricIssue.THROTTLED)
        nextRequest?.let { if (now < it) delay(it - now) }
        nextRequest = clock() + 250
        val reply = transport(url)
        currentCoroutineContext().ensureActive()
        when (reply.status) {
            404 -> return null
            429 -> {
                val retry = parseRetryAfterMilliseconds(reply.retryAfter, System.currentTimeMillis()) ?: 60_000L
                blockedUntil = clock() + retry.coerceIn(1000L, 3_600_000L)
                throw AmllFault(OnlineLyricIssue.THROTTLED)
            }
            200 -> Unit
            401, 403 -> throw AmllFault(OnlineLyricIssue.ACCESS_DENIED)
            else -> throw AmllFault(OnlineLyricIssue.PROVIDER)
        }
        val bytes = reply.body ?: malformed()
        if (bytes.size > 524288 || reply.contentType?.substringBefore(';')?.trim()?.equals("application/json", true) != true)
            malformed()
        val root = JSONObject(bytes.decodeToString(throwOnInvalidSequence = true))
        if (root.optInt("status") != 200) malformed()
        return root.optJSONObject("data") ?: malformed()
    }

    private suspend fun byId(id: Pair<String, String>, key: OnlineLyricKey): OnlineLyricResult.Found? {
        val item = read(requestUrl("get", listOf(id))) ?: return null
        val internal = item.optLong("id", -1)
        if (internal !in 1..MAX_ID || item.optNonNullString("format") != "ttml") malformed()
        if (id.first == "id") {
            if (internal.toString() != id.second || !item.accepts(key)) throw AmllFault(OnlineLyricIssue.MISMATCH)
        } else {
            val expectedIds = item.names(id.first + "s").map {
                if (id.first == "isrc") it.replace("-", "").uppercase() else it
            }
            if (id.second !in expectedIds) throw AmllFault(OnlineLyricIssue.MISMATCH)
        }
        val payload = item.opt("lyrics") as? String ?: malformed()
        val parsed = parseAmllTtml(payload) ?: malformed()
        val expected = key.durationSeconds?.times(1000)?.toLong()
        if (expected != null && parsed.lines.last().startMs > expected + 15_000L) throw AmllFault(OnlineLyricIssue.MISMATCH)
        if (id.first == "id" && key.artist == null) {
            val duration = parsed.durationMs
            if (duration == null || expected == null || abs(duration - expected) > 2500)
                throw AmllFault(OnlineLyricIssue.AMBIGUOUS)
        }
        val credit = OnlineLyricCredit("https://github.com/amll-dev/amll-ttml-db",
            item.names("authorUsernames").joinToString(", ").take(240).ifEmpty { "AMLL" },
            "https://github.com/amll-dev/amll-ttml-db/graphs/contributors", "AMLL")
        return OnlineLyricResult.Found(parsed.lines, credit = credit)
    }

    private suspend fun search(key: OnlineLyricKey): OnlineLyricResult.Found? {
        val query = mutableListOf("musicName" to key.title)
        key.artist?.let { artist -> query.add("artistName" to artist.split(amllArtistSplit).first().trim()) }
        query += "pageSize" to "20"
        val data = read(requestUrl("search", query)) ?: throw AmllFault(OnlineLyricIssue.PROVIDER)
        val items = data.optJSONArray("items") ?: malformed()
        val page = data.optJSONObject("pagination") ?: malformed()
        val total = page.optInt("total", -1)
        if (items.length() !in 0..20 || total < items.length()) malformed()
        if (total == 0) return null
        val matches = (0 until items.length()).map { items.getJSONObject(it) }.filter { it.accepts(key) }
        if (matches.isEmpty()) {
            if (page.optBoolean("hasMore") || total > items.length()) throw AmllFault(OnlineLyricIssue.AMBIGUOUS)
            return null
        }
        val albumMatches = key.album?.let { album ->
            matches.filter { row -> row.names("albumNames").any { canonical(it) == canonical(album) } }
        }.orEmpty()
        val rows = albumMatches.ifEmpty { matches }
        val best = rows.maxByOrNull { it.optLong("createdAt") } ?: return null
        // Multiple revisions may describe one recording. Never collapse same-title, unrelated recordings.
        val anchors = best.anchors()
        if (rows.any { it !== best && it.anchors().none(anchors::contains) })
            throw AmllFault(OnlineLyricIssue.AMBIGUOUS)
        val id = best.optLong("id", -1)
        if (id !in 1..MAX_ID) malformed()
        return byId("id" to id.toString(), key)
    }

    suspend fun get(
        key: OnlineLyricKey,
        ids: AmllIds = AmllIds(),
        appleIdLookup: ItunesAppleMusicIdLookup? = null,
    ): OnlineLyricResult = lock.withLock {
        val cacheKey = key to ids
        cache[cacheKey]?.takeIf { clock() < it.first }?.let { return@withLock it.second }
        fun remember(hit: OnlineLyricResult.Found): OnlineLyricResult.Found {
            cache[cacheKey] = (clock() + 15 * 60_000L) to hit
            while (cache.size > 12) cache.remove(cache.keys.first())
            return hit
        }
        try {
            // Multiple platform filters on a single request mean AND, not OR.
            var idFault: AmllFault? = null
            for (id in ids.lookups()) {
                try {
                    byId(id, key)?.let { return@withLock remember(it) }
                } catch (fault: AmllFault) {
                    if (fault.issue == OnlineLyricIssue.THROTTLED || fault.issue == OnlineLyricIssue.ACCESS_DENIED) throw fault
                    if (idFault == null) idFault = fault
                }
            }
            // Share single-flight iTunes appleMusicId lookup asynchronously after direct catalog IDs miss.
            if (appleIdLookup != null && ids.appleMusicIds.isEmpty()) {
                val resolvedAppleIds = try {
                    appleIdLookup.lookupIdentity(key)?.appleMusicIds.orEmpty()
                        .filter { it.matches(Regex("[1-9][0-9]{0,19}")) }
                        .take(3)
                } catch (cancelled: kotlinx.coroutines.CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    emptyList()
                }
                for (aid in resolvedAppleIds) {
                    try {
                        byId("appleMusicId" to aid, key)?.let { return@withLock remember(it) }
                    } catch (fault: AmllFault) {
                        if (fault.issue == OnlineLyricIssue.THROTTLED || fault.issue == OnlineLyricIssue.ACCESS_DENIED) throw fault
                        if (idFault == null) idFault = fault
                    }
                }
            }
            search(key)?.let { return@withLock remember(it) }
            val numbered = key.withoutTrackNumber()
            numbered?.let { clean -> search(clean)?.let { return@withLock remember(it) } }
            (numbered ?: key).withoutDecorativeBrackets()?.let { clean ->
                search(clean)?.let { return@withLock remember(it) }
            }
            idFault?.let { failed(it.issue) } ?: failed(OnlineLyricIssue.NOT_FOUND)
        } catch (fault: AmllFault) { failed(fault.issue) }
          catch (_: org.json.JSONException) { failed(OnlineLyricIssue.INVALID_RESPONSE) }
          catch (_: java.nio.charset.CharacterCodingException) { failed(OnlineLyricIssue.INVALID_RESPONSE) }
          catch (_: java.net.SocketTimeoutException) { failed(OnlineLyricIssue.TIMEOUT) }
          catch (_: java.io.IOException) { failed(OnlineLyricIssue.NETWORK) }
    }

    companion object { val shared by lazy { AmllOnlineLyrics() } }
}

