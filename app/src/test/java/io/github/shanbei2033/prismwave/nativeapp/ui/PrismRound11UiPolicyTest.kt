package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.compose.ui.graphics.Color
import java.time.Instant
import java.time.ZoneOffset
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PrismRound11UiPolicyTest {
    @Test fun trendsHeroFanUrlsDeduplicatesAndFallsBackCleanly() {
        val feature = PrismFeature(
            id = "daily-top-100",
            title = "趋势",
            artworkUri = "https://cdn.example.com/fallback.jpg",
            tracks = listOf(
                PrismTrack("t1", "Song One", "Artist A", artworkUri = "https://cdn.example.com/a.jpg"),
                PrismTrack("t2", "Song Two", "Artist B", artworkUri = "https://cdn.example.com/a.jpg"),
                PrismTrack("t3", "Song Three", "Artist C", artworkUri = "https://cdn.example.com/b.jpg"),
                PrismTrack("t4", "Song Four", "Artist D", artworkUri = "https://cdn.example.com/c.jpg"),
                PrismTrack("t5", "Song Five", "Artist E", artworkUri = "https://cdn.example.com/d.jpg"),
            ),
        )
        assertEquals(
            listOf(
                "https://cdn.example.com/a.jpg",
                "https://cdn.example.com/b.jpg",
                "https://cdn.example.com/c.jpg",
            ),
            prismTrendsHeroFanUrls(feature, maxCount = 3),
        )

        val singleTrackFeature = PrismFeature(
            id = "daily-top-100",
            title = "趋势",
            artworkUri = "//cdn.example.com/hero.jpg",
            tracks = listOf(
                PrismTrack("t1", "Solo", "Artist", artworkUri = "http://cdn.example.com/solo.jpg"),
                PrismTrack("t2", "Solo Dup", "Artist", artworkUri = "https://cdn.example.com/solo.jpg"),
            ),
        )
        assertEquals(
            listOf("https://cdn.example.com/solo.jpg", "https://cdn.example.com/hero.jpg"),
            prismTrendsHeroFanUrls(singleTrackFeature, maxCount = 3),
        )
    }

    @Test fun trendsHeroPreviewLinesFormatsTopThreeAndOmitsUnknownArtist() {
        val feature = PrismFeature(
            id = "daily-top-100",
            title = "趋势",
            tracks = listOf(
                PrismTrack("t0", "   ", "Ignored"),
                PrismTrack("t1", "晴天", "周杰伦"),
                PrismTrack("t2", "Blinding Lights", "unknown"),
                PrismTrack("t3", "夜曲", "周杰伦"),
                PrismTrack("t4", "Fourth", "Extra"),
            ),
        )
        assertEquals(
            listOf(
                1 to "晴天 - 周杰伦",
                2 to "Blinding Lights",
                3 to "夜曲 - 周杰伦",
            ),
            prismTrendsHeroPreviewLines(feature, maxCount = 3),
        )
    }

    @Test fun radioUpcomingProgramFormatsBroadcastTimeAndRespects24Cap() {
        val epochMs = Instant.parse("2026-12-21T14:05:00Z").toEpochMilli()
        assertEquals("14:05", formatRadioBroadcastTime(epochMs, ZoneOffset.UTC))
        assertEquals("22:05", formatRadioBroadcastTime(epochMs, ZoneOffset.ofHours(8)))
        assertEquals("", formatRadioBroadcastTime(0L, ZoneOffset.UTC))

        val explicit = PrismRadioUpcomingProgram(
            id = "p1",
            title = "Explicit",
            startEpochMs = epochMs,
            startTimeLabel = "09:30",
        )
        assertEquals("09:30", explicit.resolvedStartTimeLabel(ZoneOffset.UTC))

        val derived = PrismRadioUpcomingProgram(
            id = "p2",
            title = "Derived",
            startEpochMs = epochMs,
        )
        assertEquals("14:05", derived.resolvedStartTimeLabel(ZoneOffset.UTC))

        val programs = (1..30).map { i -> PrismRadioUpcomingProgram(id = "prog:$i", title = "Program $i") }
        val radio = PrismRadioState(status = "live", active = true, elapsedMs = 42_000L, upcoming = programs)
        assertEquals(24, prismRadioUpcomingDisplayPrograms(radio).size)

        // Clock stripping must keep upcoming list intact while zeroing ticking elapsedMs.
        val stripped = stripClockForStaticState(PrismUiState(positionMs = 12_000L, radio = radio))
        assertEquals(0L, stripped.radio.elapsedMs)
        assertEquals(30, stripped.radio.upcoming.size)
    }

    @Test fun onlineToLibraryPolicyGuardsLocalAndRadioAndFiltersCleanly() {
        val localTrack = PrismTrack("local:1", "Local Song", "Artist L", isLocal = true)
        val onlineSavedFlag = PrismTrack("online:1", "Cloud Hit", "Artist O", isLocal = false, isSavedOnline = true)
        val onlineSavedById = PrismTrack("online:2", "Trend Pick", "Artist T", isLocal = false, isSavedOnline = false)
        val onlineUnsaved = PrismTrack("online:3", "Unsaved Song", "Artist U", isLocal = false)
        val radioTrack = PrismTrack("hits:99", "Live Radio Song", "DJ", isLocal = false)
        val savedIds = setOf("local:1", "online:2")

        assertFalse(prismIsTrackSavedOnline(localTrack, savedIds))
        assertTrue(prismIsTrackSavedOnline(onlineSavedFlag, savedIds))
        assertTrue(prismIsTrackSavedOnline(onlineSavedById, savedIds))
        assertFalse(prismIsTrackSavedOnline(onlineUnsaved, savedIds))

        assertFalse(prismCanToggleSaveToLibrary(localTrack, radioActive = false))
        assertFalse(prismCanToggleSaveToLibrary(onlineUnsaved, radioActive = true))
        assertFalse(prismCanToggleSaveToLibrary(radioTrack, radioActive = false))
        assertTrue(prismCanToggleSaveToLibrary(onlineUnsaved, radioActive = false))

        val library = listOf(localTrack, onlineSavedFlag, onlineSavedById)
        assertTrue(prismHasSavedOnlineTracks(library, savedIds))
        assertFalse(prismHasSavedOnlineTracks(listOf(localTrack), savedIds))

        assertEquals(3, prismFilterLibraryTracks(library, PrismLibraryFilter.All, "", savedIds).size)
        assertEquals(listOf("local:1"), prismFilterLibraryTracks(library, PrismLibraryFilter.Local, "", savedIds).map(PrismTrack::id))
        assertEquals(
            listOf("online:1", "online:2"),
            prismFilterLibraryTracks(library, PrismLibraryFilter.Online, "", savedIds).map(PrismTrack::id),
        )
        assertEquals(
            listOf("online:2"),
            prismFilterLibraryTracks(library, PrismLibraryFilter.Online, "Trend", savedIds).map(PrismTrack::id),
        )
    }

    @Test fun fullPlayHdCoverRescueTriggersOnlyForSmallOrMissingOnlineFullPlayArt() {
        assertTrue(shouldTriggerFullPlayHdCoverRescue(0, 0, isLocal = false, online = true, title = "Song", edge = 1024))
        assertTrue(shouldTriggerFullPlayHdCoverRescue(250, 250, isLocal = false, online = true, title = "Song", edge = 1024))
        assertTrue(shouldTriggerFullPlayHdCoverRescue(599, 599, isLocal = false, online = true, title = "Song", edge = 768))
        assertFalse(shouldTriggerFullPlayHdCoverRescue(600, 600, isLocal = false, online = true, title = "Song", edge = 1024))
        assertFalse(shouldTriggerFullPlayHdCoverRescue(1200, 1200, isLocal = false, online = true, title = "Song", edge = 1024))
        assertFalse(shouldTriggerFullPlayHdCoverRescue(250, 250, isLocal = true, online = true, title = "Song", edge = 1024))
        assertFalse(shouldTriggerFullPlayHdCoverRescue(250, 250, isLocal = false, online = false, title = "Song", edge = 1024))
        assertFalse(shouldTriggerFullPlayHdCoverRescue(250, 250, isLocal = false, online = true, title = "   ", edge = 1024))
        assertFalse(shouldTriggerFullPlayHdCoverRescue(250, 250, isLocal = false, online = true, title = "Song", edge = 384))
        assertFalse(shouldTriggerFullPlayHdCoverRescue(480, 480, isLocal = false, online = true, title = "Song", edge = 1024, alreadyAttempted = true))
    }

    @Test fun lightAndDarkColorSchemesDisablePurpleSurfaceTintForCleanSheets() {
        assertEquals(Color.White, PrismLightColorScheme.surface)
        assertEquals(Color.Transparent, PrismLightColorScheme.surfaceTint)
        assertEquals(Color.Transparent, PrismDarkColorScheme.surfaceTint)
    }

    @Test fun organicDiagonalAccentFieldDriftsOverTimeWithoutColumnarLocking() {
        val vividMesh = PrismFlowMesh.sample(96, 96, IntArray(96 * 96) { index ->
            val col = (index % 96) * 3 / 96
            when (col) {
                0 -> 0xffe94754.toInt()
                1 -> 0xff4dba7b.toInt()
                else -> 0xff456bd2.toInt()
            }
        })
        val raster = PrismOrganicFieldRaster(seed = 713)
        val t0 = raster.render(0f, vividMesh).copyOf()
        val tLater = raster.render(3.2f, vividMesh).copyOf()

        // Drifting diagonal rotation & Lissajous orbs must visibly evolve over 3.2s.
        val changedPixels = t0.indices.count { t0[it] != tLater[it] }
        assertTrue("Expected dynamic diagonal/orb motion across frame, changed=$changedPixels", changedPixels > t0.size / 2)

        // Vertical uniformity along a single column must vary (non-columnar diagonal flow).
        val midCol = raster.width / 2
        val topQuarter = t0[(raster.height / 4) * raster.width + midCol]
        val bottomQuarter = t0[(raster.height * 3 / 4) * raster.width + midCol]
        val verticalDiff = maxOf(
            kotlin.math.abs((topQuarter shr 16 and 255) - (bottomQuarter shr 16 and 255)),
            kotlin.math.abs((topQuarter shr 8 and 255) - (bottomQuarter shr 8 and 255)),
            kotlin.math.abs((topQuarter and 255) - (bottomQuarter and 255)),
        )
        assertTrue("Expected diagonal vertical variation along center column, diff=$verticalDiff", verticalDiff >= 6)
    }
}
