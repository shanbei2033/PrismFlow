package io.github.shanbei2033.prismwave.nativeapp.playback

import android.content.Context
import android.net.Uri
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.DataSink
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.TransferListener
import androidx.media3.datasource.cache.Cache
import androidx.media3.datasource.cache.CacheDataSink
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.CacheEvictor
import androidx.media3.datasource.cache.CacheSpan
import androidx.media3.datasource.cache.ContentMetadata
import androidx.media3.datasource.cache.ContentMetadataMutations
import androidx.media3.datasource.cache.SimpleCache
import java.io.File
import java.io.IOException
import java.io.InterruptedIOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

data class OnlineAudioClearResult(val freedBytes: Long, val pendingActiveTracks: Int)

/** Online audio bytes only. Local audio, art, logs, playlists and SAF sources never use this store. */
@OptIn(UnstableApi::class)
object NativeAudioCache {
    const val MinimumLimitBytes = 512L * 1024 * 1024
    const val MaximumLimitBytes = 1024L * 1024 * 1024 * 1024
    const val DefaultLimitBytes = 1024L * 1024 * 1024
    internal const val HttpConnectTimeoutMs = 5_000
    internal const val HttpReadTimeoutMs = 12_000
    private const val PreferencesName = "prismwave_online_audio_cache"
    private const val LimitKey = "limit_bytes"
    private const val DirectoryName = "prismwave-online-audio-v1"
    private const val FragmentBytes = 2L * 1024 * 1024
    private val initializationLock = Any()
    @Volatile private var instance: CacheHolder? = null
    private val _usageBytes = MutableStateFlow(0L)
    val usageBytes: StateFlow<Long> = _usageBytes.asStateFlow()
    private val inFlightPrecacheKeys: MutableSet<String> = ConcurrentHashMap.newKeySet()
    private val precacheGate = Semaphore(1)

    fun limitBytes(context: Context): Long = context.applicationContext
        .getSharedPreferences(PreferencesName, Context.MODE_PRIVATE)
        .getLong(LimitKey, DefaultLimitBytes)
        .coerceIn(MinimumLimitBytes, MaximumLimitBytes)

    fun dataSourceFactory(context: Context): DataSource.Factory {
        val app = context.applicationContext
        val httpUpstream = DefaultHttpDataSource.Factory()
            .setUserAgent("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36")
            .setConnectTimeoutMs(HttpConnectTimeoutMs)
            .setReadTimeoutMs(HttpReadTimeoutMs)
        val upstream = DefaultDataSource.Factory(app, httpUpstream)
        return DataSource.Factory { AudioSource(app, upstream) }
    }

    suspend fun usageBytes(context: Context): Long = withContext(Dispatchers.IO) {
        getHolder(context).cache.cacheSpace.also { _usageBytes.value = it }
    }

    fun isCompletelyCached(context: Context, rawCacheKey: String): Boolean = runCatching {
        val holder = getHolder(context).also { it.cache.checkInitialization() }
        holder.isCompletelyCached(hashedAudioCacheKey(rawCacheKey))
    }.getOrDefault(false)

    suspend fun setLimitBytes(context: Context, bytes: Long) = withContext(Dispatchers.IO) {
        require(bytes in MinimumLimitBytes..MaximumLimitBytes)
        val app = context.applicationContext
        val cache = getHolder(app)
        app.getSharedPreferences(PreferencesName, Context.MODE_PRIVATE).edit()
            .putLong(LimitKey, bytes).apply()
        cache.limit.set(bytes)
        cache.trim(cache.cache, 0)
        _usageBytes.value = cache.cache.cacheSpace
    }

    suspend fun clearOnlineAudio(context: Context): OnlineAudioClearResult = withContext(Dispatchers.IO) {
        val holder = getHolder(context)
        val before = holder.cache.cacheSpace
        val existing = holder.cache.keys.toSet()
        val pending = holder.leases.removeExisting(existing, holder.cache::removeResource)
        val after = holder.cache.cacheSpace
        _usageBytes.value = after
        OnlineAudioClearResult((before - after).coerceAtLeast(0), pending)
    }

    suspend fun evict(context: Context, rawCacheKey: String) = withContext(Dispatchers.IO) {
        if (rawCacheKey.isBlank()) return@withContext
        val hashedKey = hashedAudioCacheKey(rawCacheKey)
        val holder = runCatching { getHolder(context).also { it.cache.checkInitialization() } }.getOrNull()
            ?: return@withContext
        holder.leases.removeExisting(setOf(hashedKey), holder.cache::removeResource)
        _usageBytes.value = holder.cache.cacheSpace
    }

