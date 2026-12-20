package io.github.shanbei2033.prismwave.nativeapp

import io.github.shanbei2033.prismwave.nativeapp.catalog.CatalogTrack
import org.junit.Assert.*
import org.junit.Test

class NativeCollectionsTest {
    @Test fun legacyIdsMigrateDeterministicallyAndUnavailableRowsStayVisible() {
        val legacy = """[{"id":"p1","name":"收藏歌单","tracks":["saf:one","saf:gone","saf:two"]}]"""
        val a = PlaylistCollectionsCodec.load(null, legacy).single()
        val secondRead = PlaylistCollectionsCodec.load(null, legacy)
        assertEquals(listOf(a), secondRead)
        assertEquals(a, PlaylistCollectionsCodec.load(PlaylistCollectionsCodec.encode(listOf(a)), legacy).single())
        val resolved = PlaylistTrackResolver(listOf(local("one"), local("two"))).resolve(a)
        assertEquals(listOf("saf:one", "saf:gone", "saf:two"), resolved.map { it.entry.trackId })
        assertFalse(resolved[1].isInCurrentCatalog)
        assertNull(resolved[1].track.playbackUri)
    }

    @Test fun storedOnlineIdentityDoesNotKeepSignedStreamArtworkOrHeaders() {
        val ref = checkNotNull(playlistReference(remote(), "e-1"))
        val encoded = PlaylistCollectionsCodec.encode(listOf(playlist().withAdded(ref)))
        assertFalse(encoded.contains("https"))
        assertFalse(encoded.contains("signed-token"))
        val persisted = PlaylistCollectionsCodec.load(encoded, null).single().entries.single()
        assertEquals("netease", persisted.provider)
        assertEquals("1731", persisted.providerTrackId)
        assertEquals("示例曲", persisted.title)
        assertNull(persisted.metadataOnly().playbackUri)
        assertNull(persisted.metadataOnly().artworkUri)
    }

    @Test fun providerResolutionMatchesExactIdAndNeverSilentlySwapsTracks() {
        val ref = checkNotNull(playlistReference(remote(), "e-1"))
        val wrong = remote().copy(id = ref.trackId, providerTrackId = "9999", title = "错误曲目")
        val offline = PlaylistTrackResolver(emptyList(), listOf(wrong)).resolve(ref)
        assertFalse(offline.isInCurrentCatalog)
        assertEquals("1731", offline.track.providerTrackId)
        assertNull(offline.track.playbackUri)
        val exact = remote().copy(id = "alternate:1731", title = "同一首曲目的最新信息")
        val available = PlaylistTrackResolver(emptyList(), listOf(wrong, exact)).resolve(ref)
        assertTrue(available.isInCurrentCatalog)
        assertEquals(exact, available.track)
        assertEquals(ref.entryId, available.entry.entryId)
    }

    @Test fun duplicateProviderAliasEnrichesExistingEntryButDoesNotCreateADuplicate() {
        val first = checkNotNull(playlistReference(remote(), "persist-id"))
        val alias = checkNotNull(playlistReference(remote().copy(id = "catalog:alias", artist = "新艺人信息"), "other-id"))
        val saved = playlist().withAdded(first).withAdded(alias)
        assertEquals(1, saved.entries.size)
        assertEquals(first.entryId, saved.entries.single().entryId)
        assertEquals(first.trackId, saved.entries.single().trackId)
        assertEquals("新艺人信息", saved.entries.single().artist)
    }

    @Test fun moveAndRemoveRetainStableEntryIdentityAndManageCollageByReference() {
        val rows = (1..4).map { i -> checkNotNull(playlistReference(local(i.toString()), "e-$i")) }
        val saved = playlist().copy(entries = rows)
        assertNull(saved.withCollage(rows.take(3).map { it.entryId }))
        assertNull(saved.withCollage(List(4) { "e-1" }))
        val custom = checkNotNull(saved.withCollage(rows.map { it.entryId }))
        val moved = checkNotNull(custom.withMoved(0, 3))
        assertEquals(listOf("e-2", "e-3", "e-4", "e-1"), moved.entries.map { it.entryId })
        assertEquals(rows, moved.collageEntries)
        assertNull(moved.withMoved(-1, 2))
        assertEquals(emptyList<String>(), moved.without { it.entryId == "e-4" }.collageEntryIds)
        val art = PlaylistTrackResolver(listOf(local("1").copy(artworkUri = "content://fixture/art"))).resolveCollage(moved)
        assertEquals(listOf("content://fixture/art", null, null, null), art)
    }

    @Test fun invalidProviderAndRawMediaIdentitiesAreRejected() {
        assertNull(playlistReference(remote().copy(id = "https://example.test/audio?t=signed-token")))
        assertNull(playlistReference(remote().copy(providerTrackId = "track?token=secret")))
        assertNull(playlistReference(remote().copy(provider = null)))
        assertNotNull(playlistReference(local("example")))
    }

    @Test fun corruptNewStateDoesNotFallBackToStaleLegacyState() {
        val legacy = """[{"id":"p1","name":"旧","tracks":["saf:old"]}]"""
        assertThrows(Exception::class.java) { PlaylistCollectionsCodec.load("{not-valid", legacy) }
        assertThrows(Exception::class.java) {
            PlaylistCollectionsCodec.load("""{"version":2,"playlists":[{"id":"p1","name":"旧","entries":[{"id":"e1","trackId":"saf:t"},{"id":"e1","trackId":"saf:o"}]}]}""", legacy)
        }
    }

    @Test fun withAddedNeverDuplicatesProviderIdentityAcrossSeparateTrackIds() {
        val legacyRow = SavedPlaylistEntry("e-1", "t1")
        val providerRow = SavedPlaylistEntry("e-2", "t2", "Song", "Artist", "Album", 120_000, "netease", "1731")
        val initial = playlist().copy(entries = listOf(legacyRow, providerRow))
        val conflicting = SavedPlaylistEntry("e-3", "t1", "Song", "Artist", "Album", 120_000, "netease", "1731")
        val updated = initial.withAdded(conflicting)
        // Must remain decodable without violating provider-identity uniqueness.
        val roundTrip = PlaylistCollectionsCodec.load(PlaylistCollectionsCodec.encode(listOf(updated)), null)
        assertEquals(1, roundTrip.size)
        assertEquals(2, roundTrip.single().entries.size)
        assertNull(roundTrip.single().entries.first { it.trackId == "t1" }.identity)
    }

    private fun playlist() = SavedPlaylist("p1", "歌单", emptyList())

    private fun local(id: String) = CatalogTrack("saf:$id", "Track $id", "", "", 90_000L,
        playbackUri = "content://fixture/$id")

    private fun remote() = CatalogTrack("netease:1731", "示例曲 https://example.test/title?signed-token", "演唱者", "专辑",
        60_000L, "https://cover.example.test/art?signed-token", "https://media.example.test/audio?signed-token",
        "netease", "1731")
}
