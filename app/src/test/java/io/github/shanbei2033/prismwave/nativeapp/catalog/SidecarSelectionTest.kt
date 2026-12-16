package io.github.shanbei2033.prismwave.nativeapp.catalog
import org.junit.Assert.*
import org.junit.Test

class SidecarSelectionTest {
    private val audio = SidecarChild("audio", "Track.MP3")

    @Test fun exactBasenameIsCaseInsensitiveAndNeverUsesPrefixMatch() {
        assertEquals("good", selectLrcChild("audio", listOf(audio,
            SidecarChild("bad", "Track remix.lrc"), SidecarChild("good", "track.LRC"))))
    }
    @Test fun namedFolderAndMissingAudioAreNotEligible() {
        assertNull(selectLrcChild("audio", listOf(audio, SidecarChild("folder", "Track.lrc", directory = true))))
        assertNull(selectLrcChild("audio", listOf(SidecarChild("other", "Track.lrc"))))
    }
    @Test fun exactCaseWinsOtherwiseAmbiguityDoesNotChooseArbitrarily() {
        val lower = SidecarChild("a", "track.lrc")
        val upper = SidecarChild("b", "TRACK.LRC")
        assertNull(selectLrcChild("audio", listOf(audio, lower, upper)))
        assertEquals("exact", selectLrcChild("audio", listOf(audio, lower, upper, SidecarChild("exact", "Track.lrc"))))
    }
}
