package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.net.SocketTimeoutException
import kotlinx.coroutines.runBlocking

class ArtistPortraitRepositoryTest {
    @Test fun onlyExactUnambiguousArtistCanGetPicture() {
        val result = JSONObject("""{"data":[{"id":1,"name":"Miles Davis Quintet","picture_medium":"https://cdn-images.dzcdn.net/other"},
            {"id":2,"name":"Miles Davis","picture_medium":"https://cdn-images.dzcdn.net/correct"}]}""")
        assertEquals(listOf("https://cdn-images.dzcdn.net/correct"),
            extractArtistPortraits(result, artistPortraitKey("Ｍiles Davis"), PortraitSource.Deezer))
        result.getJSONArray("data").put(JSONObject("""{"id":3,"name":"Miles Davis","picture_medium":"https://cdn-images.dzcdn.net/ambiguous"}"""))
        assertEquals(emptyList<String>(), extractArtistPortraits(result,"miles davis",PortraitSource.Deezer))
        assertEquals(listOf("https://cdn-images.dzcdn.net/correct", "https://cdn-images.dzcdn.net/ambiguous"),
            extractArtistPortraits(result,"miles davis",PortraitSource.Deezer,manual=true))
    }

    @Test fun onlyProviderPhotoHostsAndRealCdnPathsAllowed() {
        val image = "http://p1.music.126.net/a%3Db/49.jpeg"
        assertEquals("https://p1.music.126.net/a%3Db/49.jpeg?param=480y480", portraitUrl(image,PortraitSource.NetEase))
        for (url in listOf("https://music.126.net.invalid.example/a.jpg","https://music.126.net:8443/a.jpg",
            "https://evil@music.126.net/a.jpg","http://127.0.0.1/a","file:///local","https://p1.music.126.net/18686200114669622.jpg")) {
            assertNull(url, portraitUrl(url,PortraitSource.NetEase))
        }
        assertNull(portraitUrl("https://cdn-images.dzcdn.net/images/artist//250x250.jpg",PortraitSource.Deezer))
    }

    @Test fun rateOrResponseFailureNotMatchedAsNoPortrait() {
        assertNull(extractArtistPortraits(JSONObject("""{"code":429}"""), "test", PortraitSource.NetEase))
        assertNull(extractArtistPortraits(JSONObject("""{"error":{"code":4}}"""), "test", PortraitSource.Deezer))
        assertEquals(emptyList<String>(),
            extractArtistPortraits(JSONObject("""{"code":200,"result":{"artistCount":0}}"""), "test", PortraitSource.NetEase))
    }

    @Test fun mockedHttpDenialsRateLimitAndTimeoutEmitOneTypedFinalDiagnostic() = runBlocking {
        val cases = listOf(
            Triple(401, OnlineLookupFailure.PERMISSION, "permission"),
            Triple(403, OnlineLookupFailure.PERMISSION, "permission"),
            Triple(429, OnlineLookupFailure.RATE_LIMIT, "rate-limited"),
            Triple(503, OnlineLookupFailure.TRANSIENT, "transient"),
            Triple(null, OnlineLookupFailure.TRANSIENT, "transient"),
        )
        val originalSink = OnlineLookupDiagnostics.sink
        try {
            for ((status, expected, message) in cases) {
                val events = mutableListOf<OnlineLookupDiagnostic>()
                OnlineLookupDiagnostics.sink = events::add
                var now = 10L
                val actual = recordPortraitLookup("deezer-portrait", { now++ }) {
                    when (status) {
                        null -> throw SocketTimeoutException()
                        200 -> OnlineLookupFailure.NONE
                        else -> throw PortraitLookupException(onlineLookupFailure(status), status)
                    }
                }

                assertEquals(message, expected, actual)
                assertEquals(1, events.size)
                assertEquals(status, events.single().status)
                assertEquals(expected, events.single().failure)
            }
        } finally {
            OnlineLookupDiagnostics.sink = originalSink
        }
    }
}
