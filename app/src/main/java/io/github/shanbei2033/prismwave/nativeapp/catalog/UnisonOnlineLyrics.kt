package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.io.IOException
import java.io.StringReader
import java.net.SocketTimeoutException
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.util.Locale
import javax.xml.parsers.SAXParserFactory
import kotlin.math.abs
import kotlin.random.Random
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject
import org.xml.sax.Attributes
import org.xml.sax.InputSource
import org.xml.sax.SAXException
import org.xml.sax.helpers.DefaultHandler

internal data class OnlineLyricCredit(val sourceUrl: String, val contributor: String, val contributorUrl: String, val sourceName: String = "Unison")

private const val UnisonHost = "unison.betterlyrics.org"
private const val MaxTtml = 96 * 1024
private const val MaxOnlineLines = 2_000
private const val MaxTrackMs = 3_602_000L
private val videoId = Regex("[A-Za-z0-9_-]{11}")
private val contributorId = Regex("[a-fA-F0-9]{64}")
private val xmlDeclarations = Regex("<\\s*!\\s*(DOCTYPE|ENTITY)", RegexOption.IGNORE_CASE)

/** Checks the upstream identity and both required attribution links before exposing payload text. */
internal fun interpretUnison(key: OnlineLyricKey, response: LyricHttpResult): OnlineLyricResult {
    fun stop(issue: OnlineLyricIssue) = OnlineLyricResult.Unavailable(issue)
    return when (response.status) {
        404 -> stop(OnlineLyricIssue.NOT_FOUND)
        429 -> stop(OnlineLyricIssue.THROTTLED)
        200 -> {
            val bytes = response.body ?: return stop(OnlineLyricIssue.INVALID_RESPONSE)
            if (bytes.size > 512 * 1024 ||
                !response.contentType.orEmpty().substringBefore(';').trim().equals("application/json", true)) {
                return stop(OnlineLyricIssue.INVALID_RESPONSE)
            }
            try {
                val root = JSONObject(bytes.decodeToString(throwOnInvalidSequence = true))
                val row = root.optJSONObject("data") ?: return stop(OnlineLyricIssue.INVALID_RESPONSE)
                if (!root.optBoolean("success") || row.optBoolean("hidden")) return stop(OnlineLyricIssue.INVALID_RESPONSE)
                val upstreamName = row.optNonNullString("song")
                val upstreamArtist = row.optNonNullString("artist")
                val artist = key.artist ?: return stop(OnlineLyricIssue.AMBIGUOUS)
                val artistMatches = canonical(upstreamArtist) == canonical(artist) ||
                    sameArtistEntity(artist, upstreamArtist)
                val duration = row.optDouble("duration")
                val album = (row.opt("album") as? String).orEmpty()
                val matchOrigin = root.optNonNullString("matchedBy").ifBlank { row.optNonNullString("matchedBy") }
                if (canonical(upstreamName) != canonical(key.title) || !artistMatches ||
                    (key.durationSeconds != null && duration.isFinite() && abs(key.durationSeconds - duration) > 2) ||
                    (key.album != null && album.isNotBlank() && canonical(album) != canonical(key.album)) ||
                    matchOrigin.equals("linked_video", true)) return stop(OnlineLyricIssue.AMBIGUOUS)

                val video = row.optNonNullString("videoId").takeIf(videoId::matches)
                    ?: return stop(OnlineLyricIssue.INVALID_RESPONSE)
                val author = row.optJSONObject("submitter") ?: return stop(OnlineLyricIssue.INVALID_RESPONSE)
                val curator = author.optNonNullString("keyId").takeIf(contributorId::matches)
                    ?: return stop(OnlineLyricIssue.INVALID_RESPONSE)
                val creditName = author.optNonNullString("displayName").trim()
                    .takeIf { it.length in 1..120 && it.none(Char::isISOControl) }
                    ?: return stop(OnlineLyricIssue.INVALID_RESPONSE)
                val credit = OnlineLyricCredit("https://$UnisonHost/song/$video", creditName,
                    "https://$UnisonHost/curator/$curator")
                val content = (row.opt("lyrics") as? String).orEmpty()
                if (content.length !in 1..MaxTtml) return stop(OnlineLyricIssue.INVALID_RESPONSE)
                val ceiling = key.durationSeconds?.let { ((it + 2.0) * 1_000).toLong() } ?: MaxTrackMs
                val lyric = when (row.optNonNullString("format").lowercase(Locale.ROOT)) {
                    "ttml" -> parseUnisonTtml(content)
                    "lrc", "plain" -> parseLocalLyricText(content)
                    else -> return stop(OnlineLyricIssue.INVALID_RESPONSE)
                }
                val bounded = lyric.lines.filter { it.startMs in 0..ceiling }.take(MaxOnlineLines)
                if (bounded.isEmpty() && lyric.plainLines.isEmpty()) stop(OnlineLyricIssue.INVALID_RESPONSE)
                else OnlineLyricResult.Found(bounded, lyric.plainLines, credit)
            } catch (_: org.json.JSONException) {
                stop(OnlineLyricIssue.INVALID_RESPONSE)
            } catch (_: java.nio.charset.CharacterCodingException) {
                stop(OnlineLyricIssue.INVALID_RESPONSE)
            }
        }
        401, 403 -> stop(OnlineLyricIssue.ACCESS_DENIED)
        else -> stop(OnlineLyricIssue.PROVIDER)
    }
}

