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
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

data class OnlineAudioClearResult(val freedBytes: Long, val pendingActiveTracks: Int)

/** Online audio bytes only. Local audio, art, logs, playlists and SAF sources never use this store. */
@OptIn(UnstableApi::class)
object NativeAudioCache {
    const val MinimumLimitBytes = 512L * 1024 * 1024
    const val MaximumLimitBytes = 1024L * 1024 * 1024 * 1024
    const val DefaultLimitBytes = 1024L * 1024 * 1024
    private const val PreferencesName = "prismwave_online_audio_cache"
    private const val LimitKey = "limit_bytes"
    private const val DirectoryName = "prismwave-online-audio-v1"
    private const val FragmentBytes = 2L * 1024 * 1024
    private val initializationLock = Any()
    @Volatile private var instance: CacheHolder? = null

    fun limitBytes(context: Context): Long = context.applicationContext
        .getSharedPreferences(PreferencesName, Context.MODE_PRIVATE)
        .getLong(LimitKey, DefaultLimitBytes)
        .coerceIn(MinimumLimitBytes, MaximumLimitBytes)

    fun dataSourceFactory(context: Context): DataSource.Factory {
        val app = context.applicationContext
        val upstream = DefaultDataSource.Factory(app)
        return DataSource.Factory { AudioSource(app, upstream) }
    }

    suspend fun usageBytes(context: Context): Long = withContext(Dispatchers.IO) {
        getHolder(context).cache.cacheSpace
    }

    suspend fun setLimitBytes(context: Context, bytes: Long) = withContext(Dispatchers.IO) {
        require(bytes in MinimumLimitBytes..MaximumLimitBytes)
        val app = context.applicationContext
        val cache = getHolder(app)
        app.getSharedPreferences(PreferencesName, Context.MODE_PRIVATE).edit()
            .putLong(LimitKey, bytes).apply()
        cache.limit.set(bytes)
        cache.trim(cache.cache, 0)
    }

    suspend fun clearOnlineAudio(context: Context): OnlineAudioClearResult = withContext(Dispatchers.IO) {
        val holder = getHolder(context)
        val before = holder.cache.cacheSpace
        val existing = holder.cache.keys.toSet()
        val pending = holder.leases.removeExisting(existing, holder.cache::removeResource)
        OnlineAudioClearResult((before - holder.cache.cacheSpace).coerceAtLeast(0), pending)
    }

    private fun getHolder(context: Context): CacheHolder {
        val app = context.applicationContext
        return instance ?: synchronized(initializationLock) {
            instance ?: CacheHolder(File(app.cacheDir, DirectoryName), app, limitBytes(app)).also {
                it.cache.checkInitialization()
                it.trim(it.cache, 0)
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
            override fun onSpanAdded(cache: Cache, added: CacheSpan) = trim(cache, 0)
            override fun onSpanRemoved(cache: Cache, removed: CacheSpan) = Unit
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

        fun onClose(key: String) {
            leases.release(key, cache::removeResource)
            trim(cache, 0)
        }

        fun source(upstream: DataSource.Factory): DataSource {
            val allowReplay = AtomicBoolean(true)
            val origin = DataSource.Factory {
                upstream.createDataSource().apply {
                    addTransferListener(object : TransferListener {
                        override fun onTransferInitializing(source: DataSource, spec: DataSpec, network: Boolean) = Unit
                        override fun onTransferStart(source: DataSource, spec: DataSpec, network: Boolean) {
                            if (network) allowReplay.set(responseAllowsPrivateReplay(source.responseHeaders))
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
            val uri = spec.uri
            val path = uri.path.orEmpty().lowercase()
            val isPlaylist = path.endsWith(".m3u8") || path.endsWith(".m3u") ||
                path.endsWith(".mpd") || path.contains(".ism/")
            val explicitlyAuthenticated = spec.httpRequestHeaders.keys.any {
                it.equals("Authorization", ignoreCase = true) || it.equals("Cookie", ignoreCase = true)
            }
            val canCache = uri.scheme == "https" && isSupportedMediaUri(uri) && !isPlaylist &&
                spec.httpMethod == DataSpec.HTTP_METHOD_GET &&
                !spec.isFlagSet(DataSpec.FLAG_ALLOW_GZIP) && !explicitlyAuthenticated
            val holder = if (canCache) runCatching {
                getHolder(context).also { it.cache.checkInitialization() }
            }.getOrNull() else null
            val request: DataSpec
            if (holder != null) {
                val key = hashedAudioCacheKey(spec.key ?: uri.toString())
                cache = holder
                openedKey = key
                holder.leases.acquire(key)
                request = spec.buildUpon().setKey(key)
                    .setFlags(spec.flags or DataSpec.FLAG_ALLOW_CACHE_FRAGMENTATION)
                    .build()
            } else {
                request = spec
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
