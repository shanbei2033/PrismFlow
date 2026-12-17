package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ArtworkSourcePolicyTest {
    @Test fun artworkAlternativesRequireExactPublicIdentityAndKnownStaticHosts() {
        val art = "https://p1.music.126.net/Ln5%3D%3D/32983.jpg"
        val hint = PublicArtworkHint("Yellow","Coldplay","Parachutes",266000L)
        val track = CatalogTrack("netease:111","Yellow","Coldplay","Parachutes",265000L,art,provider="netease")
        assertEquals(art,matchingPublicArtwork(hint,listOf(track)))
        assertNull(matchingPublicArtwork(hint,listOf(track.copy(title="Yellow (Live)"))))
        assertNull(matchingPublicArtwork(hint,listOf(track.copy(artist="Someone else"))))
        assertNull(matchingPublicArtwork(hint,listOf(track.copy(durationMs=163000L))))
        listOf("https://p1.music.126.net.evil.example/1.jpg", "$art?auth=1",
            "https://user@p1.music.126.net/album.jpg","https://r2.theaudiodb.com/images/media/artist/thumb/av.jpg")
            .forEach { assertNull(publicImageUrl(it)) }
    }

    @Test fun genreFallbackCannotReadImportedFilesOrUploadAnArtistOverride() {
        val link = "https://api.deezer.com/album/7852923737/image"
        val hit = CatalogTrack("editorial:style-pop:0","Yellow","Coldplay","Parachutes",265000L,link)
        PublicArtworkSeeds.rememberSection("style-pop",listOf(hit.copy(id="local:0"),hit.copy(artist="/my/path"),
            hit.copy(title="content://media/music"),hit.copy(playbackUri="content://library")))
        assertNull(PublicArtworkSeeds[link])
        PublicArtworkSeeds.rememberSection("style-pop",listOf(hit))
        assertEquals("Coldplay",PublicArtworkSeeds[link]?.artist)
    }

    @Test fun audioDbRecognizesTheFirstPartyR2ServiceAndNeverUsesTheWrongAlbum() {
        val cdn = "https://r2.theaudiodb.com/images/media/"
        val cover = cdn + "album/thumb/unique.jpg"
        val portrait = cdn + "artist/thumb/uxrqxy1347913147.jpg"
        val root = JSONObject("""{"album":[{"strArtist":"Coldplay","strAlbum":"Parachutes","strAlbumThumb":"$cover"}],
            "artists":[{"strArtist":"Coldplay","strArtistThumb":"$portrait"}]}""")
        assertEquals(cover,parseAudioDbImage(root,"Coldplay","Parachutes"))
        assertEquals(portrait,parseAudioDbImage(root,"coldplay",null))
        assertNull(parseAudioDbImage(root,"Coldplay","Another record"))
        assertNull(parseAudioDbImage(root,"Lookalike",null))
        assertNull(publicImageUrl(cover.replace("r2.","proxy."),true))
        assertNull(publicImageUrl(cover.replace("album/thumb/","album/art/"),true))
        assertNull(publicImageUrl(cover+"?auth=token",true))
        assertEquals(PortraitSource.NetEase,orderedPortraitSources("Miles Davis","CN").first())
    }
}