internal fun parseUnisonTtml(content: String): LocalLyricText {
    if (content.length !in 1..MaxTtml || xmlDeclarations.containsMatchIn(content)) return LocalLyricText()
    val timed = ArrayList<TimedLyric>()
    val plain = ArrayList<String>()
    var depth = 0
    var pDepth = -1
    var bodyDepth = -1
    var skipDepth = -1
    var text = StringBuilder()
    var lineTime: Long? = null
    var sawTtml = false
    // TTML source data is parsed in-process: no child docs, DTD, stateful entities or external links.
    val handler = object : DefaultHandler() {
        override fun resolveEntity(publicId: String?, systemId: String?): InputSource {
            throw SAXException("External XML content not allowed")
        }

        override fun startElement(uri: String?, localName: String?, qName: String?, attrs: Attributes) {
            if (++depth > 30) throw SAXException("TTML depth exceeded")
            if (skipDepth > 0) return
            val role = attrs.getValue("http://www.w3.org/ns/ttml#metadata", "role") ?: attrs.getValue("role")
            if (role?.startsWith("x-") == true || role in setOf("translation", "background", "romanization")) {
                skipDepth = depth
                return
            }
            when (localName ?: qName) {
                "tt" -> if (depth == 1) sawTtml = uri == "http://www.w3.org/ns/ttml"
                "body" -> if (sawTtml) bodyDepth = depth
                "p" -> if (bodyDepth > 0 && pDepth < 0) {
                    pDepth = depth
                    lineTime = unisonTimeMs(attrs.getValue("begin"))
                    text = StringBuilder()
                }
                "br" -> if (pDepth > 0) text.append(' ')
            }
        }

        override fun characters(chars: CharArray, offset: Int, length: Int) {
            if (pDepth > 0 && skipDepth < 0 && text.length + length <= MaxTtml) text.append(chars, offset, length)
        }

        override fun endElement(uri: String?, localName: String?, qName: String?) {
            if (skipDepth == depth) skipDepth = -1
            if (pDepth == depth) {
                val clean = text.toString().trim().replace(Regex("[\\p{Z}\\s]+"), " ")
                if (clean.isNotEmpty() && plain.size < MaxOnlineLines) {
                    plain += clean
                    lineTime?.let { timed += TimedLyric(it, clean) }
                }
                pDepth = -1
            }
            if (bodyDepth == depth) bodyDepth = -1
            depth--
        }
    }
    return try {
        val reader = SAXParserFactory.newInstance().apply {
            isNamespaceAware = true
        }.newSAXParser().xmlReader
        reader.setFeature("http://xml.org/sax/features/external-general-entities", false)
        reader.setFeature("http://xml.org/sax/features/external-parameter-entities", false)
        reader.entityResolver = handler
        reader.contentHandler = handler
        reader.errorHandler = handler
        reader.parse(InputSource(StringReader(content)))
        if (sawTtml && timed.isNotEmpty()) LocalLyricText(timed.sortedBy(TimedLyric::startMs))
        else if (sawTtml) LocalLyricText(plainLines = plain) else LocalLyricText()
    } catch (_: Exception) {
        LocalLyricText()
    }
}

