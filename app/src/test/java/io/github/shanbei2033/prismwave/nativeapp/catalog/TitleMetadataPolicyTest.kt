package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.util.Collections
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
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

    @Test fun deezerFallbackTermsDropDecorationsAndNeverUseLocalPaths() {
        assertEquals(
            listOf(
                "Song [Live] feat. Guest Artist A sample album",
                "Song [Live] feat. Guest Artist",
                "Song Guest Artist A sample album",
                "Song Guest Artist",
            ),
            metadataSearchTerms("01 - Song [Live] feat. Guest.flac", "Artist", "A sample album"),
        )
        assertTrue(metadataSearchTerms("Song", "Artist", "Album").contains("Song Artist Album"))
        assertTrue(metadataSearchTerms("content://private/song.flac", "Artist").isEmpty())

        val hit = candidate("1", "Song", "Artist", 180_000)
        assertTrue(hasExactMetadataCandidate("01 - Song.flac", "Artist", listOf(hit)))
        assertFalse(hasExactMetadataCandidate("01 - Song.flac", "Other Artist", listOf(hit)))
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

    @Test fun matchesParenthesizedAndChineseBracketedTitlesAndMultiArtistsWithoutMixingLiveIntoStudio() {
        val studioClean = candidate("s1", "晴天", "周杰伦", 269_000, MetadataSource.NetEase)
        val liveVersion = candidate("s2", "晴天 (Live)", "周杰伦", 271_000, MetadataSource.NetEase)
        val remastered = candidate("s3", "Yellow (2011 Remaster)", "Coldplay", 267_000, MetadataSource.Deezer)
        val collab = candidate("s4", "珊瑚海", "周杰伦, 梁心颐", 256_000, MetadataSource.NetEase)

        // Chinese & nested decorative brackets match clean upstream song
        assertEquals(studioClean, bestAutomaticMatch("晴天（电影《不能说的秘密》插曲）", "周杰伦", null, 269_000, listOf(studioClean)))
        assertEquals(studioClean, bestAutomaticMatch("晴天【无损官方版】", "周杰伦", null, 269_000, listOf(studioClean)))
        assertEquals(studioClean, bestAutomaticMatch("晴天 {官方版}", "周杰伦", null, 269_000, listOf(studioClean)))
        assertEquals(studioClean, bestAutomaticMatch("晴天 (feat. 某某)", "周杰伦", null, 269_000, listOf(studioClean)))

        // Clean studio track NEVER picks a Live recording
        assertNull(bestAutomaticMatch("晴天", "周杰伦", null, 269_000, listOf(liveVersion)))
        // Studio track CAN match Remastered studio release
        assertEquals(remastered, bestAutomaticMatch("Yellow", "Coldplay", null, 267_000, listOf(remastered)))
        // Live track prefers Live when present, falls back to clean studio when artist verified & only studio exists
        assertEquals(liveVersion, bestAutomaticMatch("晴天 (Live)", "周杰伦", null, 270_000, listOf(studioClean, liveVersion)))
        assertEquals(studioClean, bestAutomaticMatch("晴天 (Live)", "周杰伦", null, 269_000, listOf(studioClean)))

        // Multi-artist separator variations match
        assertEquals(collab, bestAutomaticMatch("珊瑚海", "周杰伦 / 梁心颐", null, 256_000, listOf(collab)))
        assertEquals(collab, bestAutomaticMatch("珊瑚海 (官方版)", "周杰伦 feat. 梁心颐", null, 256_000, listOf(collab)))

        // Candidate with cover beats identical coverless candidate
        val noCover = TrackMetadataCandidate("m1", "晴天", "周杰伦", "叶惠美", 269_000, MetadataSource.MusicBrainz, null)
        val withCover = TrackMetadataCandidate("n1", "晴天", "周杰伦", "叶惠美", 269_000, MetadataSource.NetEase, "https://p1.music.126.net/abc/cover.jpg")
        assertEquals(withCover, bestAutomaticMatch("晴天", "周杰伦", "叶惠美", 269_000, listOf(noCover, withCover)))
    }

    @Test fun iTunesParsingTraditionalSimplifiedFoldingDashFilenameAndArtistAliasesWork() {
        val itunesJson = JSONObject(
            """{"resultCount":2,"results":[
                {"trackId":1624001324,"trackName":"稻香","artistName":"周杰倫","collectionName":"魔杰座","trackTimeMillis":223453,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music122/v4/1b/63/9e/test/100x100bb.jpg"},
                {"trackId":1122782283,"trackName":"泡沫","artistName":"G.E.M. 鄧紫棋","collectionName":"Xposed - EP","trackTimeMillis":258000,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/v4/ab/cd/100x100bb.jpg"}
            ]}"""
        )
        val rows = requireNotNull(titleMetadataRows(itunesJson, MetadataSource.ITunes))
        assertEquals(2, rows.size)
        val daoxiang = rows[0]
        val paomo = rows[1]
        assertTrue(coverUrls(daoxiang).first().endsWith("/600x600bb.jpg"))
        assertNotNull(allowedMetadataUrl(coverUrls(daoxiang).first(), true))
        assertNotNull(allowedMetadataUrl("https://itunes.apple.com/search?term=test", false))

        // Simplified Chinese local track matches Traditional Chinese iTunes result
        assertEquals(daoxiang, bestAutomaticMatch("稻香", "周杰伦", "魔杰座", 223_000, rows))
        // Untagged filename "Artist - Title" and "Title - Artist" match cleanly
        assertEquals(daoxiang, bestAutomaticMatch("周杰伦 - 稻香", "未知艺术家", null, 223_000, rows))
        assertEquals(daoxiang, bestAutomaticMatch("稻香 - 周杰伦", null, null, 223_000, rows))
        // Mixed Latin + CJK artist alias ("邓紫棋" vs "G.E.M. 鄧紫棋") and parenthesized alias match
        assertEquals(paomo, bestAutomaticMatch("泡沫", "邓紫棋", "Xposed", 258_000, rows))
        assertEquals(daoxiang, bestAutomaticMatch("稻香", "周杰伦 (Jay Chou)", null, 223_000, rows))
    }

    @Test fun multiSourceConsensusAndDashEditionSplitsResolveAviciiLevels() {
        val neAvicii = TrackMetadataCandidate("16345145", "Levels (Radio Edit)", "Avicii", "Levels", 199_906L, MetadataSource.NetEase, "https://p2.music.126.net/abc/1.jpg")
        val itAvicii = TrackMetadataCandidate("1440787347", "Levels (Radio Edit)", "Avicii", "Levels - EP", 199_907L, MetadataSource.ITunes, "https://is1-ssl.mzstatic.com/image/thumb/1/600x600bb.jpg")
        val itFuzion = TrackMetadataCandidate("1800022498", "LEVELS", "FUZION", "LEVELS - Single", 198_455L, MetadataSource.ITunes, "https://is1-ssl.mzstatic.com/image/thumb/2/600x600bb.jpg")
        val itFlavour = TrackMetadataCandidate("6843013654", "Levels", "Flavour", "Levels - Single", 196_519L, MetadataSource.ITunes, "https://is1-ssl.mzstatic.com/image/thumb/3/600x600bb.jpg")

        // Untagged "Levels" at 3:21 (201s) resolves via NetEase + iTunes consensus on Avicii despite single-source rivals.
        val resolved = bestAutomaticMatch("Levels", "未知艺术家", "未知专辑", 201_000L, listOf(itFuzion, itFlavour, neAvicii, itAvicii))
        assertNotNull(resolved)
        assertEquals("Avicii", resolved?.artist)

        // Tight dash and multi-dash edition filenames split cleanly without breaking "Song - Radio Edit".
        assertEquals("Avicii" to "Levels", splitDashArtistTitle("Avicii-Levels"))
        assertEquals("Avicii" to "Levels - Radio Edit", splitDashArtistTitle("Avicii - Levels - Radio Edit"))
        assertNull(splitDashArtistTitle("Levels - Radio Edit"))
        assertNull(splitDashArtistTitle("Levels - Original Version"))
        assertEquals("Avicii", bestAutomaticMatch("Avicii - Levels - Radio Edit", null, null, 201_000L, listOf(itAvicii))?.artist)
        assertEquals("Avicii", bestAutomaticMatch("Avicii-Levels", null, null, 201_000L, listOf(itAvicii))?.artist)
    }

    @Test fun titleMetadataWave1ChinaFastHitSkipsOverseasAndWave2ProtectsWith60sCooldown() = runBlocking {
        var now = 1_000L
        val health = MetadataProviderHealth(cooldownMs = 60_000L, failureThreshold = 2)

        // 1. Wave-1 China-fast hit (iTunes + NetEase + QQ): returns cleanly, never touches GDStudio, Deezer, or MusicBrainz!
        val wave1Seen = Collections.synchronizedSet(mutableSetOf<MetadataLookupChannel>())
        val wave1Result = executeMetadataLookupWaves(
            queryTitle = "晴天",
            queryArtist = "周杰伦",
            queryAlbum = "叶惠美",
            durationMs = 269_000L,
            needCover = true,
            supplementalAudioDbEnabled = false,
            providerHealth = health,
            clockMs = { now },
            isGdStudioRateLimited = { false },
            graceMs = 30L,
        ) { channel, _ ->
            wave1Seen += channel
            when (channel) {
                MetadataLookupChannel.NetEase -> MetadataSourceOutcome(
                    rows = listOf(
                        TrackMetadataCandidate(
                            "186016", "晴天", "周杰伦", "叶惠美", 269_000L,
                            MetadataSource.NetEase, "https://p1.music.126.net/abc/qingtian.jpg",
                        ),
                    ),
                    attempted = true,
                    available = true,
                    status = 200,
                )
                MetadataLookupChannel.ITunes, MetadataLookupChannel.QqMusic ->
                    MetadataSourceOutcome(attempted = true, available = true, failure = OnlineLookupFailure.NO_MATCH, status = 200)
                else -> error("Wave-2 / GDStudio channel $channel must NOT run when Wave-1 hits with cover!")
            }
        }
        assertEquals(OnlineLookupFailure.NONE, wave1Result.failure)
        assertEquals(1, wave1Result.rows.size)
        assertEquals(MetadataSource.NetEase, wave1Result.rows.single().source)
        assertFalse(MetadataLookupChannel.GdStudio in wave1Seen)
        assertFalse(MetadataLookupChannel.Deezer in wave1Seen)
        assertFalse(MetadataLookupChannel.MusicBrainz in wave1Seen)

        // 2. Wave-1 miss + GDStudio rate-limited -> skips GDStudio, tries Deezer + MusicBrainz under tight 1.8s timeout,
        // and after 2 consecutive transient timeouts cools both down for 60s (0ms skip on 3rd track!).
        val wave2Calls = Collections.synchronizedList(mutableListOf<MetadataLookupChannel>())
        suspend fun runMissLookup() = executeMetadataLookupWaves(
            queryTitle = "Rare Track",
            queryArtist = "Rare Artist",
            queryAlbum = null,
            durationMs = 200_000L,
            needCover = true,
            supplementalAudioDbEnabled = false,
            providerHealth = health,
            clockMs = { now },
            isGdStudioRateLimited = { true },
            wave1TimeoutMs = 500L,
            wave2TimeoutMs = 80L,
            graceMs = 0L,
        ) { channel, budgetMs ->
            wave2Calls += channel
            when (channel) {
                MetadataLookupChannel.ITunes, MetadataLookupChannel.NetEase, MetadataLookupChannel.QqMusic ->
                    MetadataSourceOutcome(attempted = true, available = true, failure = OnlineLookupFailure.NO_MATCH, status = 200)
                MetadataLookupChannel.GdStudio -> error("Rate-limited GDStudio must be skipped!")
                MetadataLookupChannel.Deezer, MetadataLookupChannel.MusicBrainz -> {
                    assertTrue(budgetMs <= 80L)
                    delay(250L) // Exceeds tight timeout -> recorded as transient failure
                    MetadataSourceOutcome(attempted = true, retryableFailure = true, failure = OnlineLookupFailure.TRANSIENT)
                }
                MetadataLookupChannel.TheAudioDB -> error("TheAudioDB disabled when supplementalAudioDbEnabled == false")
            }
        }

        // First two tracks time out on Deezer & MusicBrainz -> trips 60s cooldown.
        runMissLookup()
        assertFalse(health.isInCooldown(MetadataLookupChannel.Deezer, now))
        runMissLookup()
        assertTrue(health.isInCooldown(MetadataLookupChannel.Deezer, now))
        assertTrue(health.isInCooldown(MetadataLookupChannel.MusicBrainz, now))

        // Third track within 60s skips Deezer & MusicBrainz in 0ms!
        val beforeThird = wave2Calls.count { it == MetadataLookupChannel.Deezer || it == MetadataLookupChannel.MusicBrainz }
        now += 30_000L
        runMissLookup()
        val afterThird = wave2Calls.count { it == MetadataLookupChannel.Deezer || it == MetadataLookupChannel.MusicBrainz }
        assertEquals(beforeThird, afterThird)

        // After 60s expires, overseas providers are eligible again.
        now += 30_001L
        assertFalse(health.isInCooldown(MetadataLookupChannel.Deezer, now))
        assertFalse(health.isInCooldown(MetadataLookupChannel.MusicBrainz, now))
    }
}
