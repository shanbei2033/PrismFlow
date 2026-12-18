package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.SystemClock
import android.util.AtomicFile
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URI
import java.net.URLEncoder
import java.security.MessageDigest
import java.util.Locale

internal data class TrackMetadataPatch(val artist: String? = null, val album: String? = null, val cover: String? = null)
internal data class TrackMetadataLookup(
    val rows: List<TrackMetadataCandidate>,
    val providerAvailable: Boolean,
    val retryableFailure: Boolean = false,
    val retryAfterMillis: Long? = null,
    val failure: OnlineLookupFailure = OnlineLookupFailure.NONE,
    val status: Int? = null,
)
internal data class TrackMetadataCoverLookup(
    val uri: String? = null,
    val retryableFailure: Boolean = false,
    val retryAfterMillis: Long? = null,
    val failure: OnlineLookupFailure = OnlineLookupFailure.NONE,
    val status: Int? = null,
)

internal class MetadataHttpFailure(
    val status: Int,
    val failure: OnlineLookupFailure,
    val retryAfterMillis: Long? = null,
) : IOException()

internal class TitleMetadataRepository(context: Context) {
    private val app = context.applicationContext
    private val directory = File(app.cacheDir, "album-art-enrichment-v1")
    private val dataFile = AtomicFile(File(app.filesDir, "metadata-enrichment-v1.json"))
    private val writeGate = Mutex()
    private val evicted = LinkedHashSet<String>()
    fun takeEvictedArtwork(): Set<String> = synchronized(evicted) { evicted.toSet().also { evicted.clear() } }
    suspend fun missingArtwork(uris: Collection<String>): Set<String> = withContext(Dispatchers.IO) {
        uris.filterTo(linkedSetOf()) { uri ->
            val parsed = Uri.parse(uri)
            val name = parsed.lastPathSegment
            parsed.scheme != "file" || name.isNullOrEmpty() || parsed.path != File(directory,name).absolutePath ||
                !usableArtworkFile(File(directory,name))
        }
    }
    fun allowed() = OnlineMaterials.enabled(app)

    suspend fun read(): Map<String, TrackMetadataPatch> = withContext(Dispatchers.IO) {
        runCatching {
            JSONArray(String(dataFile.readFully(), Charsets.UTF_8)).let { rows ->
                (0 until minOf(rows.length(), 1024)).mapNotNull { i ->
                    val row = rows.optJSONObject(i) ?: return@mapNotNull null
                    val key = row.optString("id").takeIf(String::isNotBlank) ?: return@mapNotNull null
                    key to TrackMetadataPatch(row.optString("artist").takeIf(String::isNotBlank),
                        row.optString("album").takeIf(String::isNotBlank), row.optString("cover").takeIf { it.matches(Regex("[a-f0-9]{64}\\.jpg")) && File(directory,it).run { isFile && length() in 10L..4_194_304L } }
                            ?.let { Uri.fromFile(File(directory,it)).toString() })
                }.toMap(LinkedHashMap())
            }
        }.getOrDefault(emptyMap())
    }
    suspend fun write(rows: Map<String, TrackMetadataPatch>) = writeGate.withLock { withContext(Dispatchers.IO) {
        val json = JSONArray()
        rows.entries.toList().takeLast(1024).forEach { (id,row) ->
            val path = row.cover?.let { Uri.parse(it).lastPathSegment }
            json.put(JSONObject().put("id",id).put("artist",row.artist.orEmpty()).put("album",row.album.orEmpty()).put("cover",path.orEmpty()))
        }
        val stream = dataFile.startWrite()
        try { stream.write(json.toString().encodeToByteArray()); dataFile.finishWrite(stream) }
        catch (failure: Throwable) { dataFile.failWrite(stream); throw failure }
    } }

