package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.Context
import android.util.AtomicFile
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.URI
import java.net.URL
import java.time.LocalDate
import java.time.ZoneId
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import org.json.JSONObject
import javax.net.ssl.HttpsURLConnection

data class DailyAlbumEdition(val day: LocalDate, val album: PublicHomeAlbum, val tracks: List<CatalogTrack>)

class DailyAlbumRepository(context: Context) {
    private val file = AtomicFile(File(context.applicationContext.filesDir, "daily-album-native-v1.json"))

    suspend fun load(candidates: List<PublicHomeAlbum>, online: Boolean): DailyAlbumEdition? = withContext(Dispatchers.IO) {
        val today = LocalDate.now(ZoneId.of("Asia/Shanghai"))
        val cached = synchronized(CacheGate) {
            runCatching {
                if (file.baseFile.length() > MAX_BYTES) error("Daily album cache exceeds limit")
                val json = JSONObject(file.readFully().decodeToString())
                parseDailyAlbum(LocalDate.parse(json.getString("day")), json.getJSONObject("data"))
            }.getOrNull()
        }
        if (!online || cached?.day == today) return@withContext cached
        val deadline = android.os.SystemClock.elapsedRealtime() + 10_000
        val initial = candidates.filter { isAlbumId(it.id) }.map { it.id }.distinct()
        val ids = if (initial.isNotEmpty()) initial else runCatching {
            currentCoroutineContext().ensureActive()
            val discovered = request("/api/discovery/newAlbum", deadline).optJSONArray("albums")
            (0 until (discovered?.length()?.coerceAtMost(70) ?: 0)).mapNotNull {
                discovered?.optJSONObject(it)?.takeIf { json -> json.optInt("size") >= 3 }
                    ?.optIdString("id")?.takeIf(::isAlbumId)
            }.distinct()
        }.getOrDefault(emptyList())
        if (ids.isEmpty()) return@withContext cached
        val first = Math.floorMod(today.toEpochDay(), ids.size.toLong()).toInt()
        val rotated = ids.drop(first) + ids.take(first)
        for (id in rotated.sortedBy { it == cached?.album?.id }.take(3)) {
            currentCoroutineContext().ensureActive()
            if (android.os.SystemClock.elapsedRealtime() >= deadline) break
            val document = runCatching { request("/api/v1/album/$id", deadline) }.getOrNull() ?: continue
            val edition = parseDailyAlbum(today, document)?.takeIf { it.album.id == id } ?: continue
            currentCoroutineContext().ensureActive()
            synchronized(CacheGate) {
                runCatching {
                    val stream = file.startWrite()
                    try {
                        stream.write(JSONObject().put("day", today.toString()).put("data", document).toString().encodeToByteArray())
                        file.finishWrite(stream)
                    } catch (error: Throwable) {
                        file.failWrite(stream)
                        throw error
                    }
                }
            }
            return@withContext edition
        }
        cached
    }

    private fun request(path: String, deadline: Long): JSONObject {
        val remaining = (deadline - android.os.SystemClock.elapsedRealtime()).coerceAtMost(4_000).toInt()
        if (remaining <= 0) throw IOException("Daily album request ended")
        val connection = URL("https://music.163.com$path").openConnection() as HttpsURLConnection
        try {
            connection.connectTimeout = remaining
            connection.readTimeout = remaining
            connection.instanceFollowRedirects = false
            connection.setRequestProperty("User-Agent", "PrismFlow/0.1 (Android)")
            connection.setRequestProperty("Referer", "https://music.163.com/")
            connection.setRequestProperty("Accept", "application/json")
            if (connection.responseCode != 200 || connection.contentLength > MAX_BYTES)
                throw IOException("Daily album metadata unavailable")
            return connection.inputStream.use { stream ->
                val buffer = ByteArray(8192)
                val result = ByteArrayOutputStream()
                while (true) {
                    val left = (deadline - android.os.SystemClock.elapsedRealtime()).toInt()
                    if (left <= 0) throw IOException("Daily album metadata timed out")
                    connection.readTimeout = left.coerceAtMost(4_000).coerceAtLeast(1)
                    val n = stream.read(buffer)
                    if (n < 0) break
                    if (result.size() + n > MAX_BYTES || android.os.SystemClock.elapsedRealtime() > deadline)
                        throw IOException("Daily album metadata exceeds limits")
                    result.write(buffer, 0, n)
                }
                JSONObject(result.toString(Charsets.UTF_8.name()))
            }
        } finally { connection.disconnect() }
    }

    private companion object {
        val CacheGate = Any()
        const val MAX_BYTES = 1024 * 1024
    }
}

internal fun isAlbumId(id: String) = id.length in 1..19 && id.all { it in '0'..'9' } && id.any { it != '0' }

internal fun parseDailyAlbum(day: LocalDate, root: JSONObject): DailyAlbumEdition? {
    val album = root.optJSONObject("album") ?: return null
    val title = album.optNonNullString("name").takeIf(String::isNotBlank) ?: return null
    val id = album.optIdString("id").takeIf(::isAlbumId) ?: return null
    val artist = album.optJSONObject("artist")?.optNonNullString("name")?.takeIf(String::isNotBlank) ?: return null
    val songs = root.optJSONArray("songs") ?: return null
    if (songs.length() !in 3..100 || album.optInt("size", songs.length()) != songs.length()) return null
    val rawCover = album.optNonNullString("picUrl").replaceFirst("http://", "https://")
    val cover = runCatching { URI(rawCover) }.getOrNull()?.takeIf {
        it.scheme == "https" && it.userInfo == null && it.port in intArrayOf(-1, 443) &&
            it.host?.endsWith(".music.126.net") == true
    }?.toString()
    val tracks = List(songs.length()) { i ->
        val row = songs.optJSONObject(i) ?: return null
        val songId = row.optIdString("id").takeIf(::isAlbumId) ?: return null
        val name = row.optNonNullString("name").takeIf(String::isNotBlank) ?: return null
        val performers = row.optJSONArray("ar") ?: row.optJSONArray("artists")
        val credited = (0 until (performers?.length() ?: 0)).mapNotNull {
            performers?.optJSONObject(it)?.optNonNullString("name")?.takeIf(String::isNotBlank)
        }.joinToString(", ").ifBlank { artist }
        CatalogTrack("netease:$songId", name, credited, title, row.optLong("dt", row.optLong("duration")).coerceAtLeast(0),
            cover, playbackUri = null, provider = "netease", providerTrackId = songId)
    }
    if (tracks.map(CatalogTrack::id).distinct().size != tracks.size) return null
    return DailyAlbumEdition(day, PublicHomeAlbum(id, title, artist, cover), tracks)
}