private fun unisonTimeMs(v: String?): Long? {
    val t = v?.trim()?.takeIf { it.length in 1..24 } ?: return null
    val seconds = when {
        t.endsWith("ms") -> t.removeSuffix("ms").toDoubleOrNull()?.div(1_000)
        t.endsWith("s") -> t.removeSuffix("s").toDoubleOrNull()
        ':' in t -> {
            val p = t.split(':')
            if (p.size !in 2..3) return null
            val s = p.last().toDoubleOrNull()?.takeIf { it in 0.0..<60.0 } ?: return null
            val m = p[p.lastIndex - 1].toLongOrNull()?.takeIf { it in 0..59 } ?: return null
            val h = if (p.size == 3) p[0].toLongOrNull()?.takeIf { it in 0..1 } ?: return null else 0L
            h * 3600 + m * 60 + s
        }
        else -> t.toDoubleOrNull()
    } ?: return null
    return (seconds * 1000).takeIf { it.isFinite() && it in 0.0..MaxTrackMs.toDouble() }?.toLong()
}

internal fun unisonQuery(key: OnlineLyricKey): URL? {
    val artist = key.artist ?: return null
    fun enc(value: String) = URLEncoder.encode(value, Charsets.UTF_8.name())
    return URI("https://$UnisonHost/lyrics?song=${enc(key.title)}&artist=${enc(artist)}" +
        (key.album?.let { "&album=${enc(it)}" } ?: "") +
        (key.durationSeconds?.let { "&duration=${it.toLong()}" } ?: "")).toURL()
}

/** Bounded private-session cache, source-wide pacing, no unauthenticated writes or automatic request replay. */
internal class UnisonOnlineLyrics(
    private val transport: suspend (URL, String?) -> LyricHttpResult = { url, etag ->
        requestLyricsHttps(url, UnisonHost, etag)
    },
    private val now: () -> Long = { System.nanoTime() / 1_000_000L }
) {
    private data class Entry(val result: OnlineLyricResult.Found, val etag: String?, val until: Long)
    private val mutex = Mutex()
    private val cache = LinkedHashMap<OnlineLyricKey, Entry>(16, .75f, true)
    private var notBefore: Long? = null
    private var embargo = false

    suspend fun get(key: OnlineLyricKey): OnlineLyricResult = mutex.withLock {
        val url = unisonQuery(key) ?: return@withLock OnlineLyricResult.Unavailable(OnlineLyricIssue.AMBIGUOUS)
        val nowMs = now()
        val prior = cache[key]
        if (prior != null && nowMs < prior.until) return@withLock prior.result
        val gate = notBefore
        if (gate != null && nowMs < gate) {
            if (embargo) return@withLock OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED)
            kotlinx.coroutines.delay(gate - nowMs)
        }
        embargo = false
        fun store(result: OnlineLyricResult.Found, etag: String?) {
            cache[key] = Entry(result, etag?.takeIf { it.length in 1..128 && it.none(Char::isISOControl) },
                now() + 15 * 60 * 1_000L)
            while (cache.size > 16) cache.remove(cache.entries.first().key)
        }
        try {
            val response = transport(url, prior?.etag)
            if (response.status == 304 && prior != null) {
                store(prior.result, prior.etag)
                prior.result
            } else {
                if (response.status == 429 || response.status == 503) {
                    val wait = parseRetryAfterMilliseconds(response.retryAfter, System.currentTimeMillis())
                        ?: if (response.status == 429) 60_000L else 3_000L
                    val jitter = Random.nextLong((wait / 5L).coerceIn(0, 3_000L) + 1L)
                    val adjusted = if (wait > Long.MAX_VALUE - jitter) Long.MAX_VALUE else wait + jitter
                    notBefore = if (adjusted > Long.MAX_VALUE - now()) Long.MAX_VALUE else now() + adjusted
                    embargo = true
                }
                interpretUnison(key, response).also { if (it is OnlineLyricResult.Found) store(it, response.etag) }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: SocketTimeoutException) {
            OnlineLyricResult.Unavailable(OnlineLyricIssue.TIMEOUT)
        } catch (_: IOException) {
            OnlineLyricResult.Unavailable(OnlineLyricIssue.NETWORK)
        } finally {
            val nextSpacing = now() + 500L
            notBefore = notBefore?.let { maxOf(it, nextSpacing) } ?: nextSpacing
        }
    }

    companion object { val shared by lazy { UnisonOnlineLyrics() } }
}
