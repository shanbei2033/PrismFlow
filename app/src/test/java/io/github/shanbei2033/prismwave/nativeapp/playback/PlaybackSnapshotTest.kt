package io.github.shanbei2033.prismwave.nativeapp.playback

import org.junit.Assert.*
import org.junit.Test

class PlaybackSnapshotTest {
    @Test fun keepsLocalOrderAndPositionEvenWithOnlineItemsBetweenThem() {
        val first = local(1)
        val second = local(2)
        val snapshot = snapshotLocalQueue(listOf(first, remote(), second), 2, 124L, true, 2)
        assertEquals(listOf(first, second), snapshot.tracks)
        assertEquals(1, snapshot.index)
        assertEquals(124L, snapshot.positionMs)
        assertTrue(snapshot.shuffle)
        assertEquals(2, snapshot.repeatMode)
    }

    @Test fun neverPersistsOnlineMediaOrRemoteArtwork() {
        val snapshot = snapshotLocalQueue(
            listOf(remote(), local(1).copy(artworkUri = "https://example.test/cover?test-secret")),
            0, 123L, false, 0
        )
        assertEquals("1", snapshot.tracks.single().id)
        assertNull(snapshot.tracks.single().artworkUri)
        assertEquals(0, snapshot.index)
        assertEquals(0L, snapshot.positionMs)
    }

    @Test fun boundedSnapshotAlwaysRetainsFocusedLocalTrack() {
        val snapshot = snapshotLocalQueue(List(800, ::local), 760, 42, false, 0)
        assertEquals(250, snapshot.tracks.size)
        assertEquals("760", snapshot.tracks[snapshot.index].id)
        assertEquals(42L, snapshot.positionMs)
    }

    @Test fun emptySnapshotRetainsNoPosition() {
        val snapshot = snapshotLocalQueue(listOf(remote()), 0, 42, false, 0)
        assertTrue(snapshot.tracks.isEmpty())
        assertEquals(0, snapshot.index)
        assertEquals(0L, snapshot.positionMs)
    }

    private fun local(number: Int) = PlaybackTrack(
        number.toString(), "fixture", "artist", "album", "content://fixture/$number"
    )

    private fun remote() = PlaybackTrack(
        "remote", "fixture", "", "", "https://example.test/audio?test-secret"
    )
}
