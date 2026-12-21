package io.github.shanbei2033.prismwave.nativeapp.playback

import androidx.media3.common.Player
import androidx.media3.exoplayer.source.ShuffleOrder
import java.lang.reflect.Proxy
import org.junit.Assert.*
import org.junit.Test

class PlaybackQueuePolicyTest {
    @Test fun usesWholeVisibleFilteredOrderAndStartsAtTappedRow() {
        val full = (0 until 480).map { row -> track("track-$row") }
        val visible = full.filterIndexed { row, _ -> row % 3 == 0 }.reversed()
        val index = visible.associateBy(PlaybackTrack::id)
        val chosen = visible[81]
        val plan = contextPlaybackQueue(visible.map(PlaybackTrack::id), chosen.id, index::get) { true }
            ?: error("Visible and playable")
        assertEquals(160, plan.tracks.size)
        assertEquals(visible, plan.tracks)
        assertEquals(81, plan.startIndex)
        assertEquals(chosen, plan.tracks[plan.startIndex])
        val next = distinctQueueNeighbor(plan.startIndex, 82, plan.tracks.size)
        val previous = distinctQueueNeighbor(plan.startIndex, 80, plan.tracks.size)
        assertEquals(visible[82], next?.let(plan.tracks::get))
        assertEquals(visible[80], previous?.let(plan.tracks::get))
        assertNull(plan.tracks.firstOrNull { it.id == "track-1" })
    }

    @Test fun ignoresUnavailableNeighborsAndStaleReferencesWithoutChangingOrder() {
        val fixture = listOf(track("z"), track("a"), track("b"), track("c"), track("d")).associateBy(PlaybackTrack::id)
        val plan = contextPlaybackQueue(
            listOf("z", "z", "missing", "c", "a", "b", "d"), "a",
            { if (it == "d") track("not-d") else fixture[it] }
        ) { it.id != "c" } ?: error("Visible and playable")
        assertEquals(listOf("z", "a", "b"), plan.tracks.map(PlaybackTrack::id))
        assertEquals(1, plan.startIndex)
    }

    @Test fun neverSelectsNeighborIfTappedTrackIsGoneUnplayableOrOutsideContext() {
        val fixture = listOf(track("a"), track("b"), track("x")).associateBy(PlaybackTrack::id)
        assertNull(contextPlaybackQueue(listOf("a", "stale", "b"), "stale", fixture::get) { true })
        assertNull(contextPlaybackQueue(listOf("a", "b"), "x", fixture::get) { true })
        assertNull(contextPlaybackQueue(listOf("a", "b"), "b", fixture::get) { it.id != "b" })
        assertNull(contextPlaybackQueue(listOf("a", "b"), "b", { if (it == "b") track("x") else fixture[it] }) { true })
        assertNull(contextPlaybackQueue(emptyList(), "a", fixture::get) { true })
    }

    @Test fun distinguishesTwoVisibleEntriesForTheSameTrackWithoutChangingCatalogIdentity() {
        val fixture = listOf(track("a"), track("b"), track("c")).associateBy(PlaybackTrack::id)
        val entries = listOf(
            PlaybackContextEntry("entry1", "a"),
            PlaybackContextEntry("entry2", "b"),
            PlaybackContextEntry("entry3", "a"),
            PlaybackContextEntry("entry4", "c")
        )
        val plan = contextPlaybackEntries(entries, "entry3", fixture::get) { true }
            ?: error("Second stable entry is visible and playable")
        assertEquals(listOf("a", "b", "a", "c"), plan.tracks.map(PlaybackTrack::id))
        assertEquals(2, plan.startIndex)
        assertEquals(fixture["a"], plan.tracks[plan.startIndex])
        assertEquals("entry3", entries[plan.startIndex].entryId)
        assertNull(contextPlaybackEntries(entries, "a", fixture::get) { true })
    }

    @Test fun refusesAbsentSelfAndOutOfRangeNeighborsButAcceptsPlayerWrapIndices() {
        assertNull(distinctQueueNeighbor(0, -1, 4))
        assertNull(distinctQueueNeighbor(3, -1, 4))
        assertNull(distinctQueueNeighbor(0, 0, 1))
        assertNull(distinctQueueNeighbor(-1, 1, 4))
        assertNull(distinctQueueNeighbor(3, 4, 4))
        assertEquals(3, distinctQueueNeighbor(0, 3, 4))
        assertEquals(0, distinctQueueNeighbor(3, 0, 4))
    }

