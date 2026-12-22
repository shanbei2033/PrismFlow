package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ArtworkSourcePolicyTest {
    @Test fun artworkSidecarsNeedTreePermissionAndExactSameDirectoryBasenames() {
        val children = listOf(SidecarChild("audio", "Track.MP3"),
            SidecarChild("prefix", "Track remix.jpg"), SidecarChild("folder", "Track.png", directory = true),
            SidecarChild("jpeg", "track.JPEG"), SidecarChild("png", "Track.PNG"))

        assertTrue(selectArtworkChildren("audio", children, hasTreeReadPermission = false).isEmpty())
        assertEquals(listOf("jpeg", "png"), selectArtworkChildren(
            "audio", children, hasTreeReadPermission = true).map(SidecarChild::id))
        assertTrue(selectArtworkChildren("missing", children, hasTreeReadPermission = true).isEmpty())
    }

    @Test fun existingAndManualArtworkKeepPriorityAndMissingSidecarAllowsOnlineFallback() {
        assertEquals("embedded", preferredLocalArtwork("embedded", "sidecar"))
        assertEquals("old-valid", preferredLocalArtwork("old-valid", null))
        assertEquals("sidecar", preferredLocalArtwork(null, "sidecar"))
        assertEquals("picked", preferredArtworkUri("picked", "sidecar", "online"))
        assertEquals("old-valid", preferredArtworkUri(
            null, preferredLocalArtwork("old-valid", null), "online"))
        assertEquals("sidecar", preferredArtworkUri(null, "sidecar", "online"))

        val noMatch = selectArtworkChildren("audio", listOf(SidecarChild("audio", "Track.mp3"),
            SidecarChild("other", "Another.png")), hasTreeReadPermission = true).firstOrNull()?.id
        assertNull(noMatch)
        assertEquals("online", preferredArtworkUri(null, preferredLocalArtwork(null, noMatch), "online"))
    }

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

    @Test fun standardOnlineSourcesAllowItunesNetEaseAndQqWithoutPersonalArtworkFlag() {
        // When onlineMaterialsEnabled == true, iTunes + NetEase + QQ/GdStudio are standard sources even if PERSONAL_ARTWORK == false!
        assertTrue(isStandardOnlineArtworkSourceAllowed(MetadataSource.ITunes, onlineMaterialsEnabled = true, personalArtworkEnabled = false))
        assertTrue(isStandardOnlineArtworkSourceAllowed(MetadataSource.NetEase, onlineMaterialsEnabled = true, personalArtworkEnabled = false))
        assertTrue(isStandardOnlineArtworkSourceAllowed(MetadataSource.GdStudio, onlineMaterialsEnabled = true, personalArtworkEnabled = false))
        assertFalse(isStandardOnlineArtworkSourceAllowed(MetadataSource.TheAudioDB, onlineMaterialsEnabled = true, personalArtworkEnabled = false))
        assertTrue(isStandardOnlineArtworkSourceAllowed(MetadataSource.TheAudioDB, onlineMaterialsEnabled = true, personalArtworkEnabled = true))
        assertFalse(isStandardOnlineArtworkSourceAllowed(MetadataSource.NetEase, onlineMaterialsEnabled = false, personalArtworkEnabled = true))

        assertTrue(isMetadataCoverUrlPermitted("https://p1.music.126.net/abc/cover.jpg", onlineMaterialsEnabled = true, personalArtworkEnabled = false))
        assertTrue(isMetadataCoverUrlPermitted("https://y.gtimg.cn/music/photo_new/T002R800x800M000abc.jpg", onlineMaterialsEnabled = true, personalArtworkEnabled = false))
        assertTrue(isMetadataCoverUrlPermitted("https://is1-ssl.mzstatic.com/image/thumb/1/600x600bb.jpg", onlineMaterialsEnabled = true, personalArtworkEnabled = false))
        assertFalse(isMetadataCoverUrlPermitted("https://r2.theaudiodb.com/images/media/album/thumb/a.jpg", onlineMaterialsEnabled = true, personalArtworkEnabled = false))
        assertTrue(isMetadataCoverUrlPermitted("https://r2.theaudiodb.com/images/media/album/thumb/a.jpg", onlineMaterialsEnabled = true, personalArtworkEnabled = true))
    }
}
