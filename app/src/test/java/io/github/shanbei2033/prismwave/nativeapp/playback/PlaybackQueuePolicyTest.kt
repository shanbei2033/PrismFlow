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

    private fun track(id: String) = PlaybackTrack(id, id, "Example artist", "Example album", "content://test/$id")
}