    suspend fun precache(
        context: Context,
        url: String,
        cacheKey: String,
        headers: Map<String, String> = emptyMap(),
        expectedDurationMs: Long = 0L,
        maxBytes: Long = 64L * 1024 * 1024,
    ): Boolean = withContext(Dispatchers.IO) {
        val parsed = runCatching { Uri.parse(url) }.getOrNull() ?: return@withContext false
        if (!parsed.scheme.equals("https", ignoreCase = true) || !isSupportedMediaUri(parsed)) {
            return@withContext false
        }
        val path = parsed.path.orEmpty().lowercase()
        if (path.endsWith(".m3u8") || path.endsWith(".m3u") || path.endsWith(".mpd") || path.contains(".ism/")) {
            return@withContext false
        }
        if (headers.keys.any { it.equals("Authorization", ignoreCase = true) || it.equals("Cookie", ignoreCase = true) }) {
            return@withContext false
        }
        val rawKey = cacheKey.ifBlank { url }
        val hashedKey = hashedAudioCacheKey(rawKey)
        val holder = runCatching { getHolder(context).also { it.cache.checkInitialization() } }.getOrNull()
            ?: return@withContext false
        if (holder.isCompletelyCached(hashedKey)) return@withContext true
        if (holder.leases.isLeased(hashedKey)) return@withContext false
        if (!inFlightPrecacheKeys.add(hashedKey)) return@withContext false
        try {
            precacheGate.withPermit {
                currentCoroutineContext().ensureActive()
                if (holder.isCompletelyCached(hashedKey)) return@withPermit true
                if (holder.leases.isLeased(hashedKey)) return@withPermit false
                val effectiveMaxBytes = minOf(
                    maxBytes,
                    (holder.limit.get() / 2L).coerceAtLeast(24L * 1024 * 1024),
                )
                val hadPriorSpans = holder.cache.getCachedSpans(hashedKey).isNotEmpty()
                val dataSource = dataSourceFactory(context).createDataSource()
                val spec = DataSpec.Builder()
                    .setUri(parsed)
                    .setKey(rawKey)
                    .setHttpRequestHeaders(headers)
                    .setFlags(DataSpec.FLAG_ALLOW_CACHE_FRAGMENTATION)
                    .build()
                var totalRead = 0L
                var expectedLength = -1L
                var reachedEof = false
                var hitLimit = false
                var failed = false
                try {
                    expectedLength = dataSource.open(spec)
                    if (expectedLength > effectiveMaxBytes) {
                        hitLimit = true
                    } else {
                        val buffer = ByteArray(32 * 1024)
                        while (true) {
                            currentCoroutineContext().ensureActive()
                            val count = dataSource.read(buffer, 0, buffer.size)
                            if (count < 0) {
                                reachedEof = true
                                break
                            }
                            totalRead += count
                            if (totalRead > effectiveMaxBytes) {
                                hitLimit = true
                                break
                            }
                        }
                    }
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    failed = true
                } finally {
                    runCatching { dataSource.close() }
                }
                val truncated = expectedLength > 0L && totalRead < expectedLength
                val invalidTrial = reachedEof && isShortAudioTrialSize(totalRead, expectedDurationMs)
                if (invalidTrial || (!hadPriorSpans && (failed || hitLimit || !reachedEof || truncated))) {
                    holder.leases.removeExisting(setOf(hashedKey), holder.cache::removeResource)
                    _usageBytes.value = holder.cache.cacheSpace
                    return@withPermit false
                }
                if (failed || hitLimit || !reachedEof || truncated) {
                    _usageBytes.value = holder.cache.cacheSpace
                    return@withPermit false
                }
                _usageBytes.value = holder.cache.cacheSpace
                true
            }
        } finally {
            inFlightPrecacheKeys.remove(hashedKey)
        }
    }

    private fun getHolder(context: Context): CacheHolder {
        val app = context.applicationContext
        return instance ?: synchronized(initializationLock) {
            instance ?: CacheHolder(File(app.cacheDir, DirectoryName), app, limitBytes(app)).also {
                it.cache.checkInitialization()
                it.trim(it.cache, 0)
                _usageBytes.value = it.cache.cacheSpace
                instance = it
            }
        }
    }

    private class CacheHolder(path: File, context: Context, initialLimit: Long) {
        val leases = OnlineCacheLeases()
        val limit = AtomicLong(initialLimit)
        private val evictor = object : CacheEvictor {
            override fun requiresCacheSpanTouches() = true
            override fun onCacheInitialized() = Unit
            override fun onStartFile(cache: Cache, key: String, position: Long, length: Long) =
                trim(cache, if (length < 0L) FragmentBytes else length.coerceAtMost(FragmentBytes))
            override fun onSpanAdded(cache: Cache, added: CacheSpan) {
                trim(cache, 0)
                _usageBytes.value = cache.cacheSpace
            }
            override fun onSpanRemoved(cache: Cache, removed: CacheSpan) {
                _usageBytes.value = cache.cacheSpace
            }
            override fun onSpanTouched(cache: Cache, before: CacheSpan, after: CacheSpan) = Unit
        }
        val cache = SimpleCache(path, evictor, StandaloneDatabaseProvider(context))
        // Prevent retained redirected URIs (which may be signed) in the Media3 cache index.
        val redactedCache = object : Cache by cache {
            override fun applyContentMetadataMutations(key: String, mutations: ContentMetadataMutations) {
                cache.applyContentMetadataMutations(key, mutations.remove(ContentMetadata.KEY_REDIRECTED_URI))
            }
        }

