package io.github.shanbei2033.prismwave.nativeapp.ui

import org.junit.Assert.*
import org.junit.Test

class PrismEqualizerUiTest {

    @Test
    fun builtInFrequenciesAndPresetsMatchWindowsPrismWave() {
        assertEquals(
            listOf(31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000),
            EqualizerDefaults.FREQUENCIES_HZ,
        )
        assertEquals(6, EqualizerDefaults.BUILT_IN_PRESETS.size)
        val byName = EqualizerDefaults.BUILT_IN_PRESETS.associateBy { it.name }
        assertEquals(listOf(0, 0, 0, 0, 0, 0, 0, 0, 0, 0), byName["平直"]?.gains)
        assertEquals(listOf(6, 5, 3, 1, 0, 0, 0, 0, 0, 0), byName["低音增强"]?.gains)
        assertEquals(listOf(-3, -2, -1, 0, 2, 3, 4, 2, 0, -1), byName["清晰人声"]?.gains)
        assertEquals(listOf(-1, 1, 2, 2, 1, 0, 2, 3, 2, 1), byName["流行"]?.gains)
        assertEquals(listOf(4, 3, 2, 0, -2, -1, 1, 3, 4, 3), byName["摇滚"]?.gains)
        assertEquals(listOf(3, 2, 1, 0, -1, -1, 0, 1, 2, 3), byName["古典"]?.gains)
    }

    @Test
    fun shareCodeMatchesDesktopFormatAndRoundTrips() {
        val gains = listOf(4, 3, 2, 0, -2, -1, 1, 3, 4, 3)
        val code = EqualizerDefaults.encodeShareCode("摇滚", gains)
        assertEquals("""PW-EQ1:{"Name":"摇滚","Gains":[4,3,2,0,-2,-1,1,3,4,3]}""", code)

        val parsed = EqualizerDefaults.parseShareCode("  $code  ")
        assertNotNull(parsed)
        assertEquals("摇滚", parsed!!.name)
        assertEquals(gains, parsed.gains)
        assertFalse(parsed.builtIn)

        // Camel-case keys also accepted
        val camel = EqualizerDefaults.parseShareCode("""PW-EQ1:{"name":"Warm","gains":[3,2,1,0,0,0,-1,-1,0,1]}""")
        assertNotNull(camel)
        assertEquals("Warm", camel!!.name)
        assertEquals(listOf(3, 2, 1, 0, 0, 0, -1, -1, 0, 1), camel.gains)

        // Escaped quotes & backslashes in preset name
        val tricky = EqualizerDefaults.encodeShareCode("""Studio "A"\1""", gains)
        val parsedTricky = EqualizerDefaults.parseShareCode(tricky)
        assertEquals("""Studio "A"\1""", parsedTricky?.name)
    }

    @Test
    fun shareCodeRejectsInvalidMalformedAndNullPayloads() {
        assertNull(EqualizerDefaults.parseShareCode(null))
        assertNull(EqualizerDefaults.parseShareCode(""))
        assertNull(EqualizerDefaults.parseShareCode("""{"Name":"x","Gains":[0,0,0,0,0,0,0,0,0,0]}"""))
        // Out of [-12..12] range
        assertNull(EqualizerDefaults.parseShareCode("""PW-EQ1:{"Name":"Loud","Gains":[13,0,0,0,0,0,0,0,0,0]}"""))
        assertNull(EqualizerDefaults.parseShareCode("""PW-EQ1:{"Name":"Quiet","Gains":[0,0,0,0,0,0,0,0,0,-13]}"""))
        // Wrong band count
        assertNull(EqualizerDefaults.parseShareCode("""PW-EQ1:{"Name":"Short","Gains":[0,0,0,0,0]}"""))
        // Fractional float rejected
        assertNull(EqualizerDefaults.parseShareCode("""PW-EQ1:{"Name":"Frac","Gains":[1.5,0,0,0,0,0,0,0,0,0]}"""))
        // JSON null name rejected (guards AOSP optString "null" trap)
        assertNull(EqualizerDefaults.parseShareCode("""PW-EQ1:{"Name":null,"Gains":[0,0,0,0,0,0,0,0,0,0]}"""))
        // Blank / untrimmed / overlong / control-char names rejected
        assertNull(EqualizerDefaults.parseShareCode("""PW-EQ1:{"Name":"  bad ","Gains":[0,0,0,0,0,0,0,0,0,0]}"""))
        assertNull(EqualizerDefaults.parseShareCode("""PW-EQ1:{"Name":"${"a".repeat(25)}","Gains":[0,0,0,0,0,0,0,0,0,0]}"""))
        assertNull(EqualizerDefaults.parseShareCode("PW-EQ1:" + " ".repeat(520)))
    }

    @Test
    fun headroomLabelsMatchingAndSliderMathAreExact() {
        assertEquals(0, prismEqualizerHeadroomDb(listOf(-4, -2, 0, -1, -3, 0, 0, 0, 0, 0)))
        assertEquals(6, prismEqualizerHeadroomDb(listOf(6, 5, 3, 1, 0, 0, 0, 0, 0, 0)))
        assertEquals("31", prismEqualizerFrequencyLabel(31))
        assertEquals("1k", prismEqualizerFrequencyLabel(1000))
        assertEquals("16k", prismEqualizerFrequencyLabel(16000))
        assertEquals("+6", prismEqualizerFormatGain(6))
        assertEquals("0", prismEqualizerFormatGain(0))
        assertEquals("-3", prismEqualizerFormatGain(-3))

        assertEquals(12, prismEqualizerSliderValueForY(0f, 240f))
        assertEquals(0, prismEqualizerSliderValueForY(120f, 240f))
        assertEquals(-12, prismEqualizerSliderValueForY(240f, 240f))
        assertEquals(0, prismEqualizerBandIndexForX(0f, 900f))
        assertEquals(5, prismEqualizerBandIndexForX(500f, 900f))
        assertEquals(9, prismEqualizerBandIndexForX(900f, 900f))

        val custom = listOf(EqualizerPresetUi("深夜", listOf(2, 1, 0, 0, 0, 0, 0, -1, -2, -2)))
        val rockGains = listOf(4, 3, 2, 0, -2, -1, 1, 3, 4, 3)
        assertEquals("摇滚", prismEqualizerMatchingPreset(rockGains, EqualizerDefaults.BUILT_IN_PRESETS, custom)?.name)
        assertEquals("深夜", prismEqualizerMatchingPreset(custom.first().gains, EqualizerDefaults.BUILT_IN_PRESETS, custom)?.name)
        assertNull(prismEqualizerMatchingPreset(listOf(1, 0, 0, 0, 0, 0, 0, 0, 0, 0), EqualizerDefaults.BUILT_IN_PRESETS, custom))

        assertEquals("Rock", prismEqualizerPresetLabel("摇滚", chinese = false))
        assertEquals("摇滚", prismEqualizerPresetLabel("摇滚", chinese = true))

        val disabledSummary = prismEqualizerSummarySubtitle(EqualizerState(enabled = false), chinese = true)
        assertTrue(disabledSummary.contains("已关闭"))
        val activeSummary = prismEqualizerSummarySubtitle(EqualizerState(enabled = true, gains = rockGains), chinese = true)
        assertTrue(activeSummary.contains("摇滚"))
        assertTrue(activeSummary.contains("-4 dB"))
    }
}
