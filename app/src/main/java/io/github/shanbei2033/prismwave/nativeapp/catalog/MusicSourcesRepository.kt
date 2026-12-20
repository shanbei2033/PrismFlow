package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.Context
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.net.SocketTimeoutException
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.text.Normalizer
import java.util.Locale
import javax.net.ssl.HttpsURLConnection
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject

internal data class ProbeHttpResult(
    val finalUrl: String,
    val statusCode: Int,
    val contentType: String?,
    val contentSize: Long?,
    val sampleBytes: Int,
)

internal fun interface StreamProber {
    suspend fun probe(url: String, headers: Map<String, String>): ProbeHttpResult
}

internal fun interface SourceJsonFetcher {
    suspend fun fetch(url: String): PublicSearchResponse
}

internal fun parseSourceGroupJson(raw: String): SourceGroup? {
    val root = runCatching { JSONObject(raw) }.getOrNull() ?: return null
    val name = root.optNonNullString("name").trim()
    val script = root.optNonNullString("script").takeIf(String::isNotBlank)
    val subscription = root.optNonNullString("subscription").takeIf(String::isNotBlank)
    val builtIn = root.optBoolean("builtIn", false)
    val enabled = root.optBoolean("enabled", false)
    val sourcesArray = root.optJSONArray("sources") ?: return null
    val sources = (0 until minOf(sourcesArray.length(), 12)).mapNotNull { i ->
        val s = sourcesArray.optJSONObject(i) ?: return@mapNotNull null
        val sName = s.optNonNullString("name").trim()
        val provider = s.optNonNullString("provider").trim().lowercase(Locale.ROOT)
        val url = s.optNonNullString("url").trim()
        val urlPath = s.optNonNullString("urlPath").trim().ifBlank { "url" }
        val titlePath = s.optNonNullString("titlePath").trim().takeIf(String::isNotBlank)
        val idPath = s.optNonNullString("idPath").trim().takeIf(String::isNotBlank)
        MusicSource(sName, provider, url, urlPath, titlePath, idPath)
    }
    return SourceGroup(name, sources, enabled, subscription, builtIn, script)
}

internal fun encodeSourceGroupJson(group: SourceGroup): JSONObject {
    val sources = JSONArray()
    group.sources.forEach { s ->
        val obj = JSONObject()
            .put("name", s.name)
            .put("provider", s.provider)
            .put("url", s.url)
            .put("urlPath", s.urlPath)
        s.titlePath?.let { obj.put("titlePath", it) }
        s.idPath?.let { obj.put("idPath", it) }
        sources.put(obj)
    }
    val obj = JSONObject()
        .put("name", group.name)
        .put("sources", sources)
        .put("enabled", group.enabled)
        .put("builtIn", group.builtIn)
    group.subscription?.let { obj.put("subscription", it) }
    group.script?.let { obj.put("script", it) }
    return obj
}

internal fun isValidSourceGroup(group: SourceGroup): Boolean {
    if (group.name.isBlank() || group.name.length > 64) return false
    if (group.sources.isEmpty() || group.sources.size > 12) return false
    return group.sources.all { s ->
        if (s.provider !in SupportedOnlineProviders) return@all false
        if (group.script != null) {
            group.script.length in 1..1_048_576
        } else {
            if (s.url == GDSTUDIO_SENTINEL_URL) return@all true
            val idPos = s.url.indexOf("{id}")
            if (s.urlPath.isBlank() || idPos < 0) return@all false
            val concreteUrl = s.url.replace("{id}", "0")
            if (!isPublicHttpsUrl(concreteUrl)) return@all false
            val uri = runCatching { URI(concreteUrl) }.getOrNull() ?: return@all false
            val authorityEnd = "${uri.scheme}://${uri.rawAuthority}".length
            idPos >= authorityEnd
        }
    }
}

internal const val GDSTUDIO_SENTINEL_URL = "builtin://gdstudio"
internal const val GDSTUDIO_GROUP_NAME = "GDStudio · 在线音源"