    suspend fun lookup(title: String, artist: String?, album: String?): TrackMetadataLookup = withContext(Dispatchers.IO) {
        val queryTitle = networkTitle(title) ?: return@withContext TrackMetadataLookup(
            emptyList(), true, failure = OnlineLookupFailure.NO_MATCH,
        )
        val queryArtist = networkHint(artist)
        val queryAlbum = networkHint(album)
        val results = coroutineScope { MetadataSource.entries.map { provider -> async {
            val startedAt = SystemClock.elapsedRealtime()
            fun report(status: Int? = null, parse: String = "n/a",
                failure: OnlineLookupFailure = OnlineLookupFailure.NONE) {
                OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(provider.name.lowercase(), status,
                    parse = parse, cache = "bypass",
                    elapsedMs = SystemClock.elapsedRealtime() - startedAt, failure = failure))
            }
            currentCoroutineContext().ensureActive()
            if (!allowed()) {
                report(failure = OnlineLookupFailure.PERMISSION)
                return@async MetadataSourceOutcome(failure = OnlineLookupFailure.PERMISSION)
            }
            when (provider) {
                MetadataSource.NetEase -> {
                    if (!SupplementalArt.enabled(app)) {
                        report(failure = OnlineLookupFailure.PERMISSION)
                        return@async MetadataSourceOutcome(failure = OnlineLookupFailure.PERMISSION)
                    }
                    try {
                        val rows = netEaseArtRows(queryTitle, queryArtist)
                        if (!allowed() || !SupplementalArt.enabled(app)) return@async MetadataSourceOutcome()
                        val candidates = rows.mapNotNull { row ->
                            val art = row.artworkUri?.let { publicImageUrl(it) } ?: return@mapNotNull null
                            TrackMetadataCandidate(row.id,row.title,row.artist,row.album,row.durationMs,provider,art)
                        }
                        report(200, "valid", failure = if (candidates.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE)
                        MetadataSourceOutcome(
                            candidates, attempted = true, available = true,
                            failure = if (candidates.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE,
                            status = 200,
                        )
                    } catch (cancelled: CancellationException) { throw cancelled }
                      catch (failure: MetadataHttpFailure) {
                          report(failure.status, if (failure.failure == OnlineLookupFailure.PARSE) "invalid" else "n/a",
                              failure = failure.failure)
                          MetadataSourceOutcome(attempted = true,
                              retryableFailure = metadataFailureRetryable(failure.failure),
                              retryAfterMillis = failure.retryAfterMillis, failure = failure.failure,
                              status = failure.status)
                      } catch (_: Exception) {
                          report(failure = OnlineLookupFailure.TRANSIENT)
                          MetadataSourceOutcome(attempted = true, retryableFailure = true,
                               failure = OnlineLookupFailure.TRANSIENT)
                      }
                }
                MetadataSource.TheAudioDB -> {
                    // Only supplement an already identified artist + album. Never use an album
                    // match to assign a missing artist or invent a track on that album.
                    if (queryArtist == null || queryAlbum == null || !SupplementalArt.enabled(app))
                        return@async MetadataSourceOutcome()
                    try {
                        val image = SupplementalArt.image(app,queryArtist,queryAlbum)
                        if (!allowed() || !SupplementalArt.enabled(app)) return@async MetadataSourceOutcome()
                        val candidate = (image as? SupplementalArtImageResult.Found)?.let {
                            TrackMetadataCandidate("album-art",queryTitle,queryArtist,queryAlbum,0,provider,it.url)
                        }
                        metadataArtworkOutcome(image, candidate)
                    } catch (cancelled: CancellationException) { throw cancelled }
                      catch (failure: MetadataHttpFailure) {
                          report(failure.status, failure = failure.failure)
                          MetadataSourceOutcome(attempted = true,
                              retryableFailure = metadataFailureRetryable(failure.failure),
                              retryAfterMillis = failure.retryAfterMillis, failure = failure.failure,
                              status = failure.status)
                      } catch (_: JSONException) {
                          report(200, "invalid", failure = OnlineLookupFailure.PARSE)
                          MetadataSourceOutcome(attempted = true, retryableFailure = true,
                               failure = OnlineLookupFailure.PARSE, status = 200)
                      } catch (_: Exception) {
                          report(failure = OnlineLookupFailure.TRANSIENT)
                          MetadataSourceOutcome(attempted = true, retryableFailure = true,
                               failure = OnlineLookupFailure.TRANSIENT)
                      }
                }
                MetadataSource.MusicBrainz, MetadataSource.Deezer -> {
                    val url = when (provider) {
                        MetadataSource.MusicBrainz -> {
                            val expr = "recording:${literal(queryTitle)}" +
                                queryArtist?.let { " AND artist:${literal(it)}" }.orEmpty()
                            "https://musicbrainz.org/ws/2/recording/?query=${escaped(expr)}&fmt=json&limit=18"
                        }
                        MetadataSource.Deezer -> {
                            val expr = "track:${literal(queryTitle)}" +
                                queryArtist?.let { " artist:${literal(it)}" }.orEmpty() +
                                queryAlbum?.takeIf { queryArtist != null }?.let { " album:${literal(it)}" }.orEmpty()
                            "https://api.deezer.com/search/track?q=${escaped(expr)}&limit=18"
                        }
                    }
                    try {
                        val rows = if (provider == MetadataSource.MusicBrainz) mbGate.withLock {
                            delay((lastMb + 1050L - SystemClock.elapsedRealtime()).coerceAtLeast(0L))
                            currentCoroutineContext().ensureActive()
                            if (!allowed()) return@withLock null
                            lastMb = SystemClock.elapsedRealtime()
                            titleMetadataRows(JSONObject(fetchMetadataHttps(url, 640 * 1024, false).decodeToString()), provider)
                        } else titleMetadataRows(JSONObject(fetchMetadataHttps(url, 640 * 1024, false).decodeToString()), provider)
                        if (rows == null) {
                            report(200, "invalid", failure = OnlineLookupFailure.PARSE)
                            MetadataSourceOutcome(attempted = true, retryableFailure = true,
                                failure = OnlineLookupFailure.PARSE, status = 200)
                        } else {
                            report(200, "valid", failure = if (rows.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE)
                            MetadataSourceOutcome(rows, attempted = true, available = true,
                                failure = if (rows.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE,
                                status = 200)
                        }
                    } catch (cancelled: CancellationException) { throw cancelled }
                      catch (failure: MetadataHttpFailure) {
                          report(failure.status, failure = failure.failure)
                          MetadataSourceOutcome(attempted = true,
                              retryableFailure = metadataFailureRetryable(failure.failure),
                              retryAfterMillis = failure.retryAfterMillis, failure = failure.failure,
                              status = failure.status)
                      } catch (_: JSONException) {
                          report(200, "invalid", failure = OnlineLookupFailure.PARSE)
                          MetadataSourceOutcome(attempted = true, retryableFailure = true,
                              failure = OnlineLookupFailure.PARSE, status = 200)
                      } catch (_: Exception) {
                          report(failure = OnlineLookupFailure.TRANSIENT)
                          MetadataSourceOutcome(attempted = true, retryableFailure = true,
                              failure = OnlineLookupFailure.TRANSIENT)
                      }
                }
            }
        } }.awaitAll() }
        // A slower primary may still be pending when the shared lookup switch is disabled.
        if (!allowed()) return@withContext TrackMetadataLookup(
            emptyList(), false, failure = OnlineLookupFailure.PERMISSION,
        )
        val extraAllowed = SupplementalArt.enabled(app)
        val permitted = results.flatMap(MetadataSourceOutcome::rows).filter {
            extraAllowed || (it.source != MetadataSource.NetEase && it.source != MetadataSource.TheAudioDB)
        }
        val failure = strongestMetadataFailure(results.map {
            MetadataFailureSignal(it.failure, it.status)
        })
        TrackMetadataLookup(
            permitted,
            providerAvailable = results.any { it.attempted && it.available },
            retryableFailure = metadataHasRetryableFailure(results),
            retryAfterMillis = results.mapNotNull(MetadataSourceOutcome::retryAfterMillis).maxOrNull(),
            failure = failure.failure.takeIf { it != OnlineLookupFailure.NONE }
                ?: if (permitted.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE,
            status = failure.status,
        )
    }

    suspend fun cover(options: List<TrackMetadataCandidate>): TrackMetadataCoverLookup = withContext(Dispatchers.IO) {
        fun permitted(url: String) = allowed() &&
            ((publicImageUrl(url) == null && publicImageUrl(url,true) == null) || SupplementalArt.enabled(app))
        val routes = safeCoverCandidates(options).filter(::permitted).associateWith { url ->
            val key = MessageDigest.getInstance("SHA-256").digest(url.encodeToByteArray()).joinToString("") {
                "%02x".format(Locale.ROOT,it.toInt() and 255)
            }
            File(directory,"$key.jpg")
        }
        for ((url,file) in routes) {
            currentCoroutineContext().ensureActive()
            if (permitted(url) && usableArtworkFile(file)) {
                file.setLastModified(System.currentTimeMillis())
                return@withContext TrackMetadataCoverLookup(uri = Uri.fromFile(file).toString())
            }
        }
        var retryableFailure = false
        var retryAfterMillis: Long? = null
        val failures = mutableListOf<MetadataFailureSignal>()
        for ((url,file) in routes) {
            currentCoroutineContext().ensureActive()
            if (!permitted(url)) continue
            val body = try { fetchMetadataHttps(url, 3 * 1024 * 1024, true) }
                catch (cancelled: CancellationException) { throw cancelled }
                catch (failure: MetadataHttpFailure) {
                    retryableFailure = retryableFailure || metadataFailureRetryable(failure.failure)
                    retryAfterMillis = listOfNotNull(retryAfterMillis, failure.retryAfterMillis).maxOrNull()
                    failures += MetadataFailureSignal(failure.failure, failure.status)
                    null
                }
                catch (_: Exception) {
                    retryableFailure = true
                    failures += MetadataFailureSignal(OnlineLookupFailure.TRANSIENT)
                    null
                } ?: continue
            val data = normalizedMetadataImage(body)
            if (data == null) {
                retryableFailure = true
                failures += MetadataFailureSignal(OnlineLookupFailure.PARSE)
                continue
            }
            currentCoroutineContext().ensureActive()
            if (!permitted(url)) continue
            try {
                directory.mkdirs()
                val image = AtomicFile(file)
                val out = image.startWrite()
                try { out.write(data); image.finishWrite(out) }
                catch (failure: Throwable) { image.failWrite(out); throw failure }
            } catch (cancelled: CancellationException) { throw cancelled }
              catch (_: Exception) { continue }
            val covers = directory.listFiles { row -> row.extension == "jpg" }.orEmpty()
            var size = covers.sumOf(File::length)
            var count = covers.size
            for (old in covers.filter { it != file }.sortedBy(File::lastModified)) {
                if (size <= 96 * 1024 * 1024L && count <= 500) break
                val length = old.length()
                if (old.delete()) {
                    synchronized(evicted) { evicted += Uri.fromFile(old).toString() }
                    size -= length; count--
                }
            }
            return@withContext TrackMetadataCoverLookup(uri = Uri.fromFile(file).toString())
        }
        val failure = strongestMetadataFailure(failures)
        TrackMetadataCoverLookup(
            retryableFailure = retryableFailure,
            retryAfterMillis = retryAfterMillis,
            failure = failure.failure.takeIf { it != OnlineLookupFailure.NONE } ?: OnlineLookupFailure.NO_MATCH,
            status = failure.status,
        )
    }
    private companion object {
        val mbGate = Mutex()
        var lastMb = 0L
    }
}

internal fun safeCoverCandidates(options: List<TrackMetadataCandidate>): List<String> {
    val providers = if (Locale.getDefault().country.equals("CN",true))
        listOf(MetadataSource.NetEase,MetadataSource.MusicBrainz,MetadataSource.Deezer,MetadataSource.TheAudioDB)
        else MetadataSource.entries
    val perSource = providers.map { source -> options.filter { it.source == source }.flatMap(::coverUrls).distinct() }
    return (0..2).flatMap { index -> perSource.mapNotNull { it.getOrNull(index) } }
        .distinct().filter { allowedMetadataUrl(it, true) != null }.take(8)
}
internal fun allowedMetadataUrl(value: String, image: Boolean): URI? {
    val uri = runCatching { URI(value) }.getOrNull() ?: return null
    val host = uri.host?.lowercase(Locale.ROOT) ?: return null
    if (uri.scheme != "https" || uri.userInfo != null || uri.fragment != null || uri.port !in setOf(-1,443) ||
        uri.rawPath.isNullOrBlank()) return null
    fun below(domain: String) = host == domain || host.endsWith(".$domain")
    return uri.takeIf { if (image) below("coverartarchive.org") || below("archive.org") || below("dzcdn.net") ||
        publicImageUrl(value) != null || publicImageUrl(value,true) != null
      else host == "musicbrainz.org" || host == "api.deezer.com" }
}
private fun imageOrigin(uri: URI) = when {
    publicImageUrl(uri.toString()) != null -> "netease"
    publicImageUrl(uri.toString(),true) != null -> "audiodb"
    uri.host.endsWith("dzcdn.net",true) -> "deezer"
    else -> "archive"
}

internal fun usableArtworkFile(file: File): Boolean {
    if (!file.isFile || file.length() !in 10L..4_194_304L) return false
    val bitmap = BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = 64 }) ?: return false
    bitmap.recycle()
    return true
}

private fun escaped(v: String) = URLEncoder.encode(v, Charsets.UTF_8.name())
private fun literal(v: String) = "\"" + v.replace("\\", "\\\\").replace("\"", "\\\"") + "\""

private suspend fun fetchMetadataHttps(url: String, limit: Int, image: Boolean): ByteArray {
    var uri = allowedMetadataUrl(url,image) ?: throw IOException("Unknown metadata host")
    repeat(4) {
        currentCoroutineContext().ensureActive()
        val startedAt = SystemClock.elapsedRealtime()
        val provider = when (uri.host.lowercase(Locale.ROOT)) {
            "musicbrainz.org" -> "musicbrainz"
            "api.deezer.com" -> "deezer"
            "music.163.com" -> "netease"
            "www.theaudiodb.com" -> "audiodb"
            "coverartarchive.org" -> "coverartarchive"
            else -> "metadata"
        }
        val request = uri.toURL().openConnection() as HttpURLConnection
        var status: Int? = null
        var redirectHost: String? = null
        try {
            request.instanceFollowRedirects = false
            request.connectTimeout = 2_700
            request.readTimeout = 3_300
            request.setRequestProperty("Accept", if (image) "image/*" else "application/json")
            request.setRequestProperty("User-Agent", "PrismFlow/0.1 (Android music player; https://github.com/shanbei2033/PrismWave)")
            status = request.responseCode
            redirectHost = request.getHeaderField("Location")?.let { location ->
                runCatching { uri.resolve(location).host }.getOrNull()
            }
            if (image && status in 300..399) {
                OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(provider, status, redirectHost,
                    parse = "n/a", cache = "bypass", elapsedMs = SystemClock.elapsedRealtime() - startedAt,
                    phase = "transport"))
                val location = request.getHeaderField("Location") ?: throw IOException("No cover redirect")
                val target = allowedMetadataUrl(uri.resolve(location).toASCIIString(),true) ?: throw IOException("Unknown cover redirect")
                if (imageOrigin(target) != imageOrigin(uri)) throw IOException("Unexpected provider change")
                uri = target
                return@repeat
            }
            if (status != 200 || request.contentLengthLong > limit) {
                val failure = if (status == 200) OnlineLookupFailure.PARSE else onlineLookupFailure(status)
                OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(provider, status, redirectHost,
                    parse = if (failure == OnlineLookupFailure.PARSE) "invalid" else "n/a", cache = "bypass",
                    elapsedMs = SystemClock.elapsedRealtime() - startedAt, failure = failure,
                    phase = "transport"))
                val retryAfter = metadataRetryAfter(
                    status, request.getHeaderField("Retry-After"), System.currentTimeMillis(),
                )
                throw MetadataHttpFailure(status, failure, retryAfter)
            }
            val result = request.inputStream.use { input ->
                val bytes = ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                while (true) {
                    currentCoroutineContext().ensureActive()
                    val n = input.read(buffer)
                    if (n == -1) break
                    if (n <= 0 || n > limit - bytes.size()) throw IOException("Metadata body exceeds limit")
                    bytes.write(buffer,0,n)
                }
                bytes.toByteArray()
            }
            OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(provider, status, redirectHost,
                parse = "n/a", cache = "bypass", elapsedMs = SystemClock.elapsedRealtime() - startedAt,
                phase = "transport"))
            return result
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: MetadataHttpFailure) {
            throw failure
        } catch (failure: Exception) {
            OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(provider, status, redirectHost,
                parse = "n/a", cache = "bypass",
                elapsedMs = SystemClock.elapsedRealtime() - startedAt, failure = OnlineLookupFailure.TRANSIENT,
                phase = "transport"))
            throw failure
        } finally { request.disconnect() }
    }
    throw IOException("Too many artwork redirects")
}

internal fun normalizedMetadataImage(data: ByteArray): ByteArray? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(data,0,data.size,bounds)
    if (bounds.outWidth !in 32..8192 || bounds.outHeight !in 32..8192 ||
        bounds.outWidth.toLong() * bounds.outHeight > 24_000_000L) return null
    val edge = maxOf(bounds.outWidth,bounds.outHeight)
    var down = 1
    while (edge / down > 1536) down *= 2
    val bitmap = BitmapFactory.decodeByteArray(data, 0, data.size, BitmapFactory.Options().apply { inSampleSize = down }) ?: return null
    return try {
        val output = ByteArrayOutputStream()
        if (!bitmap.compress(Bitmap.CompressFormat.JPEG,91,output)) null else output.toByteArray()
    } finally { bitmap.recycle() }
}
