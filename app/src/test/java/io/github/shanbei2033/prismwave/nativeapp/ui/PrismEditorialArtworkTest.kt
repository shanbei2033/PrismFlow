package io.github.shanbei2033.prismwave.nativeapp.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class PrismEditorialArtworkTest {
    @Test fun deezerAliasesDoNotCrowdOutOtherSources() {
        val p = "https://api.deezer.com/album/1/image"
        val d2 = "https://cdn-images.dzcdn.net/art-two"
        val a = "https://discovery.audius.co/art"
        val i = "https://is1-ssl.mzstatic.com/art"
        assertEquals(listOf(p, a, i, d2), variedArtworkCandidates(p, listOf(p, d2, a, i)))
    }

    @Test fun unsafeAndDuplicatedArtworkDoesNotWasteCandidateBudget() {
        val good = "https://images.example.org/album.jpg"
        assertEquals(listOf(good), variedArtworkCandidates("https://name@bad.example/image",
            listOf("", "http://untrusted.example/art", good, good, "file:///local", "not url"), 2))
        assertTrue(variedArtworkCandidates(good, listOf(good), 0).isEmpty())
    }

    @Test fun identicalAlbumNamesUnderDistinctArtistsRetainDistinctEntriesAndArt() {
        val one=PrismTrack("1","Song one","Artist A","Greatest Hits")
        val two=PrismTrack("2","Song two","Artist A","Greatest Hits","content://art")
        val three=PrismTrack("3","Song three","Artist B","Greatest Hits")
        val noAlbum=PrismTrack("4","Song four","Artist B","未知专辑")
        val groups=albumsForLibrary(listOf(one,two,three,noAlbum))
        assertEquals(2,groups.size)
        assertEquals(listOf(one,two),groups.first { it.artist=="Artist A" }.tracks)
        assertEquals("content://art",groups.first { it.artist=="Artist A" }.artwork)
    }
}