internal val BuiltInSourceGroups: List<SourceGroup> = listOf(
    SourceGroup(
        name = GDSTUDIO_GROUP_NAME,
        sources = listOf(
            MusicSource("GDStudio NetEase", "netease", GDSTUDIO_SENTINEL_URL),
            MusicSource("GDStudio Kuwo", "kuwo", GDSTUDIO_SENTINEL_URL),
            MusicSource("GDStudio Joox", "joox", GDSTUDIO_SENTINEL_URL),
            MusicSource("GDStudio QQ", "qq", GDSTUDIO_SENTINEL_URL),
            MusicSource("GDStudio Kugou", "kugou", GDSTUDIO_SENTINEL_URL),
        ),
        enabled = true,
        builtIn = true,
    ),
    SourceGroup(
        name = "溯音 · NetEase",
        sources = listOf(
            MusicSource(
                name = "OIAPI",
                provider = "netease",
                url = "https://oiapi.net/api/Music_163?id={id}",
                urlPath = "data.items.0.url",
                titlePath = "data.items.0.name",
                idPath = "data.items.0.id",
            ),
        ),
        enabled = true,
        builtIn = true,
    ),
    SourceGroup(
        name = "轻量 · QQ Music",
        sources = listOf(
            MusicSource(
                name = "QQ",
                provider = "qq",
                url = "https://api.xunhuisi.store/API/QQMusic/Song.php?mid={id}&type=json",
                urlPath = "music_url",
                titlePath = "title",
            ),
        ),
        enabled = true,
        builtIn = true,
    ),
)

