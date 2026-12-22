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

internal fun isPureGdStudioGroup(group: SourceGroup): Boolean =
    group.script == null && group.sources.isNotEmpty() && group.sources.all { it.url == GDSTUDIO_SENTINEL_URL }
internal const val LEGACY_GDSTUDIO_GROUP_NAME = "GDStudio · 在线音源"
internal const val NETEASE_DIRECT_GROUP_NAME = "网易云 · 原厂直连 (会员优先)"
internal const val GDSTUDIO_CN_GROUP_NAME = "GDStudio · 网易云 & 酷我"
internal const val GDSTUDIO_GLOBAL_GROUP_NAME = "GDStudio · JOOX & QQ"
internal const val GDSTUDIO_FALLBACK_GROUP_NAME = "GDStudio · 咪咕 & 全网聚合"
internal const val LEGACY_GDSTUDIO_FALLBACK_GROUP_NAME = "GDStudio · 咪咕 & 全网兜底"
internal const val CHINA_DIRECT_GROUP_NAME = "酷我 & 咪咕 · 原厂直连"
internal const val OIAPI_NETEASE_GROUP_NAME = "溯音 · NetEase (OIAPI)"
internal const val LEGACY_OIAPI_NETEASE_GROUP_NAME = "溯音 · NetEase"
internal const val XUNHUISI_QQ_GROUP_NAME = "轻量 · QQ Music (Xunhuisi)"
internal const val LEGACY_XUNHUISI_QQ_GROUP_NAME = "轻量 · QQ Music"
internal const val METING_FALLBACK_GROUP_NAME = "Meting · 网易云 & QQ 备用"

