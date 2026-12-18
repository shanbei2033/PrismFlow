package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class TitleMetadataPolicyTest {
    @Test fun meaningfulSingleCharacterTitleAndPortraitRetry() {
        assertEquals("顔", networkTitle("01 - 顔.flac"))
        assertEquals("X", networkTitle("X"))
        assertNull(networkTitle("!"))
        assertNull(networkTitle("file:private"))
        assertNull(networkTitle("••"))
        assertEquals("顔", OnlineLyricKey("01 - 顔", "歌手", null, 120.0).withoutTrackNumber()?.title)
        assertEquals(PORTRAIT_RETRY_BASE_DELAY_MS, portraitRetryDelay(1, random = { 0.5 }))
        assertEquals(15 * 60_000L, PORTRAIT_RETRY_NO_MATCH_COOLDOWN_MS)
    }

    private fun candidate(id: String, title: String, artist: String, duration: Long, source: MetadataSource = MetadataSource.Deezer) =
        TrackMetadataCandidate(id,title,artist,"A sample album",duration,source,"https://cdn-images.dzcdn.net/images/cover/abc/250x250.jpg")

    @Test fun eligibleForTitleOnlyAfterRemovingAudioSuffixAndTrackNumber() {
        assertEquals("Broken Arrows",networkTitle("055 - Broken Arrows.flac"))
        assertNull(networkTitle("content://media/PrivateSong"))
        assertNull(networkTitle("/phone/download/Song.flac"))
        assertNull(networkTitle("name@personal.example"))
        assertEquals("99 Luftballons",networkTitle("99 Luftballons.flac"))
        val yellow = candidate("1","Yellow","Coldplay",267_000)
        assertEquals(yellow,bestAutomaticMatch("03 - Yellow.flac",null,null,267_000,listOf(yellow)))
        assertEquals("AC/DC",networkHint("AC/DC"))
        assertNull(networkHint("/storage/emulated/0/Private Song"))
        assertNull(networkHint("C:\\Private artists"))
        assertNull(networkHint("file:private"))
        assertNull(networkHint("~/music/Private album"))
    }

    @Test fun picksUniqueTitleAndDurationButKeepsAmbiguityHonest() {
        val one = candidate("1","Spectrum","Artist One",200_000)
        val two = candidate("2","Spectrum","Artist Two",230_000,MetadataSource.MusicBrainz)
        assertEquals(one,bestAutomaticMatch("Spectrum","未知艺人",null,200_000,listOf(one,two)))
        assertNull(bestAutomaticMatch("Spectrum","",null,0,listOf(one,two)))
        assertEquals(one,bestAutomaticMatch("Spectrum",null,null,0,listOf(one)))
        assertNull(bestAutomaticMatch("Spectrum", "The real artist", null, 200_000, listOf(one,two)))
    }

    @Test fun artistsKeepMeaningfulPunctuationButSplitTildeCollaborations() {
        assertEquals(listOf("Kygo","Sandro Cavazza"),
            io.github.shanbei2033.prismwave.nativeapp.ui.prismArtistNames("Kygo~Sandro Cavazza"))
        assertEquals(listOf("Kygo","Sandro Cavazza"),
            io.github.shanbei2033.prismwave.nativeapp.ui.prismArtistNames("Kygo～Sandro Cavazza"))
        assertEquals(listOf("BUNT.","MyGO!!!!!","AC/DC","結束バンド"),
            io.github.shanbei2033.prismwave.nativeapp.ui.prismArtistNames("BUNT., MyGO!!!!!, AC/DC, 結束バンド"))
    }

    @Test fun exactTitleDoesNotMixLiveAndStudio() {
        val live=candidate("1","Spectrum (Live)","Artist One",200_000)
        val studio=candidate("2","Spectrum","Artist One",200_000)
        assertEquals(live,bestAutomaticMatch("Spectrum (Live)",null,null,0,listOf(studio,live)))
    }

    @Test fun deezerAndMusicBrainzUseTitleArtistAlbumAndVerifiedArt() {
        val deezer = JSONObject("""{"data":[{"id":85,"title":"Spectrum","artist":{"name":"Artist One"},"album":{"title":"A sample album","cover_medium":"https://cdn-images.dzcdn.net/images/cover/abc/250x250.jpg"},"duration":200}]}""")
        val brainz = JSONObject("""{"recordings":[{"id":"d-row","title":"Spectrum","length":200000,"artist-credit":[{"name":"Artist One","joinphrase":" & "},{"name":"Artist Two"}],"releases":[{"id":"76df3287-6cda-33eb-8e9a-044b5e15ffdd","title":"An album","status":"Official","release-group":{"id":"86df3287-6cda-33eb-8e9a-044b5e15ffdd","primary-type":"Album"}}]}]}""")
        val a=titleMetadataRows(deezer,MetadataSource.Deezer)!!.single()
        val b=titleMetadataRows(brainz,MetadataSource.MusicBrainz)!!.single()
        assertEquals("Artist One & Artist Two",b.artist)
        assertEquals("An album",b.album)
        assertEquals(a.durationMs,b.durationMs)
        assertEquals(listOf("coverartarchive.org","cdn-images.dzcdn.net","coverartarchive.org"),
            safeCoverCandidates(listOf(a,b)).map { java.net.URI(it).host })
        assertNull(allowedMetadataUrl("https://dzcdn.net.evil.invalid/song",true))
        assertNull(allowedMetadataUrl("https://user@coverartarchive.org/song",true))
        assertNull(allowedMetadataUrl("http://archive.org/song",true))
    }
}
