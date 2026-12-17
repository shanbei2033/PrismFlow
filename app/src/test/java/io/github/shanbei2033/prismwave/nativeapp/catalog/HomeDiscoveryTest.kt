package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.junit.Assert.*
import org.junit.Test

class HomeDiscoveryTest {
    private fun song(id: String, title: String = id, artist: String = "Artist $id", local: Boolean = false,
        playable: Boolean = true) = CatalogTrack(id, title, artist, "", 10000,
        playbackUri = when { !playable -> null; local -> "content://fixture/$id"; else -> "https://public.example/$id.mp3" },
        provider = if (local) null else "public", providerTrackId = if (local) null else id)
    private fun section(id: String, vararg songs: CatalogTrack) = PublicHomeSection(id, id, "", songs.toList())

    @Test fun coldStartPrefersPlayableNonChartDiscoveryAvoidingCrossProviderDuplicates() {
        val chart = song("chart", "One", "Same")
        val copiedChart = song("different-source", " Ｏｎｅ ", "SAME")
        val first = song("song", "Two", "Björk")
        val copy = song("different-id", " Two  ", "BJÖRK")
        val blocked = song("blocked", playable = false)
        val feed = PublicHomeFeed("today", section("today", chart),
            listOf(section("channel", first, blocked)), listOf(section("style-ambient", copy, copiedChart)), emptyList())
        val result = mixHomeRecommendations(feed, CatalogSnapshot(), emptyList(), online = true)
        assertFalse(result.fromLibrary)
        assertEquals(listOf("different-id", "chart"), result.tracks.map { it.id })
    }

    @Test fun importUsesActualArtistMatchesAndLocalFallbackWithoutNetwork() {
        val imported = song("local-a", "Existing", "Shared", local = true)
        val same = song("same", "Existing", "Shared")
        val match = song("new", "Related", "SHARED")
        val unrelated = song("unrelated", "Other", "Different")
        val feed = PublicHomeFeed("today", null, listOf(section("channel", unrelated, same, match)),
            emptyList(), emptyList())
        val library = CatalogSnapshot(listOf(imported))
        val result = mixHomeRecommendations(feed, library, emptyList(), online = true)
        assertEquals(listOf("new", "local-a", "unrelated"), result.tracks.map { it.id })
        assertTrue(result.fromLibrary)
        assertEquals(listOf("local-a"),
            mixHomeRecommendations(feed, library, emptyList(), online = false).tracks.map { it.id })
    }

    @Test fun refreshMovesPreviousPicksDownEvenWithVerySmallSections() {
        val feed = PublicHomeFeed("today", null, listOf(section("channel", song("a"), song("b"), song("c"))),
            emptyList(), emptyList())
        val first = mixHomeRecommendations(feed, CatalogSnapshot(), emptyList(), online = true, limit = 1)
        val next = mixHomeRecommendations(feed, CatalogSnapshot(), emptyList(), online = true, batch = 1,
            previous = first.tracks.map(CatalogTrack::id).toSet(), limit = 1)
        assertEquals(1, next.tracks.size)
        assertNotEquals(first.tracks.first().id, next.tracks.first().id)
    }

    @Test fun thematicChannelsKeepUniqueTracksAndPreventGenericDuplicates() {
        val duplicate = song("dup", "A Song", "Artist")
        val copy = song("different-id", " a song ", "ARTIST")
        val electronic = song("b")
        val globalOnly = song("c")
        val chart = section("chart", duplicate)
        val feed = PublicHomeFeed("today", chart,
            listOf(section("global", copy, globalOnly), section("copy-only", duplicate)),
            listOf(section("style-electronic", duplicate, electronic)), emptyList())
        val rails = feed.distinctRails("en-US")
        assertEquals(listOf("Night Drive", "global"), rails.channels.map { it.title })
        assertEquals(listOf("dup", "b", "c"), rails.channels.flatMap { it.tracks }.map { it.id })
        assertTrue(rails.explore.isEmpty())
        assertEquals(listOf(duplicate), feed.trending?.tracks)
    }
}