internal val BuiltInSourceGroups: List<SourceGroup> = listOf(
    SourceGroup(
        name = NETEASE_DIRECT_GROUP_NAME,
        sources = listOf(
            MusicSource(
                name = "NetEase Direct",
                provider = "netease",
                url = "https://music.163.com/api/song/enhance/player/url?id={id}&ids=%5B{id}%5D&br=320000",
                urlPath = "data.0.url",
            ),
        ),
        enabled = true,
        builtIn = true,
    ),
    SourceGroup(
        name = GDSTUDIO_CN_GROUP_NAME,
        sources = listOf(
            MusicSource("GDStudio NetEase", "netease", GDSTUDIO_SENTINEL_URL),
            MusicSource("GDStudio Kuwo", "kuwo", GDSTUDIO_SENTINEL_URL),
        ),
        enabled = true,
        builtIn = true,
    ),
    SourceGroup(
        name = GDSTUDIO_GLOBAL_GROUP_NAME,
        sources = listOf(
            MusicSource("GDStudio JOOX", "joox", GDSTUDIO_SENTINEL_URL),
            MusicSource("GDStudio QQ", "qq", GDSTUDIO_SENTINEL_URL),
            MusicSource("GDStudio Kugou", "kugou", GDSTUDIO_SENTINEL_URL),
        ),
        enabled = true,
        builtIn = true,
    ),
    SourceGroup(
        name = GDSTUDIO_FALLBACK_GROUP_NAME,
        sources = listOf(
            MusicSource("GDStudio Migu", "migu", GDSTUDIO_SENTINEL_URL),
            MusicSource("GDStudio Kuwo Aggregate", "kuwo", GDSTUDIO_SENTINEL_URL),
            MusicSource("GDStudio NetEase Aggregate", "netease", GDSTUDIO_SENTINEL_URL),
            MusicSource("GDStudio Kugou Aggregate", "kugou", GDSTUDIO_SENTINEL_URL),
        ),
        enabled = true,
        builtIn = true,
    ),
    SourceGroup(
        name = CHINA_DIRECT_GROUP_NAME,
        sources = listOf(
            MusicSource(
                name = "Kuwo Direct",
                provider = "kuwo",
                url = "https://www.kuwo.cn/api/v1/www/music/playUrl?mid={id}&type=music",
                urlPath = "data.url",
            ),
            MusicSource(
                name = "Migu Direct",
                provider = "migu",
                url = "https://m.music.migu.cn/migu/remoting/cms_audio_play?copyrightId={id}",
                urlPath = "data.playUrl",
            ),
            MusicSource(
                name = "Kugou Direct",
                provider = "kugou",
                url = "https://m.kugou.com/app/i/getSongInfo.php?cmd=playInfo&hash={id}",
                urlPath = "url",
            ),
        ),
        enabled = true,
        builtIn = true,
    ),
    SourceGroup(
        name = OIAPI_NETEASE_GROUP_NAME,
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
        name = XUNHUISI_QQ_GROUP_NAME,
        sources = listOf(
            MusicSource(
                name = "Xunhuisi QQ",
                provider = "qq",
                url = "https://api.xunhuisi.store/API/QQMusic/Song.php?mid={id}&type=json",
                urlPath = "music_url",
                titlePath = "title",
            ),
        ),
        enabled = true,
        builtIn = true,
    ),
    SourceGroup(
        name = METING_FALLBACK_GROUP_NAME,
        sources = listOf(
            MusicSource(
                name = "Meting NetEase",
                provider = "netease",
                url = "https://api.i-meto.com/meting/api?server=netease&type=url&id={id}",
                urlPath = "url",
            ),
            MusicSource(
                name = "Meting QQ",
                provider = "qq",
                url = "https://api.i-meto.com/meting/api?server=tencent&type=url&id={id}",
                urlPath = "url",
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
            val legacyGd = saved.firstOrNull { it.builtIn && it.name == LEGACY_GDSTUDIO_GROUP_NAME }
            val legacyAliases = mapOf(
                GDSTUDIO_FALLBACK_GROUP_NAME to LEGACY_GDSTUDIO_FALLBACK_GROUP_NAME,
                OIAPI_NETEASE_GROUP_NAME to LEGACY_OIAPI_NETEASE_GROUP_NAME,
                XUNHUISI_QQ_GROUP_NAME to LEGACY_XUNHUISI_QQ_GROUP_NAME,
            )
            val builtIns = BuiltInSourceGroups.map { defaultGroup ->
                val alias = legacyAliases[defaultGroup.name]
                val savedMatch = saved.firstOrNull {
                    it.builtIn && (it.name == defaultGroup.name || (alias != null && it.name == alias))
                }
                when {
                    savedMatch != null -> defaultGroup.copy(enabled = savedMatch.enabled)
                    legacyGd != null && defaultGroup.sources.any { it.url == GDSTUDIO_SENTINEL_URL } ->
                        defaultGroup.copy(enabled = legacyGd.enabled)
                    else -> defaultGroup
                }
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
        val probes = buildProbeTracks(track, supported)
        val hasGdStudio = group.sources.any { it.url == GDSTUDIO_SENTINEL_URL }
        if (probes.isEmpty() && !hasGdStudio) {
            return@withContext SourceCheckResult("", supported.joinToString(" / "), "need-track", null, 0L)
        }
        val startMs = clockMs()
        var lastOutcome = "timeout"
        var lastStatus: Int? = null
        var lastTitle = probes.firstOrNull()?.title.orEmpty()
        var lastProvider = probes.firstOrNull()?.provider ?: supported.firstOrNull().orEmpty()

        for (candidate in probes) {
            currentCoroutineContext().ensureActive()
            val provider = candidate.provider!!.lowercase(Locale.ROOT)
            val trackId = candidate.providerTrackId!!
            var outcome = "timeout"
            var httpStatus: Int? = null
            val hit = resolveWithGroup(candidate, provider, trackId, group) { reason, code ->
                outcome = reason
                httpStatus = code
            }
            val elapsed = (clockMs() - startMs).coerceAtLeast(0L)
            if (hit != null && outcome == "ready") {
                return@withContext SourceCheckResult(
                    title = candidate.title,
                    provider = provider,
                    outcome = "ready",
                    httpStatus = httpStatus,
                    milliseconds = elapsed,
                )
            }
            lastOutcome = outcome
            lastStatus = httpStatus
            lastTitle = candidate.title
            lastProvider = provider
        }

        // For multi-platform GDStudio groups, search broadly playable tracks across supported providers
        // when direct IDs miss (e.g. kuwo / joox / kugou / migu or regional NetEase changes).
        if (hasGdStudio) {
            for (provider in group.providers) {
                currentCoroutineContext().ensureActive()
                val gdSource = providerToGdStudioSource(provider)
                for (query in GDSTUDIO_CHECK_QUERIES) {
                    currentCoroutineContext().ensureActive()
                    val found = try {
                        gdStudio.search(gdSource, query, count = 4)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        emptyList()
                    }
                    for (item in found.take(2)) {
                        val candidate = item.toCatalogTrack()
                        var outcome = "timeout"
                        var httpStatus: Int? = null
                        val hit = resolveWithGroup(candidate, provider, item.urlId, group) { reason, code ->
                            outcome = reason
                            httpStatus = code
                        }
                        val elapsed = (clockMs() - startMs).coerceAtLeast(0L)
                        if (hit != null && outcome == "ready") {
                            return@withContext SourceCheckResult(
                                title = item.title,
                                provider = provider,
                                outcome = "ready",
                                httpStatus = httpStatus,
                                milliseconds = elapsed,
                            )
                        }
                        lastOutcome = outcome
                        lastStatus = httpStatus
                        lastTitle = item.title
                        lastProvider = provider
                    }
                }
            }
        }

        SourceCheckResult(
            title = lastTitle,
            provider = lastProvider,
            outcome = lastOutcome,
            httpStatus = lastStatus,
            milliseconds = (clockMs() - startMs).coerceAtLeast(0L),
        )
    }

    suspend fun checkAll(
        track: CatalogTrack?,
        onEach: (String, SourceCheckResult) -> Unit = { _, _ -> },
    ): Map<String, SourceCheckResult> = withContext(Dispatchers.IO) {
        val currentGroups = _groups
        coroutineScope {
            val jobs = currentGroups.map { group ->
                async {
                    val result = try {
                        check(group.name, track)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        SourceCheckResult("", group.providers.firstOrNull().orEmpty(), "network-error", null, 0L)
                    }
                    onEach(group.name, result)
                    group.name to result
                }
            }
            jobs.associate { it.await() }
        }
    }

    internal fun buildProbeTracks(current: CatalogTrack?, supportedProviders: Set<String>): List<CatalogTrack> {
        val list = mutableListOf<CatalogTrack>()
        current?.takeIf {
            val p = it.provider?.lowercase(Locale.ROOT)
            p != null && p in supportedProviders && !it.providerTrackId.isNullOrBlank()
        }?.let { list += it }
        if ("netease" in supportedProviders) {
            list += WELL_KNOWN_NETEASE_PROBES
        }
        if ("qq" in supportedProviders) {
            list += WELL_KNOWN_QQ_PROBES
        }
        if ("kuwo" in supportedProviders) {
            list += WELL_KNOWN_KUWO_PROBES
        }
        return list.distinctBy { "${it.provider}:${it.providerTrackId}" }
    }

    suspend fun resolve(
        track: CatalogTrack,
        provider: String,
        trackId: String,
        excludedUrls: Set<String> = emptySet(),
    ): OnlinePlaybackResolution? = withContext(Dispatchers.IO) {
        val normalizedProvider = provider.lowercase(Locale.ROOT)
        val hasNetEaseSession = normalizedProvider == "netease" && NetEaseSessionProvider.hasSession()
        val gdStudioTripped = gdStudio.isRateLimitedNow()
        val ranked = _groups
            .filter { group ->
                group.enabled &&
                    group.sources.any { s -> s.provider == normalizedProvider } &&
                    !(gdStudioTripped && isPureGdStudioGroup(group))
            }
            .map { group ->
                val baseRank = priority.rank(routeKey(normalizedProvider, group.name))
                val effectiveRank = if (hasNetEaseSession && group.name == NETEASE_DIRECT_GROUP_NAME) {
                    -1000.0
                } else baseRank
                group to effectiveRank
            }
            .filter { it.second.isFinite() }
            .sortedBy { it.second }
        if (ranked.isEmpty()) return@withContext null

        val vipLeadMs = if (hasNetEaseSession && ranked.first().first.name == NETEASE_DIRECT_GROUP_NAME) 600L else 0L
        withTimeoutOrNull(12_000L) {
            coroutineScope {
                val results = Channel<OnlinePlaybackResolution?>(ranked.size)
                val jobs = ranked.mapIndexed { index, (group, rank) ->
                    launch {
                        if (index > 0) {
                            val baseStagger = if (rank >= 15_000.0) 1L else (80L * index).coerceAtMost(320L)
                            delay(vipLeadMs + baseStagger)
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
                        val resolvedUrl = gdStudio.resolveUrl(gdSource, trackId, quality)
                        if (resolvedUrl == null && gdStudio.isRateLimitedNow()) {
                            outcome = "rate-limited"
                        }
                        resolvedUrl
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
                    group.name == NETEASE_DIRECT_GROUP_NAME && provider == "netease" -> {
                        resolveNetEaseDirectUrl(track, trackId, source) { reason, code ->
                            outcome = reason
                            if (code != null) status = code
                        }
                    }
                    else -> {
                        val reqUrl = source.url.replace("{id}", URLEncoder.encode(trackId, "UTF-8"))
                        val reply = jsonFetcher.fetch(reqUrl)
                        status = reply.status
                        if (reply.status !in 200..299) {
                            outcome = "http"
                            null
                        } else {
                            val trimmed = reply.body.trimStart('\uFEFF').trim()
                            val root: JSONObject? = when {
                                trimmed.startsWith("[") -> JSONArray(trimmed).optJSONObject(0)
                                trimmed.startsWith("{") -> JSONObject(trimmed)
                                else -> null
                            }
                            if (root == null) {
                                outcome = "invalid-json"
                                null
                            } else if (isNetEaseVipTrialResponse(root, track.durationMs)) {
                                outcome = "vip-trial"
                                null
                            } else if (source.idPath != null) {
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
                if (isShortVipTrialProbe(probe.contentSize, track.durationMs)) {
                    outcome = "vip-trial"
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
                    if (outcome in setOf("timeout", "network-error", "rate-limited") || status in setOf(401, 403, 408, 429) || (status ?: 0) >= 500) {
                        priority.failed(routeKey(provider, group.name))
                    }
                    report?.invoke(outcome, status)
                }
            }
        }
        return null
    }

    private suspend fun resolveNetEaseDirectUrl(
        track: CatalogTrack,
        trackId: String,
        source: MusicSource,
        onStatus: (String, Int?) -> Unit,
    ): String? {
        val encodedId = URLEncoder.encode(trackId, "UTF-8")
        val level = when (quality) {
            OnlineQualityPreference.LOSSLESS_FLAC -> "lossless"
            OnlineQualityPreference.HIGH_320 -> "exhigh"
            OnlineQualityPreference.STANDARD_128 -> "standard"
        }
        val br = when (quality) {
            OnlineQualityPreference.LOSSLESS_FLAC -> "999000"
            OnlineQualityPreference.HIGH_320 -> "320000"
            OnlineQualityPreference.STANDARD_128 -> "128000"
        }
        val endpoints = buildList {
            if (NetEaseSessionProvider.hasSession()) {
                add("https://interface3.music.163.com/api/song/enhance/player/url/v1?ids=%5B$encodedId%5D&level=$level&encodeType=flac")
            }
            add("https://music.163.com/api/song/enhance/player/url?id=$encodedId&ids=%5B$encodedId%5D&br=$br")
        }
        for (endpoint in endpoints) {
            val reply = jsonFetcher.fetch(endpoint)
            onStatus("http", reply.status)
            if (reply.status !in 200..299) continue
            val root = runCatching { JSONObject(reply.body.trimStart('\uFEFF')) }.getOrNull() ?: continue
            if (isNetEaseVipTrialResponse(root, track.durationMs)) {
                onStatus("vip-trial", reply.status)
                return null
            }
            val url = readJsonPath(root, source.urlPath)
            if (!url.isNullOrBlank()) return url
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

    internal fun routeRank(provider: String, groupName: String): Double =
        priority.rank(routeKey(provider.lowercase(Locale.ROOT), groupName))

    private fun routeKey(provider: String, groupName: String) = "$provider:$groupName"

    companion object {
        private const val PREFS_NAME = "native-music-sources-prefs-v1"
        private const val QUALITY_KEY = "online-quality-v1"
        private val GDSTUDIO_CHECK_QUERIES = listOf("陈奕迅 十年", "薛之谦 演员")
        private val WELL_KNOWN_NETEASE_PROBES = listOf(
            CatalogTrack("netease:65528", "十年", "陈奕迅", "黑白灰", 205_000L, provider = "netease", providerTrackId = "65528"),
            CatalogTrack("netease:65766", "富士山下", "陈奕迅", "What's Going On...?", 259_000L, provider = "netease", providerTrackId = "65766"),
            CatalogTrack("netease:32507038", "演员", "薛之谦", "绅士", 261_000L, provider = "netease", providerTrackId = "32507038"),
            CatalogTrack("netease:569200213", "消愁", "毛不易", "平凡的一天", 261_000L, provider = "netease", providerTrackId = "569200213"),
        )
        private val WELL_KNOWN_QQ_PROBES = listOf(
            CatalogTrack("qq:001OyHbk2MSIi4", "十年", "陈奕迅", "黑白灰", 205_000L, provider = "qq", providerTrackId = "001OyHbk2MSIi4"),
            CatalogTrack("qq:0039MnYb0qxYhV", "晴天", "周杰伦", "叶惠美", 269_000L, provider = "qq", providerTrackId = "0039MnYb0qxYhV"),
        )
        private val WELL_KNOWN_KUWO_PROBES = listOf(
            CatalogTrack("kuwo:324244", "十年", "陈奕迅", "黑白灰", 205_000L, provider = "kuwo", providerTrackId = "324244"),
            CatalogTrack("kuwo:6235776", "演员", "薛之谦", "绅士", 261_000L, provider = "kuwo", providerTrackId = "6235776"),
        )
    }
}

/** Rejects NetEase 30s VIP trial clips via `freeTrialInfo`, `freeTrialPrivilege`, or truncated `time` duration. */
internal fun isNetEaseVipTrialResponse(root: JSONObject, trackDurationMs: Long): Boolean {
    val dataArr = root.optJSONArray("data") ?: return false
    val first = dataArr.optJSONObject(0) ?: return false
    if (!first.isNull("freeTrialInfo")) {
        val trial = first.opt("freeTrialInfo")
        if (trial != null && trial != JSONObject.NULL && trial.toString().let { it.isNotBlank() && it != "null" && it != "{}" }) {
            return true
        }
    }
    val returnedMs = first.optLong("time", 0L)
    if (returnedMs > 0L) {
        if (trackDurationMs >= 90_000L && returnedMs <= 45_000L) return true
        if (trackDurationMs == 0L && returnedMs <= 45_000L) return true
        val fee = first.optInt("fee", 0)
        val payed = first.optInt("payed", -1)
        val hasTrialPriv = !first.isNull("freeTrialPrivilege") && first.optJSONObject("freeTrialPrivilege") != null
        if (hasTrialPriv && fee == 1 && payed == 0 && returnedMs <= 60_000L) return true
    }
    return false
}

/** Rejects truncated / 30s VIP trial streams (< 520 KB floor when duration unknown, or < 8.5 KB/s for known full songs). */
internal fun isShortVipTrialProbe(contentSize: Long?, trackDurationMs: Long): Boolean {
    val size = contentSize ?: return false
    if (size <= 0L) return false
    if (size < 520_000L && (trackDurationMs == 0L || trackDurationMs >= 90_000L)) return true
    val durationSec = trackDurationMs / 1000.0
    return durationSec >= 60.0 && size < (durationSec * 8_500.0).toLong()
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
        conn.connectTimeout = 3_000
        conn.readTimeout = 6_500
        conn.instanceFollowRedirects = false
        conn.useCaches = false
        conn.setRequestProperty("User-Agent", NetEaseAccountRepository.NETEASE_USER_AGENT)
        conn.setRequestProperty("Accept", "application/json, text/plain;q=0.8")
        val host = conn.url.host.lowercase(Locale.ROOT)
        when {
            host.endsWith("music.163.com") -> {
                conn.setRequestProperty("Referer", "https://music.163.com/")
                NetEaseSessionProvider.cookieHeader()?.let { conn.setRequestProperty("Cookie", it) }
            }
            host.endsWith("kuwo.cn") -> conn.setRequestProperty("Referer", "https://www.kuwo.cn/")
            host.endsWith("migu.cn") -> conn.setRequestProperty("Referer", "https://m.music.migu.cn/")
            host.endsWith("kugou.com") -> conn.setRequestProperty("Referer", "https://m.kugou.com/")
        }
        val status = conn.responseCode
        val retryAfter = conn.getHeaderField("Retry-After")
        if (status in setOf(301, 302, 303, 307, 308)) {
            val loc = conn.getHeaderField("Location")?.let { raw ->
                runCatching { URI(endpoint).resolve(raw).toASCIIString() }.getOrNull()
            }
            val redirected = normalizeHttpsMediaUrl(loc)
            if (redirected != null) {
                return@withContext PublicSearchResponse(200, JSONObject().put("url", redirected).toString(), retryAfter)
            }
        }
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
        withTimeoutOrNull(3_500L) {
            var currentUrl = url
            val deadlineNs = System.nanoTime() + 3_500_000_000L
            for (hop in 0..2) {
                currentCoroutineContext().ensureActive()
                val remainingMs = ((deadlineNs - System.nanoTime()) / 1_000_000L).toInt()
                if (remainingMs <= 100) throw SocketTimeoutException("Stream probe deadline exceeded")
                if (!isPublicHttpsUrl(currentUrl)) throw IOException("Invalid stream host")
                val conn = URL(currentUrl).openConnection() as HttpsURLConnection
                try {
                    conn.requestMethod = "GET"
                    conn.instanceFollowRedirects = false
                    conn.useCaches = false
                    conn.connectTimeout = minOf(2_000, remainingMs)
                    conn.readTimeout = minOf(2_500, remainingMs)
                    conn.setRequestProperty("User-Agent", "PrismFlow/0.1 (Android)")
                    conn.setRequestProperty("Range", "bytes=0-127")
                    headers.forEach { (k, v) -> conn.setRequestProperty(k, v) }
                    val status = conn.responseCode
                    if (hop < 2 && status in setOf(301, 302, 303, 307, 308)) {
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
                    return@withTimeoutOrNull ProbeHttpResult(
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
        } ?: throw SocketTimeoutException("Stream probe timed out")
    }

internal fun parseContentRangeTotal(header: String?): Long? {
    val clean = header?.trim() ?: return null
    val slash = clean.lastIndexOf('/')
    if (slash < 0 || slash == clean.lastIndex) return null
    return clean.substring(slash + 1).trim().toLongOrNull()?.takeIf { it > 0L }
}