    @Test fun usesMedia3ShuffleOrderRatherThanAnAuxiliaryQueue() {
        val count = 140
        val order = ShuffleOrder.DefaultShuffleOrder(count, 1701L)
        val trace = generateSequence(order.firstIndex) { index ->
            order.getNextIndex(index).takeUnless { it == -1 }
        }.toList()
        assertEquals((0 until count).toSet(), trace.toSet())
        assertEquals(count, trace.distinct().size)
        assertNotEquals((0 until count).toList(), trace)
        val index = trace[72]
        assertEquals(trace[73], distinctQueueNeighbor(index, order.getNextIndex(index), count))
        assertEquals(trace[71], distinctQueueNeighbor(index, order.getPreviousIndex(index), count))
    }

    @Test fun cyclesUsingLatestFlagsAndTouchesNoTrackProgressOrIntent() {
        var repeat = Player.REPEAT_MODE_OFF
        var shuffle = false
        val visited = mutableListOf<String>()
        val proxy = Proxy.newProxyInstance(Player::class.java.classLoader, arrayOf(Player::class.java)) { _, method, args ->
            visited.add(method.name)
            when (method.name) {
                "getRepeatMode" -> repeat
                "getShuffleModeEnabled" -> shuffle
                "setRepeatMode" -> repeat = args[0] as Int
                "setShuffleModeEnabled" -> shuffle = args[0] as Boolean
                // Any seek, queue edit, play or pause from the production mode helper fails this test.
                else -> error("Unexpected player operation: ${method.name}")
            }
        } as Player
        val modes = (1..8).map {
            proxy.applyPlaybackMode(PlaybackMode.fromFlags(repeat, shuffle).next())
            PlaybackMode.fromFlags(repeat, shuffle)
        }
        val firstPass = listOf(PlaybackMode.REPEAT_ALL, PlaybackMode.REPEAT_ONE, PlaybackMode.SHUFFLE, PlaybackMode.SEQUENTIAL)
        assertEquals(firstPass + firstPass, modes)
        assertEquals(Player.REPEAT_MODE_OFF, repeat)
        assertFalse(shuffle)
        assertTrue("Actual player flags were set", visited.containsAll(listOf("setRepeatMode", "setShuffleModeEnabled")))
    }

    @Test fun migratesLegacyCombinedFlagsToShuffleIntent() {
        assertEquals(PlaybackMode.SHUFFLE, PlaybackMode.fromFlags(Player.REPEAT_MODE_ONE, shuffle = true))
        assertEquals(PlaybackMode.SHUFFLE, PlaybackMode.fromFlags(Player.REPEAT_MODE_OFF, shuffle = true))
        assertEquals(PlaybackMode.REPEAT_ALL, PlaybackMode.fromFlags(Player.REPEAT_MODE_ALL, shuffle = false))
        assertEquals(PlaybackMode.REPEAT_ONE, PlaybackMode.fromFlags(Player.REPEAT_MODE_ONE, shuffle = false))
    }

