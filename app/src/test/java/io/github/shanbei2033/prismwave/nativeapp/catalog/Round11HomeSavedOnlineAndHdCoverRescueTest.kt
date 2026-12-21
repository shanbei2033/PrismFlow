package io.github.shanbei2033.prismwave.nativeapp.catalog

import io.github.shanbei2033.prismwave.nativeapp.SavedOnlineTracksCodec
import io.github.shanbei2033.prismwave.nativeapp.SavedOnlineTracksStore
import io.github.shanbei2033.prismwave.nativeapp.hits.HitsProgram
import io.github.shanbei2033.prismwave.nativeapp.hits.HitsSchedule
import io.github.shanbei2033.prismwave.nativeapp.hits.HitsWindow
import io.github.shanbei2033.prismwave.nativeapp.playback.upcomingPrograms
import java.io.File
import java.nio.file.Files
import java.time.Instant
import java.time.LocalDate
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class Round11HomeSavedOnlineAndHdCoverRescueTest {
    private fun onlineSong(
        id: String,
        title: String = "Title $id",
        artist: String = "Artist $id",
        album: String = "Album $id",
        provider: String = "netease",
    ) = CatalogTrack(
        id = id,
        title = title,
        artist = artist,
        album = album,
        durationMs = 210_000L,
        artworkUri = "https://api.deezer.com/album/$id/image",
        playbackUri = null,
        provider = provider,
        providerTrackId = id,
    )

    private fun localSong(id: String, artist: String, favorite: Boolean = false) = CatalogTrack(
        id = "saf:$id",
        title = "Local $id",
        artist = artist,
        album = "Local Album $id",
        durationMs = 200_000L,
        playbackUri = "content://fixture/$id",
    ) to favorite

    @Test fun mixHomeRecommendationsRotatesFullBatchAcrossFourRefreshesDespiteDistinctTasteScores() {
        // Seed 6 distinct artists with different taste scores so floorDiv(score, 5) produces 6 separate buckets.
        val localPairs = buildList {
            for (tier in 1..6) {
                repeat(tier) { copy ->
                    add(localSong("l-$tier-$copy", artist = "FavArtist$tier", favorite = copy == 0))
                }
            }
        }
        val library = CatalogSnapshot(
            tracks = localPairs.map { it.first },
            favoriteIds = localPairs.filter { it.second }.map { it.first.id }.toSet(),
        )
        val matchedDiscovery = (1..8).map { i ->
            val tier = ((i - 1) % 6) + 1
            onlineSong("match-$i", title = "Matched $i", artist = "FavArtist$tier")
        }
        val freshDiscovery = (1..30).map { i ->
            onlineSong("fresh-$i", title = "Fresh $i", artist = "NewArtist$i")
        }
        val feed = PublicHomeFeed(
            editionDate = "2026-12-21",
            trending = PublicHomeSection("today", "Trending", "", listOf(onlineSong("chart-1"))),
            channels = listOf(PublicHomeSection("ch", "Ch", "", matchedDiscovery + freshDiscovery)),
            explore = emptyList(),
            albums = emptyList(),
        )

        val rollingHistory = ArrayDeque<Set<String>>()
        val allSeen = LinkedHashSet<String>()
        for (batch in 0..3) {
            val previous = rollingHistory.flatten().toSet()
            val mix = mixHomeRecommendations(
                feed = feed,
                library = library,
                history = emptyList(),
                online = true,
                batch = batch,
                previous = previous,
                limit = 7,
            )
            assertEquals("Batch $batch must return 7 tracks", 7, mix.tracks.size)
            val ids = mix.tracks.map(CatalogTrack::id).toSet()
            if (batch == 0) {
                // Batch 0 keeps crisp taste personalization (matched discovery rises first).
                assertTrue(mix.tracks.first().id.startsWith("match-"))
            } else {
                // Every refresh batch must be 100% unseen relative to rolling previous batches.
                assertTrue("Batch $batch repeated tracks from previous batches: ${ids intersect previous}",
                    (ids intersect previous).isEmpty())
            }
            allSeen.addAll(ids)
            rollingHistory.addLast(ids)
            while (rollingHistory.size > 3) rollingHistory.removeFirst()
        }
        assertEquals("4 batches of 7 must yield 28 unique recommendations", 28, allSeen.size)
    }

    @Test fun mixHomeRecommendationsSmallPoolPrioritizesUnseenTracksOnRefresh() {
        val pool = (1..9).map { i -> onlineSong("s$i", title = "Song $i", artist = "Singer $i") }
        val feed = PublicHomeFeed("2026-12-21", null, listOf(PublicHomeSection("ch", "Ch", "", pool)), emptyList(), emptyList())
        val first = mixHomeRecommendations(feed, CatalogSnapshot(), emptyList(), online = true, batch = 0, limit = 7)
        val firstIds = first.tracks.map(CatalogTrack::id).toSet()
        assertEquals(7, firstIds.size)
        val unseenIds = pool.map(CatalogTrack::id).toSet() - firstIds
        assertEquals(2, unseenIds.size)

        val second = mixHomeRecommendations(feed, CatalogSnapshot(), emptyList(), online = true, batch = 1, previous = firstIds, limit = 7)
        assertEquals(7, second.tracks.size)
        assertEquals("Both unseen tracks must appear first on refresh", unseenIds, second.tracks.take(2).map(CatalogTrack::id).toSet())
    }

    @Test fun savedOnlineTracksStoreSanitizesDeduplicatesPersistsAndProtectsCorruptFiles() {
        val tempDir = Files.createTempDirectory("saved-online-test").toFile()
        try {
            val file = File(tempDir, "saved-online-tracks-v1.json")
            val store = SavedOnlineTracksStore(file)
            store.loadFromDisk()
            assertFalse(store.loadFailed)
            assertTrue(store.tracks.isEmpty())

            // Rejects local SAF, local:, hits:, and invalid provider rows.
            assertFalse(store.add(CatalogTrack("saf:1", "Local", "A", "B", 1000, playbackUri = "content://doc/1")))
            assertFalse(store.add(CatalogTrack("hits:9", "Radio", "A", "B", 1000)))
            assertFalse(store.add(CatalogTrack("bad:1", "Bad", "A", "B", 1000, provider = null, providerTrackId = "123")))

            // Saves online track, strips signed audio CDN URL & upgrades artwork URL to HD.
            val netease = CatalogTrack(
                id = "editorial:1731",
                title = "晴天",
                artist = "周杰伦",
                album = "叶惠美",
                durationMs = 269_000L,
                artworkUri = "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/bb/cc/100x100bb.jpg",
                playbackUri = "https://m8.music.126.net/signed.mp3?token=expiring",
                provider = "netease",
                providerTrackId = "1731",
            )
            assertTrue(store.add(netease))
            assertEquals(1, store.tracks.size)
            assertNull("Signed CDN playbackUri must never be persisted", store.tracks.first().playbackUri)
            assertEquals(
                "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/bb/cc/1200x1200bb.jpg",
                store.tracks.first().artworkUri,
            )

            // Dedupes by PlaylistProviderIdentity even when coming from a different track ID (search vs editorial).
            val searchAlias = netease.copy(id = "netease:1731", album = "叶惠美 (HD)")
            assertEquals("editorial:1731", store.findMatchingId(searchAlias))
            assertTrue(store.add(searchAlias))
            assertEquals(1, store.tracks.size)
            assertEquals("editorial:1731", store.tracks.first().id)
            assertEquals("叶惠美 (HD)", store.tracks.first().album)

            // Durable Audius public stream URL is preserved; signed query artwork is rejected.
            val audius = CatalogTrack(
                id = "audius:abc123",
                title = "Indie Beat",
                artist = "Creator",
                album = "EP",
                durationMs = 180_000L,
                artworkUri = "https://cdn.example.com/art.jpg?token=secret",
                playbackUri = "https://api.audius.co/v1/tracks/abc123/stream",
                provider = "audius",
                providerTrackId = "abc123",
            )
            assertTrue(store.add(audius))
            assertEquals(2, store.tracks.size)
            assertNull(store.find("audius:abc123")?.artworkUri)
            assertEquals("https://api.audius.co/v1/tracks/abc123/stream", store.find("audius:abc123")?.playbackUri)

            // Favorite & artwork upgrade persist across cold reload; auth_key query rejected.
            assertFalse(store.updateArtwork("audius:abc123", "https://p1.music.126.net/a/b.jpg?auth_key=secret&param=130y130"))
            assertTrue(store.setFavorite("editorial:1731", true))
            assertTrue(store.updateArtwork("audius:abc123", "https://y.gtimg.cn/music/photo_new/T002R300x300M000001abc.jpg"))
            store.flushForTests()

            // Cold-start add() BEFORE explicit loadFromDisk() must auto-load and NEVER wipe existing disk tracks!
            val coldStartStore = SavedOnlineTracksStore(file)
            val thirdTrack = CatalogTrack(
                id = "qq:003xyz",
                title = "七里香",
                artist = "周杰伦",
                album = "七里香",
                durationMs = 299_000L,
                provider = "qq",
                providerTrackId = "003xyz",
            )
            assertTrue(coldStartStore.add(thirdTrack))
            assertEquals("Cold-start add must preserve both existing disk tracks + new track", 3, coldStartStore.tracks.size)
            assertEquals(setOf("editorial:1731", "audius:abc123", "qq:003xyz"), coldStartStore.trackIds)
            assertTrue(coldStartStore.remove("qq:003xyz"))
            coldStartStore.flushForTests()

            val reloaded = SavedOnlineTracksStore(file)
            reloaded.loadFromDisk()
            assertFalse(reloaded.loadFailed)
            assertEquals(2, reloaded.tracks.size)
            assertEquals(setOf("editorial:1731"), reloaded.favoriteIds)
            assertEquals(
                "https://y.gtimg.cn/music/photo_new/T002R800x800M000001abc.jpg",
                reloaded.find("audius:abc123")?.artworkUri,
            )

            // Removal persists cleanly.
            assertTrue(reloaded.remove("editorial:1731"))
            reloaded.flushForTests()
            val afterRemove = SavedOnlineTracksStore(file)
            afterRemove.loadFromDisk()
            assertEquals(listOf("audius:abc123"), afterRemove.tracks.map(CatalogTrack::id))

            // Corrupt file triggers loadFailed and refuses destructive overwrites.
            file.writeText("{corrupt-json", Charsets.UTF_8)
            val corruptStore = SavedOnlineTracksStore(file)
            corruptStore.loadFromDisk()
            assertTrue(corruptStore.loadFailed)
            assertFalse(corruptStore.add(netease))
            assertEquals("{corrupt-json", file.readText(Charsets.UTF_8))
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test fun highResCoverRescueRanksChinaFastSourcesRejectsOverseasCoalescesAndGuardsTimeouts() = runBlocking {
        OnlineCoverFallback.clearHighResCache()

        // Host classification & placeholder rejection.
        assertTrue(isOverseasCoverUrl("https://api.deezer.com/album/12345/image"))
        assertTrue(isOverseasCoverUrl("https://e-cdns-images.dzcdn.net/images/cover/abc/500x500.jpg"))
        assertFalse(isOverseasCoverUrl("https://is1-ssl.mzstatic.com/image/thumb/Music/v4/a/b/c/1200x1200bb.jpg"))
        assertFalse(isChinaFastHdCoverUrl("https://api.deezer.com/album/12345/image?size=xl"))
        assertFalse(isChinaFastHdCoverUrl("https://p1.music.126.net/abc/109951165647004069.jpg"))
        assertFalse(isChinaFastHdCoverUrl("https://y.gtimg.cn/music/photo_new/T002R800x800M000.jpg"))
        assertTrue(isChinaFastHdCoverUrl("https://is1-ssl.mzstatic.com/image/thumb/Music/v4/a/b/c/1200x1200bb.jpg"))
        assertTrue(isChinaFastHdCoverUrl("https://p2.music.126.net/xyz/109951169999999999.jpg"))
        assertTrue(isChinaFastHdCoverUrl("https://y.gtimg.cn/music/photo_new/T002R800x800M000001abc.jpg"))

        // QQ matcher enforces studio vs Live version-tag guard and rejects cover noise.
        val qqHint = PublicArtworkHint("晴天", "周杰伦", "叶惠美", 269_000L)
        val qqRows = listOf(
            CatalogTrack("qq:live", "晴天 (Live)", "周杰伦", "演唱会", 269_000L,
                artworkUri = "https://y.gtimg.cn/music/photo_new/T002R800x800M000live123.jpg", provider = "qq"),
            CatalogTrack("qq:studio", "晴天", "周杰伦", "叶惠美", 269_000L,
                artworkUri = "https://y.gtimg.cn/music/photo_new/T002R300x300M000studio99.jpg", provider = "qq"),
        )
        assertEquals(
            "https://y.gtimg.cn/music/photo_new/T002R800x800M000studio99.jpg",
            matchingQqArtwork(qqHint, qqRows),
        )

        // Grace window: QQ arrives immediately, Apple 1200x1200bb arrives 60ms later -> Apple wins!
        // Plus 4 concurrent callers coalesce into exactly 1 race execution.
        val gate = CompletableDeferred<Unit>()
        val raceExecutions = AtomicInteger(0)
        val track = onlineSong("trends-1", title = "Blinding Lights", artist = "The Weeknd")
        val resolvedList = coroutineScope {
            val jobs = List(4) {
                async(Dispatchers.Default) {
                    OnlineCoverFallback.resolveHighResCover(
                        track = track,
                        budgetMs = 2_000L,
                        itunesLookup = {
                            raceExecutions.incrementAndGet()
                            gate.await()
                            delay(60)
                            "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/11/22/33/100x100bb.jpg"
                        },
                        netEaseLookup = {
                            gate.await()
                            "https://api.deezer.com/album/999/image" // Overseas URL must be rejected!
                        },
                        qqLookup = {
                            gate.await()
                            "https://y.gtimg.cn/music/photo_new/T002R800x800M000abc123.jpg"
                        },
                    )
                }
            }
            delay(40)
            gate.complete(Unit)
            jobs.map { it.await() }
        }
        assertEquals(1, raceExecutions.get())
        assertTrue(resolvedList.all {
            it == "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/11/22/33/1200x1200bb.jpg"
        })

        // Timeout does NOT poison negative cache: subsequent fast call succeeds.
        val timeoutTrack = onlineSong("trends-2", title = "Slow Track", artist = "Artist Two")
        val timedOut = OnlineCoverFallback.resolveHighResCover(
            track = timeoutTrack,
            budgetMs = 250L,
            itunesLookup = { delay(1_000); null },
            netEaseLookup = { delay(1_000); null },
            qqLookup = { delay(1_000); null },
        )
        assertNull(timedOut)
        val recovered = OnlineCoverFallback.resolveHighResCover(
            track = timeoutTrack,
            budgetMs = 1_000L,
            itunesLookup = { null },
            netEaseLookup = { "https://p1.music.126.net/hash/999999.jpg?param=200y200" },
            qqLookup = { null },
        )
        assertEquals("https://p1.music.126.net/hash/999999.jpg", recovered)

        // Studio vs Live edition keys must NOT collide in hdUrlCache!
        val studioCover = OnlineCoverFallback.resolveHighResCover(
            title = "晴天",
            artist = "周杰伦",
            budgetMs = 1_000L,
            itunesLookup = { "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/1/1/1/1200x1200bb.jpg" },
            netEaseLookup = { null },
            qqLookup = { null },
        )
        val liveCover = OnlineCoverFallback.resolveHighResCover(
            title = "晴天 (Live)",
            artist = "周杰伦",
            budgetMs = 1_000L,
            itunesLookup = { "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/2/2/2/1200x1200bb.jpg" },
            netEaseLookup = { null },
            qqLookup = { null },
        )
        assertEquals("https://is1-ssl.mzstatic.com/image/thumb/Music/v4/1/1/1/1200x1200bb.jpg", studioCover)
        assertEquals("https://is1-ssl.mzstatic.com/image/thumb/Music/v4/2/2/2/1200x1200bb.jpg", liveCover)

        // Fast transport IOExceptions across all 3 providers must NOT poison hdNegativeCache!
        val ioFailTrack = onlineSong("trends-3", title = "Transient Error Song", artist = "Artist Three")
        val failedFast = OnlineCoverFallback.resolveHighResCover(
            track = ioFailTrack,
            budgetMs = 1_000L,
            itunesLookup = { throw java.io.IOException("connection reset") },
            netEaseLookup = { throw java.io.IOException("503") },
            qqLookup = { throw java.io.IOException("dns failure") },
        )
        assertNull(failedFast)
        val recoveredAfterIo = OnlineCoverFallback.resolveHighResCover(
            track = ioFailTrack,
            budgetMs = 1_000L,
            itunesLookup = { null },
            netEaseLookup = { null },
            qqLookup = { "https://y.gtimg.cn/music/photo_new/T002R800x800M000recover1.jpg" },
        )
        assertEquals("https://y.gtimg.cn/music/photo_new/T002R800x800M000recover1.jpg", recoveredAfterIo)

        OnlineCoverFallback.clearHighResCache()
    }

    @Test fun radioUpcomingProgramsFiltersPastAndCurrentSortsAndCapsAt24() {
        val base = Instant.parse("2026-12-21T10:00:00Z")
        val past = HitsProgram(
            "p-past", "Past", "A", "", "netease", "https://example.test/p.mp3", null,
            HitsWindow(base.minusSeconds(300), base.minusSeconds(60)), 240_000L,
        )
        val current = HitsProgram(
            "p-now", "Current", "B", "", "netease", "https://example.test/n.mp3", null,
            HitsWindow(base.minusSeconds(60), base.plusSeconds(120)), 180_000L,
        )
        val future = (1..30).map { i ->
            HitsProgram(
                "p-$i", "Future $i", "Artist $i", "", "netease", "https://example.test/$i.mp3", null,
                HitsWindow(base.plusSeconds(i * 180L), base.plusSeconds((i + 1) * 180L)), 180_000L,
            )
        }
        val schedule = HitsSchedule(LocalDate.of(2026, 12, 21), future.reversed() + listOf(past, current))
        val upcoming = schedule.upcomingPrograms(now = base, current = current, limit = 24)
        assertEquals(24, upcoming.size)
        assertEquals((1..24).map { "p-$it" }, upcoming.map(HitsProgram::id))
    }
}
