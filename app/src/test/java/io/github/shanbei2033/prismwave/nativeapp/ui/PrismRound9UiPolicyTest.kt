package io.github.shanbei2033.prismwave.nativeapp.ui

import org.junit.Assert.*
import org.junit.Test

class PrismRound9UiPolicyTest {

    @Test
    fun radioSeekDisplayShowsRealElapsedAndDurationWhileLockingScrub() {
        // Normal playback: seekable & shows progress
        val normal = prismFullPlaySeekDisplay(
            PrismPlaybackClock(
                positionMs = 45_000L,
                durationMs = 210_000L,
                canSeek = true,
                radioActive = false,
            ),
            fallbackDurationMs = 200_000L,
        )
        assertTrue(normal.showsProgress)
        assertTrue(normal.seekable)
        assertEquals(45_000L, normal.elapsedMs)
        assertEquals(210_000L, normal.totalMs)
        assertEquals(45_000f / 210_000f, normal.fraction, 0.001f)

        // Active Radio with real audio duration: shows real elapsed & duration, seek LOCKED
        val livePlaying = prismFullPlaySeekDisplay(
            PrismPlaybackClock(
                positionMs = 92_000L,
                durationMs = 235_000L,
                canSeek = true,
                radioActive = true,
                radioElapsedMs = 91_500L,
                radioDurationMs = 240_000L,
            ),
            fallbackDurationMs = 240_000L,
        )
        assertTrue(livePlaying.showsProgress)
        assertFalse(livePlaying.seekable)
        assertEquals(92_000L, livePlaying.elapsedMs)
        assertEquals(235_000L, livePlaying.totalMs)
        assertEquals(92_000f / 235_000f, livePlaying.fraction, 0.001f)

        // Active Radio while buffering (player duration 0, position 0): matched schedule pair fallback
        val liveBuffering = prismFullPlaySeekDisplay(
            PrismPlaybackClock(
                positionMs = 0L,
                durationMs = 0L,
                canSeek = false,
                buffering = true,
                radioActive = true,
                radioElapsedMs = 64_000L,
                radioDurationMs = 240_000L,
            ),
            fallbackDurationMs = 0L,
        )
        assertTrue(liveBuffering.showsProgress)
        assertFalse(liveBuffering.seekable)
        assertEquals(64_000L, liveBuffering.elapsedMs)
        assertEquals(240_000L, liveBuffering.totalMs)
        assertEquals(64_000f / 240_000f, liveBuffering.fraction, 0.001f)

        // Active Radio with player duration known but positionMs still 0 -> uses radioElapsedMs clamped
        val liveStarting = prismFullPlaySeekDisplay(
            PrismPlaybackClock(
                positionMs = 0L,
                durationMs = 200_000L,
                canSeek = true,
                radioActive = true,
                radioElapsedMs = 215_000L,
                radioDurationMs = 240_000L,
            ),
            fallbackDurationMs = 0L,
        )
        assertTrue(liveStarting.showsProgress)
        assertFalse(liveStarting.seekable)
        assertEquals(200_000L, liveStarting.elapsedMs)
        assertEquals(200_000L, liveStarting.totalMs)
        assertEquals(1f, liveStarting.fraction, 0.001f)

        // Unknown duration -> showsProgress false, seekable false
        val unknown = prismFullPlaySeekDisplay(
            PrismPlaybackClock(positionMs = 10_000L, durationMs = 0L, canSeek = true, radioActive = false),
            fallbackDurationMs = 0L,
        )
        assertFalse(unknown.showsProgress)
        assertFalse(unknown.seekable)
        assertEquals(0f, unknown.fraction, 0.0001f)
    }

    @Test
    fun playbackModeControlIsHiddenDuringRadioAndVisibleOtherwise() {
        assertTrue(prismShowPlaybackModeControl(radioActive = false))
        assertFalse(prismShowPlaybackModeControl(radioActive = true))
    }

    @Test
    fun stripClockForStaticStateIsolatesPlaybackAndRadioTicks() {
        val base = PrismUiState(
            current = PrismTrack(id = "t1", title = "Song", artist = "Artist"),
            playing = true,
            positionMs = 12_000L,
            durationMs = 180_000L,
            canSeek = true,
            radio = PrismRadioState(status = "live", title = "Show", active = true, elapsedMs = 45_000L, durationMs = 200_000L),
        )
        val nextTick = base.copy(
            positionMs = 12_400L,
            radio = base.radio.copy(elapsedMs = 46_000L),
        )
        val staticA = stripClockForStaticState(base)
        val staticB = stripClockForStaticState(nextTick)

        assertEquals(staticA, staticB)
        assertEquals(0L, staticA.positionMs)
        assertEquals(0L, staticA.durationMs)
        assertEquals(0L, staticA.radio.elapsedMs)
        assertEquals(200_000L, staticA.radio.durationMs)
        assertTrue(staticA.radio.active)

        val clockA = PrismPlaybackClock.from(base)
        val clockB = PrismPlaybackClock.from(nextTick)
        assertNotEquals(clockA, clockB)
        assertEquals(12_400L, clockB.positionMs)
        assertEquals(46_000L, clockB.radioElapsedMs)
    }

    @Test
    fun lyricsSettingsSourcesFallbackSummaryAndEqSummaryMatchRound9Parity() {
        // Explicit lyricSources from state take precedence and filter out unavailable ones
        val explicit = PrismUiState(
            lyricSources = listOf(
                PrismLyricSourceUi(PrismLyricSourceIds.AMLL, "AMLL", "TTML", enabled = true, available = true),
                PrismLyricSourceUi(PrismLyricSourceIds.NETEASE, "NetEase", "YRC/LRC", enabled = false, available = true),
                PrismLyricSourceUi(PrismLyricSourceIds.UNISON, "Unison", "Private", enabled = true, available = false),
            ),
        )
        val resolved = prismEffectiveLyricSources(explicit, chinese = true)
        assertEquals(2, resolved.size)
        assertEquals("已启用 1/2 个来源 · 30 sp", prismLyricsSettingsSummarySubtitle(explicit, 30, chinese = true))
        assertEquals("1/2 sources active · 30 sp", prismLyricsSettingsSummarySubtitle(explicit, 30, chinese = false))

        // Fallback list uses honest Tier-1 public LRC labels for QQ & Kugou (never claiming encrypted QRC/KRC)
        val fallbackZh = prismEffectiveLyricSources(PrismUiState(), chinese = true)
        assertTrue(fallbackZh.any { it.id == PrismLyricSourceIds.LUNABEAT })
        assertTrue(fallbackZh.any { it.id == PrismLyricSourceIds.ZENNMN })
        val qq = fallbackZh.first { it.id == PrismLyricSourceIds.QQ }
        val kugou = fallbackZh.first { it.id == PrismLyricSourceIds.KUGOU }
        assertTrue(qq.name.contains("LRC"))
        assertFalse(qq.name.contains("QRC"))
        assertTrue(kugou.name.contains("LRC"))
        assertFalse(kugou.name.contains("KRC"))

        // Equalizer disabled summary reflects "10段EQ" naming
        val eqOffZh = prismEqualizerSummarySubtitle(EqualizerState(enabled = false), chinese = true)
        val eqOffEn = prismEqualizerSummarySubtitle(EqualizerState(enabled = false), chinese = false)
        assertTrue(eqOffZh.contains("10段EQ"))
        assertTrue(eqOffEn.contains("10-band EQ"))
    }
}
