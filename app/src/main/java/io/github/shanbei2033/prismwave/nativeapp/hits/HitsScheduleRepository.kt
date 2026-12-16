package io.github.shanbei2033.prismwave.nativeapp.hits

import java.io.IOException
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URI
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

class HitsScheduleRepository(
    private val fetch: (String) -> String = ::fetchOfficial
) {
    suspend fun load(now: Instant = Instant.now()): HitsSchedule = withContext(Dispatchers.IO) {
        val manifest = JSONObject(fetch("${Root}latest.json"))
        val active = LocalDate.parse(manifest.getString("active_edition_date"))
        val declared = manifest.getString("schedule_url")
        require(declared == scheduleUrl(active)) { "节目单位置无效。" }
        val today = now.atZone(ZoneOffset.UTC).toLocalDate()
        // Prefer today's schedule; a stale published date is retained as explicit expired state.
        val urls = listOf(scheduleUrl(today), declared).distinct()
        var failure: Exception? = null
        for (url in urls) {
            try {
                val schedule = parseHitsSchedule(fetch(url))
                require(url == scheduleUrl(schedule.date)) { "节目单日期不匹配。" }
                return@withContext schedule
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                failure = e
            }
        }
        throw IOException("无法读取 HITS 节目单。", failure)
    }
}

private const val Root = "https://raw.githubusercontent.com/shanbei2033/prismwave-hits/main/"
private fun scheduleUrl(date: LocalDate) = "${Root}schedules/$date.json"

private fun fetchOfficial(url: String): String {
    require(url.startsWith(Root))
    val connection = URI(url).toURL().openConnection() as HttpURLConnection
    return try {
        connection.instanceFollowRedirects = false
        connection.connectTimeout = 5000
        connection.readTimeout = 8000
        connection.setRequestProperty("Accept", "application/json")
        if (connection.responseCode != 200) throw IOException("HTTP ${connection.responseCode}")
        connection.inputStream.use { input ->
            val output = ByteArrayOutputStream()
            val buffer = ByteArray(8192)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                if (output.size() + count > 4 * 1024 * 1024) throw IOException("节目单太大。")
                output.write(buffer, 0, count)
            }
            output.toByteArray().toString(Charsets.UTF_8)
        }
    } finally {
        connection.disconnect()
    }
}

internal fun parseHitsSchedule(raw: String): HitsSchedule {
    val json = JSONObject(raw.trimStart('\uFEFF'))
    val date = LocalDate.parse(json.getString("edition_date"))
    val programs = json.optJSONArray("tracks").objects().mapNotNull { item ->
        val id = item.string("station_track_id") ?: return@mapNotNull null
        val title = item.string("title") ?: return@mapNotNull null
        val artist = item.string("artist") ?: return@mapNotNull null
        val window = item.window() ?: return@mapNotNull null
        val provider = item.string("audio_provider") ?: "HITS"
        val explicit = item.string("audio_url")?.takeIf(::validHttps)
        // Match the desktop's public Audius stream rule; other missing providers remain unavailable.
        val audius = item.string("provider_track_id")?.takeIf { it.matches(Regex("[A-Za-z0-9_-]{1,64}")) }
        val url = explicit ?: if (provider.equals("audius", true) && audius != null)
            "https://api.audius.co/v1/tracks/$audius/stream" else null
        HitsProgram(id, title, artist, item.string("album").orEmpty(), provider, url,
            item.string("cover_url")?.takeIf(::validHttps), window, item.optLong("duration_ms").coerceAtLeast(0))
    }.sortedBy { it.window.start }
    return HitsSchedule(date, programs, json.optJSONArray("off_air_windows").objects().mapNotNull { it.window() })
}

private fun JSONArray?.objects(): List<JSONObject> =
    if (this == null) emptyList() else (0 until length()).mapNotNull(::optJSONObject)

private fun JSONObject.string(key: String): String? = opt(key).let { (it as? String)?.trim()?.takeIf(String::isNotEmpty) }
private fun JSONObject.window(): HitsWindow? = runCatching {
    val start = Instant.parse(getString("start_at"))
    val end = Instant.parse(getString("end_at"))
    if (end.isAfter(start)) HitsWindow(start, end) else null
}.getOrNull()

private fun validHttps(raw: String): Boolean = runCatching {
    val uri = URI(raw)
    uri.scheme == "https" && !uri.host.isNullOrEmpty() && uri.userInfo == null
}.getOrDefault(false)
