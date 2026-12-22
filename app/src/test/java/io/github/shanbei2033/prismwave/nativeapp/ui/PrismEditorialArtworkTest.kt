package io.github.shanbei2033.prismwave.nativeapp.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PrismEditorialArtworkTest {
    @Test fun chinaFastTier0AndLocalFilePrioritizeAheadOfOverseasDeezerAndAudius() {
        val local = "file:///data/user/0/app/cache/cover.jpg"
        val ne = "https://p1.music.126.net/abc/netease.jpg"
        val qq = "https://y.gtimg.cn/music/photo_new/T002R800x800M000abc.jpg"
        val itunes = "https://is1-ssl.mzstatic.com/image/thumb/art.jpg"
        val general = "https://images.example.org/general.jpg"
        val p = "https://api.deezer.com/album/1/image"
        val d2 = "https://cdn-images.dzcdn.net/art-two"
        val a = "https://discovery.audius.co/art"
        val sp = "https://i.scdn.co/image/spotify123"

        // Local file:// FIRST -> Tier-0 China-fast -> Tier-1 general -> Tier-2 slow overseas (round-robin per tier).
        assertEquals(
            listOf(local, itunes, ne, qq, general, p, a, sp),
            variedArtworkCandidates(p, listOf(p, d2, a, sp, general, itunes, ne, qq, local), limit = 8),
        )
        // Within Tier-2 overseas, Deezer aliases (api.deezer.com + dzcdn.net) still do not crowd out Audius;
        // Tier-0 iTunes still ranks ahead of Tier-2 Deezer/Audius.
        assertEquals(listOf(itunes, p, a, d2), variedArtworkCandidates(p, listOf(p, d2, a, itunes)))

        assertTrue(isChinaFastArtworkUrl(local))
        assertTrue(isChinaFastArtworkUrl(ne))
        assertTrue(isChinaFastArtworkUrl(qq))
        assertTrue(isChinaFastArtworkUrl("https://img4.kuwo.cn/star/albumcover/500/a.jpg"))
        assertTrue(isChinaFastArtworkUrl("https://imge.kugou.com/stdmusic/480/a.jpg"))
        assertTrue(isChinaFastArtworkUrl("https://d.musicapp.migu.cn/data/a.jpg"))
        assertTrue(isChinaFastArtworkUrl("https://image.joox.com/cover.jpg"))
        assertFalse(isChinaFastArtworkUrl(p))
        assertFalse(isChinaFastArtworkUrl(d2))
        assertFalse(isChinaFastArtworkUrl(a))
        assertFalse(isChinaFastArtworkUrl(sp))
    }

    @Test fun unsafeAndDuplicatedArtworkDoesNotWasteCandidateBudget() {
        val good = "https://images.example.org/album.jpg"
        assertEquals(
            listOf(good),
            variedArtworkCandidates(
                "https://name@bad.example/image",
                listOf("", "http://untrusted.example/art", good, good, "file:///../etc/passwd", "not url"),
                2,
            ),
        )
        // China-fast http:// CDN upgrades cleanly to https://
        assertEquals(
            listOf("https://p2.music.126.net/a/b.jpg"),
            variedArtworkCandidates("http://p2.music.126.net/a/b.jpg", emptyList(), 2),
        )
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