internal class MusicSourcesRepository(
    private val storageFile: File?,
    private val qualityGetter: () -> OnlineQualityPreference = { OnlineQualityPreference.HIGH_320 },
    private val qualitySetter: (OnlineQualityPreference) -> Unit = {},
    private val gdStudio: GdStudioApi = GdStudioApi.shared,
    private val jsonFetcher: SourceJsonFetcher = SourceJsonFetcher(::defaultFetchSourceJson),
    private val prober: StreamProber = StreamProber(::defaultProbeStream),
    private val lxHttp: LxHttpClient = LxSourceEngine.defaultHttpClient,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    constructor(context: Context) : this(
        storageFile = File(context.applicationContext.filesDir, "music-sources-v1.json"),
        qualityGetter = {
            val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            OnlineQualityPreference.fromCode(prefs.getString(QUALITY_KEY, null))
        },
        qualitySetter = { pref ->
            context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit().putString(QUALITY_KEY, pref.code).apply()
        },
    )

    private val priority = SourcePriority(clockMs)
    private val gate = Any()
    @Volatile
    private var _groups: List<SourceGroup> = loadInitialGroups()

    val groups: List<SourceGroup> get() = _groups
    val quality: OnlineQualityPreference get() = qualityGetter()

    fun setQuality(preference: OnlineQualityPreference) {
        qualitySetter(preference)
        priority.resetAll()
    }

    private fun loadInitialGroups(): List<SourceGroup> {
        val file = storageFile ?: return BuiltInSourceGroups
        if (!file.isFile) return BuiltInSourceGroups
        return runCatching {
            val bytes = file.readBytes()
            val array = JSONArray(bytes.decodeToString())
            val saved = (0 until minOf(array.length(), 64)).mapNotNull { i ->
                array.optJSONObject(i)?.toString()?.let(::parseSourceGroupJson)
            }
            val builtIns = BuiltInSourceGroups.map { defaultGroup ->
                val savedMatch = saved.firstOrNull { it.builtIn && it.name == defaultGroup.name }
                if (savedMatch != null) defaultGroup.copy(enabled = savedMatch.enabled) else defaultGroup
            }
            val custom = saved.filter { !it.builtIn && isValidSourceGroup(it) }
            builtIns + custom
        }.getOrDefault(BuiltInSourceGroups)
    }

    private fun persist(next: List<SourceGroup>) {
        synchronized(gate) {
            storageFile?.let { file ->
                file.parentFile?.mkdirs()
                val arr = JSONArray()
                next.forEach { arr.put(encodeSourceGroupJson(it)) }
                val bytes = arr.toString().toByteArray(Charsets.UTF_8)
                val temp = File(file.parentFile, "${file.name}.tmp")
                FileOutputStream(temp).use { out ->
                    out.write(bytes)
                    runCatching { out.fd.sync() }
                }
                try {
                    Files.move(temp.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
                } catch (_: IOException) {
                    Files.move(temp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING)
                }
            }
            _groups = next
            priority.resetAll()
        }
    }

    fun toggle(groupName: String): List<SourceGroup> {
        val next = _groups.map { if (it.name == groupName) it.copy(enabled = !it.enabled) else it }
        persist(next)
        return next
    }

    fun remove(groupName: String): List<SourceGroup> {
        val next = _groups.filter { it.builtIn || it.name != groupName }
        persist(next)
        return next
    }

    suspend fun importFromText(rawText: String, subscription: String? = null): SourceGroup = withContext(Dispatchers.IO) {
        if (subscription != null && !isPublicHttpsUrl(subscription)) {
            throw IOException("Invalid subscription URL")
        }
        val text = rawText.trimStart('\uFEFF').trim()
        if (text.isEmpty() || text.length > 1_048_576) {
            throw IOException("Source file is empty or exceeds 1 MB")
        }
        val parsed = if (text.startsWith('{')) {
            if (text.length > 65_536) throw IOException("JSON source exceeds 64 KB")
            val candidate = parseSourceGroupJson(text) ?: throw IOException("Invalid JSON source format")
            if (candidate.script != null) throw IOException("JSON source cannot embed raw script")
            candidate
        } else {
            LxSourceEngine.inspect(text)
        }
        if (!isValidSourceGroup(parsed)) throw IOException("Source validation failed")
        val current = _groups
        val old = subscription?.let { sub -> current.firstOrNull { it.subscription == sub } }
        if (current.any { it !== old && it.name.equals(parsed.name, ignoreCase = true) }) {
            throw IOException("A source with this name already exists")
        }
        val nextGroup = parsed.copy(
            builtIn = false,
            enabled = old?.enabled ?: true,
            subscription = subscription,
        )
        val updated = if (old == null) current + nextGroup else current.map { if (it === old) nextGroup else it }
        persist(updated)
        nextGroup
    }

    suspend fun subscribe(url: String): SourceGroup = withContext(Dispatchers.IO) {
        val trimmed = url.trim()
        if (!isPublicHttpsUrl(trimmed)) throw IOException("Only public HTTPS subscription URLs are allowed")
        val reply = jsonFetcher.fetch(trimmed)
        if (reply.status !in 200..299) throw IOException("Subscription HTTP ${reply.status}")
        importFromText(reply.body, subscription = trimmed)
    }

    fun reportPlaybackFailure(provider: String, groupName: String?) {
        if (!groupName.isNullOrBlank()) {
            priority.failed(routeKey(provider, groupName))
        }
    }

    suspend fun check(groupName: String, track: CatalogTrack?): SourceCheckResult = withContext(Dispatchers.IO) {
        val group = _groups.firstOrNull { it.name == groupName }
            ?: return@withContext SourceCheckResult("", "", "not-found", null, 0L)
        val supported = group.providers.toSet()
        val testTrack = track?.takeIf {
            val p = it.provider?.lowercase(Locale.ROOT)
            p != null && p in supported && !it.providerTrackId.isNullOrBlank()
        } ?: defaultCheckTrack(supported)
            ?: return@withContext SourceCheckResult("", supported.joinToString(" / "), "need-track", null, 0L)
        val provider = testTrack.provider!!.lowercase(Locale.ROOT)
        val trackId = testTrack.providerTrackId!!
        val startMs = clockMs()
        var outcome = "timeout"
        var httpStatus: Int? = null
        resolveWithGroup(testTrack, provider, trackId, group) { reason, code ->
            outcome = reason
            httpStatus = code
        }
        SourceCheckResult(
            title = testTrack.title,
            provider = provider,
            outcome = outcome,
            httpStatus = httpStatus,
            milliseconds = (clockMs() - startMs).coerceAtLeast(0L),
        )
    }

    private fun defaultCheckTrack(providers: Set<String>): CatalogTrack? = when {
        "netease" in providers -> CatalogTrack(
            id = "netease:186016", title = "晴天", artist = "周杰伦", album = "叶惠美",
            durationMs = 269_000L, provider = "netease", providerTrackId = "186016",
        )
        "qq" in providers -> CatalogTrack(
            id = "qq:0039MnYb0qxYhV", title = "晴天", artist = "周杰伦", album = "叶惠美",
            durationMs = 269_000L, provider = "qq", providerTrackId = "0039MnYb0qxYhV",
        )
        else -> null
    }

    suspend fun resolve(
        track: CatalogTrack,
        provider: String,
        trackId: String,
        excludedUrls: Set<String> = emptySet(),
    ): OnlinePlaybackResolution? = withContext(Dispatchers.IO) {
        val normalizedProvider = provider.lowercase(Locale.ROOT)
        val ranked = _groups
            .filter { it.enabled && it.sources.any { s -> s.provider == normalizedProvider } }
            .map { it to priority.rank(routeKey(normalizedProvider, it.name)) }
            .filter { it.second.isFinite() }
            .sortedBy { it.second }
        if (ranked.isEmpty()) return@withContext null

        withTimeoutOrNull(12_000L) {
            coroutineScope {
                val results = Channel<OnlinePlaybackResolution?>(ranked.size)
                val jobs = ranked.mapIndexed { index, (group, rank) ->
                    launch {
                        if (index > 0) {
                            val stagger = if (rank >= 15_000.0) 1L else 350L * index
                            delay(stagger)
                        }
                        val resolved = try {
                            resolveWithGroup(track, normalizedProvider, trackId, group, excludedUrls = excludedUrls)
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                            null
                        }
                        results.trySend(resolved)
                    }
                }
                try {
                    repeat(jobs.size) {
                        val hit = results.receive()
                        if (hit != null) return@coroutineScope hit
                    }
                    null
                } finally {
                    jobs.forEach { it.cancel() }
                    results.close()
                }
            }
        }
    }

    private suspend fun resolveWithGroup(
        track: CatalogTrack,
        provider: String,
        trackId: String,
        group: SourceGroup,
        excludedUrls: Set<String> = emptySet(),
        report: ((String, Int?) -> Unit)? = null,
    ): OnlinePlaybackResolution? {
        val matchingSources = group.sources.filter { it.provider == provider }
        for (source in matchingSources) {
            currentCoroutineContext().ensureActive()
            val startedAt = clockMs()
            var outcome = "invalid-url"
            var status: Int? = null
            try {
                val rawUrl: String? = when {
                    source.url == GDSTUDIO_SENTINEL_URL -> {
                        val gdSource = providerToGdStudioSource(provider)
                        gdStudio.resolveUrl(gdSource, trackId, quality)
                    }
                    group.script != null -> {
                        LxSourceEngine.resolve(
                            script = group.script,
                            sourceKey = source.name,
                            track = track,
                            trackId = trackId,
                            quality = quality,
                            http = lxHttp,
                        )
                    }
                    else -> {
                        val reqUrl = source.url.replace("{id}", URLEncoder.encode(trackId, "UTF-8"))
                        val reply = jsonFetcher.fetch(reqUrl)
                        status = reply.status
                        if (reply.status !in 200..299) {
                            outcome = "http"
                            null
                        } else {
                            val root = JSONObject(reply.body.trimStart('\uFEFF'))
                            if (source.idPath != null) {
                                val returnedId = readJsonPath(root, source.idPath)
                                if (returnedId != trackId) {
                                    outcome = "id-mismatch"
                                    null
                                } else readUrlWithTitleCheck(root, source, track) { outcome = it }
                            } else {
                                readUrlWithTitleCheck(root, source, track) { outcome = it }
                            }
                        }
                    }
                }
                if (rawUrl == null) {
                    if (outcome == "invalid-url") outcome = "no-url"
                    continue
                }
                val normalized = normalizeHttpsMediaUrl(rawUrl)
                if (normalized == null) {
                    outcome = "invalid-url"
                    continue
                }
                if (normalized in excludedUrls) {
                    outcome = "excluded"
                    continue
                }
                val probeHeaders = providerPlaybackHeaders(provider)
                val probe = prober.probe(normalized, probeHeaders)
                status = probe.statusCode
                if (probe.statusCode !in 200..299) {
                    outcome = "http"
                    continue
                }
                val mediaType = probe.contentType?.substringBefore(';')?.trim()?.lowercase(Locale.ROOT)
                if (mediaType != null && !mediaType.startsWith("audio/") && mediaType != "application/octet-stream") {
                    outcome = "not-audio"
                    continue
                }
                val durationSec = track.durationMs / 1000.0
                if (probe.contentSize != null && probe.contentSize > 0L && durationSec > 0.0 &&
                    probe.contentSize < (durationSec * 4_000.0).toLong()
                ) {
                    outcome = "short-clip"
                    continue
                }
                if (probe.sampleBytes < 16) {
                    outcome = "not-audio"
                    continue
                }
                outcome = "ready"
                priority.ready(routeKey(provider, group.name), (clockMs() - startedAt).coerceAtLeast(1L).toDouble())
                report?.invoke(outcome, status)
                return OnlinePlaybackResolution(
                    playbackUrl = probe.finalUrl,
                    provider = provider,
                    providerTrackId = trackId,
                    headers = probeHeaders,
                    coverUrl = track.artworkUri,
                    durationMs = track.durationMs,
                    candidateKey = "backup:$provider:$trackId:${probe.finalUrl.hashCode()}",
                    backupSourceName = group.name,
                )
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: SocketTimeoutException) {
                outcome = "timeout"
            } catch (_: Exception) {
                outcome = "network-error"
            } finally {
                if (outcome != "ready") {
                    if (outcome in setOf("timeout", "network-error") || status in setOf(408, 429) || (status ?: 0) >= 500) {
                        priority.failed(routeKey(provider, group.name))
                    }
                    report?.invoke(outcome, status)
                }
            }
        }
        return null
    }

    private fun readUrlWithTitleCheck(
        root: JSONObject,
        source: MusicSource,
        track: CatalogTrack,
        setOutcome: (String) -> Unit,
    ): String? {
        if (source.titlePath != null && track.title.isNotBlank()) {
            val returnedTitle = readJsonPath(root, source.titlePath)
            if (!sameCatalogTitle(returnedTitle, track.title)) {
                setOutcome("title-mismatch")
                return null
            }
        }
        return readJsonPath(root, source.urlPath)
    }

    private fun sameCatalogTitle(returned: String?, requested: String): Boolean {
        if (returned.isNullOrBlank()) return false
        val a = Normalizer.normalize(returned.trim(), Normalizer.Form.NFKC)
        val b = Normalizer.normalize(requested.trim(), Normalizer.Form.NFKC)
        return a.equals(b, ignoreCase = true) ||
            normalizeTrackTag(stripTitleBracketsAndSuffixes(a)) == normalizeTrackTag(stripTitleBracketsAndSuffixes(b))
    }

    private fun routeKey(provider: String, groupName: String) = "$provider:$groupName"

    companion object {
        private const val PREFS_NAME = "native-music-sources-prefs-v1"
        private const val QUALITY_KEY = "online-quality-v1"
    }
}

internal fun providerPlaybackHeaders(provider: String?): Map<String, String> = when (provider?.lowercase(Locale.ROOT)) {
    "netease" -> mapOf("Referer" to "https://music.163.com/")
    "qq" -> mapOf("Referer" to "https://y.qq.com/")
    "kuwo" -> mapOf("Referer" to "https://www.kuwo.cn/")
    "kugou" -> mapOf("Referer" to "https://m.kugou.com/")
    "migu" -> mapOf("Referer" to "https://m.music.migu.cn/")
    else -> emptyMap()
}

internal suspend fun defaultFetchSourceJson(endpoint: String): PublicSearchResponse = withContext(Dispatchers.IO) {
    if (!isPublicHttpsUrl(endpoint)) throw IOException("Non-public source URL")
    val conn = URL(endpoint).openConnection() as HttpsURLConnection
    try {
        conn.connectTimeout = 4_500
        conn.readTimeout = 6_500
        conn.instanceFollowRedirects = false
        conn.useCaches = false
        conn.setRequestProperty("User-Agent", "PrismFlow/0.1 (Android)")
        conn.setRequestProperty("Accept", "application/json, text/plain;q=0.8")
        val status = conn.responseCode
        val retryAfter = conn.getHeaderField("Retry-After")
        if (status !in 200..299) return@withContext PublicSearchResponse(status, "", retryAfter)
        if (conn.contentLength > 1_048_576) throw IOException("Source response exceeds 1 MB")
        val bytes = conn.inputStream.use { input ->
            val out = ByteArrayOutputStream()
            val buf = ByteArray(8192)
            while (true) {
                currentCoroutineContext().ensureActive()
                val n = input.read(buf)
                if (n < 0) break
                if (out.size() + n > 1_048_576) throw IOException("Source response exceeds 1 MB")
                out.write(buf, 0, n)
            }
            out.toByteArray()
        }
        PublicSearchResponse(status, bytes.toString(Charsets.UTF_8), retryAfter)
    } finally {
        conn.disconnect()
    }
}

internal suspend fun defaultProbeStream(url: String, headers: Map<String, String>): ProbeHttpResult =
    withContext(Dispatchers.IO) {
        var currentUrl = url
        for (hop in 0..3) {
            currentCoroutineContext().ensureActive()
            if (!isPublicHttpsUrl(currentUrl)) throw IOException("Invalid stream host")
            val conn = URL(currentUrl).openConnection() as HttpsURLConnection
            try {
                conn.requestMethod = "GET"
                conn.instanceFollowRedirects = false
                conn.useCaches = false
                conn.connectTimeout = 4_000
                conn.readTimeout = 5_000
                conn.setRequestProperty("User-Agent", "PrismFlow/0.1 (Android)")
                conn.setRequestProperty("Range", "bytes=0-127")
                headers.forEach { (k, v) -> conn.setRequestProperty(k, v) }
                val status = conn.responseCode
                if (hop < 3 && status in setOf(301, 302, 303, 307, 308)) {
                    val loc = conn.getHeaderField("Location")
                    if (!loc.isNullOrBlank()) {
                        val next = runCatching { URI(currentUrl).resolve(loc).toASCIIString() }.getOrNull()
                        val upgraded = normalizeHttpsMediaUrl(next)
                        if (upgraded != null) {
                            currentUrl = upgraded
                            continue
                        }
                    }
                }
                val contentRange = conn.getHeaderField("Content-Range")
                val totalSize = parseContentRangeTotal(contentRange)
                    ?: conn.contentLengthLong.takeIf { it > 0L }
                val contentType = conn.contentType
                val sample = if (status in 200..299) {
                    conn.inputStream.use { input ->
                        val buf = ByteArray(128)
                        var total = 0
                        while (total < buf.size) {
                            val n = input.read(buf, total, buf.size - total)
                            if (n <= 0) break
                            total += n
                        }
                        total
                    }
                } else 0
                return@withContext ProbeHttpResult(
                    finalUrl = currentUrl,
                    statusCode = status,
                    contentType = contentType,
                    contentSize = totalSize,
                    sampleBytes = sample,
                )
            } finally {
                conn.disconnect()
            }
        }
        throw IOException("Too many stream redirects")
    }

internal fun parseContentRangeTotal(header: String?): Long? {
    val clean = header?.trim() ?: return null
    val slash = clean.lastIndexOf('/')
    if (slash < 0 || slash == clean.lastIndex) return null
    return clean.substring(slash + 1).trim().toLongOrNull()?.takeIf { it > 0L }
}