    @Test fun mixedForYouContextPreservesAllVirtualOnlineAndLocalSiblingTracks() {
        val local1 = PlaybackTrack("saf:1", "Local One", "Artist A", "Album A", "content://test/1", durationMs = 210_000L)
        val online1 = PlaybackTrack(
            "netease:65528", "十年", "陈奕迅", "黑白灰",
            virtualOnlineUri("netease:65528", "netease", "65528"), durationMs = 205_000L,
        )
        val editorial1 = PlaybackTrack(
            "editorial:today:0", "Trending Song", "Artist B", "Album B",
            virtualOnlineUri("editorial:today:0"), durationMs = 195_000L,
        )
        val local2 = PlaybackTrack("saf:2", "Local Two", "Artist C", "Album C", "content://test/2", durationMs = 180_000L)
        val online2 = PlaybackTrack(
            "qq:001OyHbk2MSIi4", "演员", "薛之谦", "绅士",
            virtualOnlineUri("qq:001OyHbk2MSIi4", "qq", "001OyHbk2MSIi4"), durationMs = 261_000L,
        )
        val all = listOf(local1, online1, editorial1, local2, online2)
        val byId = all.associateBy(PlaybackTrack::id)

        assertTrue(online1.isVirtualOnline)
        assertTrue(editorial1.isVirtualOnline)
        assertFalse(local1.isVirtualOnline)
        assertEquals("netease:65528", extractVirtualOnlineTrackId(online1.uri))
        assertEquals("editorial:today:0", extractVirtualOnlineTrackId(editorial1.uri))

        // Tapping local1 MUST keep all 4 upcoming online + local tracks in Up Next!
        val fromLocal = contextPlaybackQueue(all.map(PlaybackTrack::id), local1.id, byId::get) { true }!!
        assertEquals(5, fromLocal.tracks.size)
        assertEquals(0, fromLocal.startIndex)
        assertEquals(listOf("saf:1", "netease:65528", "editorial:today:0", "saf:2", "qq:001OyHbk2MSIi4"), fromLocal.tracks.map(PlaybackTrack::id))

        // Tapping middle online track preserves BOTH previous and upcoming tracks!
        val fromMiddle = contextPlaybackQueue(all.map(PlaybackTrack::id), editorial1.id, byId::get) { true }!!
        assertEquals(5, fromMiddle.tracks.size)
        assertEquals(2, fromMiddle.startIndex)
        assertEquals(1, distinctQueueNeighbor(fromMiddle.startIndex, 1, fromMiddle.tracks.size))
        assertEquals(3, distinctQueueNeighbor(fromMiddle.startIndex, 3, fromMiddle.tracks.size))

        // Local resume snapshot still excludes virtual online:// tracks safely!
        val snap = snapshotLocalQueue(all, currentIndex = 0, positionMs = 5_000L, shuffle = false, repeatMode = Player.REPEAT_MODE_OFF)
        assertEquals(listOf("saf:1", "saf:2"), snap.tracks.map(PlaybackTrack::id))

        // OnlineMediaResolverBridge remembers per-stream Referer headers cleanly
        OnlineMediaResolverBridge.clearHeaders()
        OnlineMediaResolverBridge.rememberHeaders("https://m7.music.126.net/song.mp3", mapOf("Referer" to "https://music.163.com/"))
        assertEquals(mapOf("Referer" to "https://music.163.com/"), OnlineMediaResolverBridge.headersFor("https://m7.music.126.net/song.mp3"))

        // OnlineQueueCatalogRegistry uses LRU eviction (retains recently accessed Up Next tracks past 512)
        io.github.shanbei2033.prismwave.nativeapp.OnlineQueueCatalogRegistry.clearForTests()
        val pinned = io.github.shanbei2033.prismwave.nativeapp.catalog.CatalogTrack("pinned:0", "Pinned", "Artist", "", 200_000L, provider = "netease", providerTrackId = "1")
        io.github.shanbei2033.prismwave.nativeapp.OnlineQueueCatalogRegistry.remember(pinned)
        for (i in 1..600) {
            // Re-touch pinned mid-way so LRU keeps it while evicting cold entries
            if (i == 400) assertNotNull(io.github.shanbei2033.prismwave.nativeapp.OnlineQueueCatalogRegistry.get("pinned:0"))
            io.github.shanbei2033.prismwave.nativeapp.OnlineQueueCatalogRegistry.remember(
                io.github.shanbei2033.prismwave.nativeapp.catalog.CatalogTrack("cold:$i", "Song $i", "Artist", "", 180_000L),
            )
        }
        assertNotNull("LRU must retain recently accessed Up Next track", io.github.shanbei2033.prismwave.nativeapp.OnlineQueueCatalogRegistry.get("pinned:0"))
        assertNull("LRU must evict oldest cold entry", io.github.shanbei2033.prismwave.nativeapp.OnlineQueueCatalogRegistry.get("cold:1"))
        io.github.shanbei2033.prismwave.nativeapp.OnlineQueueCatalogRegistry.clearForTests()
    }

    private fun track(id: String) = PlaybackTrack(id, id, "Example artist", "Example album", "content://test/$id")
}