        fun trim(target: Cache, incoming: Long) {
            val cap = limit.get()
            if (target.cacheSpace + incoming <= cap) return
            val candidates = target.keys.asSequence().filterNot(leases::isLeased)
                .flatMap { target.getCachedSpans(it).asSequence() }
                .sortedBy { it.lastTouchTimestamp }.toList()
            for (span in candidates) {
                if (target.cacheSpace + incoming <= cap) break
                if (!leases.isLeased(span.key)) target.removeSpan(span)
            }
        }

        fun isCompletelyCached(hashedKey: String): Boolean {
            val length = ContentMetadata.getContentLength(cache.getContentMetadata(hashedKey))
            if (length <= 0L) return false
            return cache.getCachedBytes(hashedKey, 0L, length) >= length
        }

        fun cacheOnlySource(): DataSource = CacheDataSource.Factory()
            .setCache(redactedCache)
            .setCacheKeyFactory { request -> request.key ?: hashedAudioCacheKey(request.uri.toString()) }
            .setUpstreamDataSourceFactory(null)
            .setCacheWriteDataSinkFactory(null)
            .createDataSource()

        fun onClose(key: String) {
            leases.release(key, cache::removeResource)
            trim(cache, 0)
            _usageBytes.value = cache.cacheSpace
        }

        fun source(upstream: DataSource.Factory): DataSource {
            val allowReplay = AtomicBoolean(true)
            val origin = DataSource.Factory {
                upstream.createDataSource().apply {
                    addTransferListener(object : TransferListener {
                        override fun onTransferInitializing(source: DataSource, spec: DataSpec, network: Boolean) = Unit
                        override fun onTransferStart(source: DataSource, spec: DataSpec, network: Boolean) {
                            if (network) allowReplay.set(responseAllowsOnlineAudioCache(source.responseHeaders))
                        }
                        override fun onBytesTransferred(source: DataSource, spec: DataSpec, network: Boolean, count: Int) = Unit
                        override fun onTransferEnd(source: DataSource, spec: DataSpec, network: Boolean) = Unit
                    })
                }
            }
            val sinkFactory = CacheDataSink.Factory().setCache(redactedCache).setFragmentSize(FragmentBytes)
            return CacheDataSource.Factory()
                .setCache(redactedCache)
                .setCacheKeyFactory { request -> request.key ?: hashedAudioCacheKey(request.uri.toString()) }
                .setUpstreamDataSourceFactory(origin)
                .setCacheWriteDataSinkFactory {
                    object : DataSink {
                        private val sink = sinkFactory.createDataSink()
                        private var writing = false
                        override fun open(spec: DataSpec) {
                            if (allowReplay.get()) {
                                sink.open(spec)
                                writing = true
                            }
                        }
                        override fun write(buffer: ByteArray, offset: Int, length: Int) {
                            if (writing) sink.write(buffer, offset, length)
                        }
                        override fun close() {
                            if (writing) try { sink.close() } finally { writing = false }
                        }
                    }
                }
                .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
                .createDataSource()
        }
    }

