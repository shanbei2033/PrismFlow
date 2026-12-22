package io.github.shanbei2033.prismwave.nativeapp.catalog

import kotlinx.coroutines.CancellationException
import org.json.JSONObject
import java.io.IOException
import java.net.URI
import java.net.URLEncoder

/**
 * Pure adapter around the explicitly authorized provider client. No fallback mirror or
 * default endpoints are configured by this layer. Never log provider envelopes or signed URLs.
 */
interface AuthorizedNetEaseClient {
    suspend fun search(query: String): List<CatalogTrack>
    suspend fun playback(trackId: String, bitrate: Int): NetEaseResponse
}

data class NetEaseResponse(val status: Int, val body: String)

class NetEaseCatalogProvider(private val client: AuthorizedNetEaseClient) : CatalogProvider {
    override val id: String = "netease"

    override suspend fun search(query: String): List<CatalogTrack> {
        val normalized = query.trim()
        if (normalized.isEmpty()) return emptyList()
        return client.search(normalized)
            .filter { it.provider == id && isProviderTrackId(it.providerTrackId) }
            .distinctBy(CatalogTrack::providerTrackId)
            .map { it.copy(playbackUri = null) }
    }

    override suspend fun playback(track: CatalogTrack): ProviderPlaybackResult {
        val trackId = track.providerTrackId
        if (track.provider != id || trackId == null || !isProviderTrackId(trackId)) {
            return ProviderPlaybackResult.Failed(ProviderPlaybackFailure.UNAVAILABLE)
        }
        var previewOnly = false
        try {
            for (bitrate in intArrayOf(320000, 128000)) {
                when (val result = parseResponse(trackId, client.playback(trackId, bitrate))) {
                    is ProviderPlaybackResult.Ready -> return result
                    is ProviderPlaybackResult.Failed -> when (result.reason) {
                        ProviderPlaybackFailure.PREVIEW_ONLY -> previewOnly = true
                        ProviderPlaybackFailure.UNAVAILABLE -> Unit
                        else -> return result // Respect an explicit denial. No other host/track.
                    }
                }
            }
        } catch (error: CancellationException) {
            throw error
        } catch (_: IOException) {
            return ProviderPlaybackResult.Failed(ProviderPlaybackFailure.NETWORK)
        }
        return ProviderPlaybackResult.Failed(
            if (previewOnly) ProviderPlaybackFailure.PREVIEW_ONLY else ProviderPlaybackFailure.UNAVAILABLE)
    }

    companion object {
        fun parseResponse(expectedId: String, response: NetEaseResponse): ProviderPlaybackResult {
            fun fail(reason: ProviderPlaybackFailure) = ProviderPlaybackResult.Failed(reason)
            when (response.status) {
                401 -> return fail(ProviderPlaybackFailure.SIGN_IN)
                403 -> return fail(ProviderPlaybackFailure.ACCESS_DENIED)
                404 -> return fail(ProviderPlaybackFailure.UNAVAILABLE)
                in 200..299 -> Unit
                else -> return fail(ProviderPlaybackFailure.NETWORK)
            }

            val root = try { JSONObject(response.body) }
                catch (_: org.json.JSONException) { return fail(ProviderPlaybackFailure.NETWORK) }
            when (root.optInt("code")) {
                301, 401 -> return fail(ProviderPlaybackFailure.SIGN_IN)
                403 -> return fail(ProviderPlaybackFailure.ACCESS_DENIED)
                in 500..599 -> return fail(ProviderPlaybackFailure.NETWORK)
            }
            val rows = root.optJSONArray("data") ?: return fail(ProviderPlaybackFailure.UNAVAILABLE)
            for (index in 0 until rows.length()) {
                val row = rows.optJSONObject(index) ?: continue
                if (row.optIdString("id") != expectedId) continue
                when (row.optInt("code")) {
                    301, 401 -> return fail(ProviderPlaybackFailure.SIGN_IN)
                    403 -> return fail(ProviderPlaybackFailure.ACCESS_DENIED)
                    in 500..599 -> return fail(ProviderPlaybackFailure.NETWORK)
                }
                if (row.optJSONObject("freeTrialInfo") != null) return fail(ProviderPlaybackFailure.PREVIEW_ONLY)
                val returnedTimeMs = row.optLong("time", 0L)
                val fee = row.optInt("fee", 0)
                if (returnedTimeMs in 1L..45_000L && (fee == 1 || fee == 4 || row.optJSONObject("freeTrialPrivilege") != null)) {
                    return fail(ProviderPlaybackFailure.PREVIEW_ONLY)
                }
                val value = row.optNonNullString("url")
                if (value.isBlank()) continue
                val normalized = when {
                    value.startsWith("//") -> "https:$value"
                    value.startsWith("http://") -> "https://" + value.removePrefix("http://")
                    else -> value
                }
                val uri = try { URI(normalized) } catch (_: IllegalArgumentException) { continue }
                    catch (_: java.net.URISyntaxException) { continue }
                val host = uri.host?.lowercase(java.util.Locale.ROOT) ?: continue
                if (uri.scheme == "https" && uri.userInfo == null && uri.port in intArrayOf(-1, 443) &&
                    (host.endsWith(".music.126.net") || host.endsWith(".music.163.com"))) {
                    return ProviderPlaybackResult.Ready(normalized, mapOf("Referer" to "https://music.163.com/"))
                }
            }
            return fail(ProviderPlaybackFailure.UNAVAILABLE)
        }

        private fun isProviderTrackId(id: String?) = id != null && id.length in 1..20 && id.all { it in '0'..'9' }

        /** Direct China-fast NetEase public cloudsearch (~110–300ms) for cross-source playback & cover lookup. */
        internal suspend fun searchPublicDirect(
            query: String,
            limit: Int = 10,
            transport: suspend (String) -> PublicSearchResponse = ::requestPublicSearch,
        ): List<CatalogTrack> {
            val clean = query.trim().take(100)
            if (clean.isEmpty()) return emptyList()
            val encoded = URLEncoder.encode(clean, Charsets.UTF_8.name())
            val url = "https://music.163.com/api/cloudsearch/pc?s=$encoded&type=1&limit=${limit.coerceIn(1, 20)}"
            val reply = try {
                transport(url)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                return emptyList()
            }
            if (reply.status !in 200..299) return emptyList()
            return runCatching {
                parsePublicSearch(PublicSource.NETEASE, reply).items
                    .map { it.track }
                    .filter { it.provider == "netease" && isProviderTrackId(it.providerTrackId) }
                    .distinctBy(CatalogTrack::providerTrackId)
            }.getOrDefault(emptyList())
        }
    }
}
