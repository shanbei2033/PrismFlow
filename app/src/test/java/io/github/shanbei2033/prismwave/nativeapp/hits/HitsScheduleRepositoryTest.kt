package io.github.shanbei2033.prismwave.nativeapp.hits

import java.io.IOException
import java.time.Instant
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class HitsScheduleRepositoryTest {
    private val now = Instant.parse("2026-12-16T14:00:19Z")
    private val json = """{
        "edition_date":"2026-12-16","tracks":[{
          "station_track_id":"fixture","start_at":"2026-12-16T14:00:00Z",
          "end_at":"2026-12-16T14:03:00Z","title":"Local test","artist":"Fixture artist",
          "audio_provider":"audius","provider_track_id":"mRaOxp1","duration_ms":180000
        }]
    }"""

    @Test fun todayDoesNotDependOnTomorrowManifest() = runBlocking {
        val requests = mutableListOf<String>()
        val station = HitsScheduleRepository { uri ->
            requests += uri
            if (uri == "schedules/2026-12-16.json") json else error("manifest not needed")
        }.load(now)
        val pos = station.position(now)
        assertEquals(listOf("schedules/2026-12-16.json"), requests)
        assertEquals(HitsStatus.LIVE, pos.status)
        assertEquals(19_000L, pos.elapsedMs)
        assertEquals("https://api.audius.co/v1/tracks/mRaOxp1/stream", pos.current?.audioUrl)
    }

    @Test fun yesterdayAtMostIsExpiredNotLiveFallback() = runBlocking {
        val yesterday = "2026-12-15"
        val repo = HitsScheduleRepository { path ->
            when (path) {
                "latest.json" -> """{"active_edition_date":"$yesterday","schedule_url":"https://raw.githubusercontent.com/shanbei2033/prismwave-hits/main/schedules/$yesterday.json"}"""
                "schedules/$yesterday.json" -> json.replace("2026-12-16", yesterday)
                else -> throw IOException("404")
            }
        }
        assertEquals(HitsStatus.SCHEDULE_EXPIRED, repo.load(now).position(now).status)
    }

    @Test fun invalidManifestCannotChooseAnOutsideUrl() = runBlocking {
        val requests = mutableListOf<String>()
        val repo = HitsScheduleRepository { path ->
            requests += path
            if (path == "latest.json") """{"active_edition_date":"2026-12-15","schedule_url":"https://outside.example/a.json"}"""
            else throw IOException("404")
        }
        assertTrue(runCatching { repo.load(now) }.exceptionOrNull() is IOException)
        assertEquals(listOf("schedules/2026-12-16.json", "latest.json"), requests)
    }

    @Test fun otherMissingProvidersRemainUnavailable() {
        val position = parseHitsSchedule(json.replace("audius", "other")).position(now)
        assertEquals(HitsStatus.SOURCE_UNAVAILABLE, position.status)
        assertNull(position.current?.audioUrl)
    }
}