    private class AudioSource(
        private val context: Context,
        private val upstream: DataSource.Factory
    ) : DataSource {
        private val transferListeners = ArrayList<TransferListener>()
        private var source: DataSource? = null
        private var cache: CacheHolder? = null
        private var openedKey: String? = null

        override fun addTransferListener(transferListener: TransferListener) {
            if (transferListener !in transferListeners) {
                transferListeners.add(transferListener)
                source?.addTransferListener(transferListener)
            }
        }

        override fun open(spec: DataSpec): Long {
            val isVirtualOnline = spec.uri.scheme.equals(VIRTUAL_ONLINE_SCHEME, ignoreCase = true)
            // Cache-first 0ms local replay for already-cached virtual online:// tracks (never hits network or passes online:// to HTTP).
            val rawCustomKey = spec.key?.takeIf(String::isNotBlank)
            if (isVirtualOnline && rawCustomKey != null) {
                val cachedHolder = runCatching { getHolder(context).also { it.cache.checkInitialization() } }.getOrNull()
                if (cachedHolder != null) {
                    val hashedKey = hashedAudioCacheKey(rawCustomKey)
                    val contentLength = ContentMetadata.getContentLength(cachedHolder.cache.getContentMetadata(hashedKey))
                    if (contentLength > 0L &&
                        spec.position < contentLength &&
                        cachedHolder.isCompletelyCached(hashedKey)
                    ) {
                        cache = cachedHolder
                        openedKey = hashedKey
                        cachedHolder.leases.acquire(hashedKey)
                        val cachedSpec = spec.buildUpon().setKey(hashedKey).build()
                        try {
                            val cacheOnly = cachedHolder.cacheOnlySource()
                            source = cacheOnly
                            transferListeners.forEach(cacheOnly::addTransferListener)
                            return cacheOnly.open(cachedSpec)
                        } catch (_: Exception) {
                            // Release lease & fall through cleanly to network resolution.
                            runCatching { close() }
                        }
                    }
                }
            }
            val baseSpec = if (isVirtualOnline) {
                val virtualUri = spec.uri.toString()
                val trackId = extractVirtualOnlineTrackId(virtualUri)
                    ?: spec.uri.lastPathSegment.orEmpty()
                val resolved = try {
                    runBlocking {
                        withTimeoutOrNull(14_000L) {
                            OnlineMediaResolverBridge.resolve(trackId, virtualUri)
                        }
                    }
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    throw InterruptedIOException("Online stream resolution interrupted")
                } ?: throw IOException("Online stream unavailable for $trackId")
                val targetUri = Uri.parse(resolved.url)
                if (targetUri.scheme.equals(VIRTUAL_ONLINE_SCHEME, ignoreCase = true) ||
                    !isSupportedMediaUri(targetUri)
                ) {
                    throw IOException("Unsupported resolved stream URI")
                }
                val mergedHeaders = if (resolved.headers.isEmpty()) spec.httpRequestHeaders
                    else LinkedHashMap(spec.httpRequestHeaders).apply { putAll(resolved.headers) }
                spec.buildUpon()
                    .setUri(targetUri)
                    .setHttpRequestHeaders(mergedHeaders)
                    .build()
            } else {
                spec
            }
            val effectiveSpec = if (baseSpec.uri.scheme.equals("https", ignoreCase = true)) {
                val extraHeaders = OnlineMediaResolverBridge.headersFor(baseSpec.uri.toString())
                if (extraHeaders.isEmpty()) baseSpec
                else {
                    val merged = LinkedHashMap(extraHeaders).apply { putAll(baseSpec.httpRequestHeaders) }
                    baseSpec.buildUpon().setHttpRequestHeaders(merged).build()
                }
            } else baseSpec
            val uri = effectiveSpec.uri
            val path = uri.path.orEmpty().lowercase()
            val isPlaylist = path.endsWith(".m3u8") || path.endsWith(".m3u") ||
                path.endsWith(".mpd") || path.contains(".ism/")
            val explicitlyAuthenticated = effectiveSpec.httpRequestHeaders.keys.any {
                it.equals("Authorization", ignoreCase = true) || it.equals("Cookie", ignoreCase = true)
            }
            val canCache = uri.scheme == "https" && isSupportedMediaUri(uri) && !isPlaylist &&
                effectiveSpec.httpMethod == DataSpec.HTTP_METHOD_GET &&
                !effectiveSpec.isFlagSet(DataSpec.FLAG_ALLOW_GZIP) && !explicitlyAuthenticated
            val holder = if (canCache) runCatching {
                getHolder(context).also { it.cache.checkInitialization() }
            }.getOrNull() else null
            val request: DataSpec
            if (holder != null) {
                val key = hashedAudioCacheKey(effectiveSpec.key ?: uri.toString())
                cache = holder
                openedKey = key
                holder.leases.acquire(key)
                val cleanFlags = (effectiveSpec.flags or DataSpec.FLAG_ALLOW_CACHE_FRAGMENTATION) and
                    DataSpec.FLAG_DONT_CACHE_IF_LENGTH_UNKNOWN.inv()
                request = effectiveSpec.buildUpon().setKey(key)
                    .setFlags(cleanFlags)
                    .build()
            } else {
                request = effectiveSpec
            }
            return try {
                val selected = holder?.source(upstream) ?: upstream.createDataSource()
                source = selected
                transferListeners.forEach(selected::addTransferListener)
                selected.open(request)
            } catch (failure: Exception) {
                runCatching { close() }
                throw failure
            }
        }

        override fun read(buffer: ByteArray, offset: Int, length: Int): Int =
            checkNotNull(source).read(buffer, offset, length)

        override fun getUri(): Uri? = source?.uri

        override fun getResponseHeaders(): Map<String, List<String>> = source?.responseHeaders ?: emptyMap()

        override fun close() {
            val selected = source
            val holder = cache
            val key = openedKey
            source = null
            cache = null
            openedKey = null
            try {
                selected?.close()
            } finally {
                if (holder != null && key != null) runCatching { holder.onClose(key) }
            }
        }
    }
}
