package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.net.InetAddress
import java.net.URI
import java.util.Locale
import org.json.JSONArray
import org.json.JSONObject

enum class OnlineQualityPreference(
    val code: String,
    val labelZh: String,
    val labelEn: String,
    val gdStudioBitrate: String,
    val fallbackBitrates: List<String>,
    val lxQualityCode: String,
) {
    STANDARD_128(
        code = "128k",
        labelZh = "128k 标准",
        labelEn = "128k Standard",
        gdStudioBitrate = "128",
        fallbackBitrates = listOf("128"),
        lxQualityCode = "128k",
    ),
    HIGH_320(
        code = "320k",
        labelZh = "320k 高品质",
        labelEn = "320k High",
        gdStudioBitrate = "320",
        fallbackBitrates = listOf("320", "192", "128"),
        lxQualityCode = "320k",
    ),
    LOSSLESS_FLAC(
        code = "flac",
        labelZh = "FLAC 无损",
        labelEn = "FLAC Lossless",
        gdStudioBitrate = "999",
        fallbackBitrates = listOf("999", "740", "320", "192", "128"),
        lxQualityCode = "flac",
    );

    companion object {
        fun fromCode(raw: String?): OnlineQualityPreference =
            entries.firstOrNull { it.code.equals(raw, ignoreCase = true) } ?: HIGH_320
    }
}

data class MusicSource(
    val name: String,
    val provider: String,
    val url: String,
    val urlPath: String = "url",
    val titlePath: String? = null,
    val idPath: String? = null,
)

data class SourceGroup(
    val name: String,
    val sources: List<MusicSource>,
    val enabled: Boolean = false,
    val subscription: String? = null,
    val builtIn: Boolean = false,
    val script: String? = null,
) {
    val isLxScript: Boolean get() = !script.isNullOrBlank()
    val providers: List<String> get() = sources.map { it.provider }.distinct()
}

data class OnlinePlaybackResolution(
    val playbackUrl: String,
    val provider: String,
    val providerTrackId: String? = null,
    val headers: Map<String, String> = emptyMap(),
    val coverUrl: String? = null,
    val durationMs: Long = 0L,
    val candidateKey: String = "",
    val backupSourceName: String? = null,
)

data class SourceCheckResult(
    val title: String,
    val provider: String,
    val outcome: String,
    val httpStatus: Int? = null,
    val milliseconds: Long = 0L,
)

internal val SupportedOnlineProviders = setOf(
    "netease", "qq", "kugou", "kuwo", "migu", "taihe", "audius", "joox",
)

private val ipv4Literal = Regex("""^\d{1,3}(?:\.\d{1,3}){3}$""")

internal fun isPublicHttpsUrl(value: String?): Boolean {
    if (value.isNullOrBlank() || value.length > 2048) return false
    val uri = runCatching { URI(value) }.getOrNull() ?: return false
    if (!uri.scheme.equals("https", ignoreCase = true)) return false
    if (uri.rawUserInfo != null) return false
    if (uri.port !in setOf(-1, 443)) return false
    val host = uri.host?.lowercase(Locale.ROOT) ?: return false
    if (!host.contains('.') || host.startsWith('.') || host.endsWith('.')) return false
    if (host == "localhost" || host.endsWith(".local") || host.endsWith(".localhost")) return false
    if (host.startsWith('[') || host.contains(':') || ipv4Literal.matches(host)) return false
    return true
}

internal fun isPublicIpAddress(address: InetAddress): Boolean {
    if (address.isAnyLocalAddress || address.isLoopbackAddress ||
        address.isLinkLocalAddress || address.isSiteLocalAddress || address.isMulticastAddress
    ) return false
    val bytes = address.address
    if (bytes.size == 4) {
        val b0 = bytes[0].toInt() and 0xFF
        val b1 = bytes[1].toInt() and 0xFF
        if (b0 == 0 || b0 == 10 || b0 == 127 || b0 >= 224) return false
        if (b0 == 169 && b1 == 254) return false
        if (b0 == 172 && b1 in 16..31) return false
        if (b0 == 192 && b1 == 168) return false
        if (b0 == 100 && b1 in 64..127) return false
        if (b0 == 198 && (b1 == 18 || b1 == 19)) return false
    } else if (bytes.size == 16) {
        val b0 = bytes[0].toInt() and 0xFF
        val b1 = bytes[1].toInt() and 0xFF
        if ((b0 and 0xE0) != 0x20) return false
        if (b0 == 0x20 && b1 == 0x02) return false
    }
    return true
}

internal fun readJsonPath(root: Any?, path: String): String? {
    var current: Any? = root
    for (segment in path.split('.')) {
        if (segment.isEmpty()) return null
        current = when (current) {
            is JSONObject -> if (current.isNull(segment)) null else current.opt(segment)
            is JSONArray -> {
                val index = segment.toIntOrNull() ?: return null
                if (index !in 0 until current.length() || current.isNull(index)) null else current.opt(index)
            }
            else -> return null
        }
        if (current == null || current === JSONObject.NULL) return null
    }
    return when (current) {
        is String -> current
        is Number, is Boolean -> current.toString()
        else -> null
    }
}

/**
 * In-memory route latency & failure backoff ranker matching desktop SourcePriority.cs.
 * Lower rank is better; Double.POSITIVE_INFINITY means temporarily cooled down, and
 * expired cooldowns re-enter at a neutral background probe rank behind healthy routes.
 */
internal class SourcePriority(private val clockMs: () -> Long = { System.currentTimeMillis() }) {
    private data class Sample(
        val milliseconds: Double?,
        val failures: Int,
        val updatedMs: Long,
        val retryAtMs: Long?,
    )

    private val samples = HashMap<String, Sample>()

    @Synchronized
    fun ready(key: String, milliseconds: Double) {
        val previous = samples[key]?.milliseconds
        val latency = if (previous != null) previous * 0.65 + milliseconds * 0.35 else milliseconds
        samples[key] = Sample(latency, 0, clockMs(), null)
    }

    @Synchronized
    fun failed(key: String, threshold: Int = 2) {
        val now = clockMs()
        val previous = samples[key]
        if (previous?.retryAtMs != null && previous.retryAtMs > now) return
        val failures = if (previous == null || now - previous.updatedMs > TTL_MS) 1
        else minOf(5, previous.failures + 1)
        val retryAt = if (failures < threshold) null else now + (5_000L shl (failures - threshold))
        samples[key] = Sample(previous?.milliseconds, failures, now, retryAt)
    }

    @Synchronized
    fun rank(key: String): Double {
        val now = clockMs()
        val sample = samples[key] ?: return DEFAULT_RANK
        if (now - sample.updatedMs > TTL_MS) return DEFAULT_RANK
        val retryAt = sample.retryAtMs
        if (retryAt != null) return if (retryAt > now) Double.POSITIVE_INFINITY else EXPIRED_COOLDOWN_PROBE_RANK
        if (sample.failures > 0) return DEGRADED_RANK
        return sample.milliseconds ?: DEFAULT_RANK
    }

    @Synchronized
    fun reset(key: String) {
        samples.remove(key)
    }

    @Synchronized
    fun resetAll() {
        samples.clear()
    }

    private companion object {
        const val TTL_MS = 5 * 60_000L
        const val DEFAULT_RANK = 1500.0
        const val EXPIRED_COOLDOWN_PROBE_RANK = 2_500.0
        const val DEGRADED_RANK = 15_000.0
    }
}
