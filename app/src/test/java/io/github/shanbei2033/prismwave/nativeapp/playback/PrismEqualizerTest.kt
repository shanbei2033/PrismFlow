package io.github.shanbei2033.prismwave.nativeapp.playback

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.sin
import kotlin.math.sqrt
import org.junit.Assert.*
import org.junit.Test

class PrismEqualizerTest {

    @Test fun frequenciesAndBuiltInPresetsMatchWindowsPrismWave() {
        assertEquals(
            listOf(31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000),
            EqualizerPreset.Frequencies,
        )
        assertEquals(6, EqualizerPreset.BuiltIns.size)
        assertEquals(listOf("平直", "低音增强", "清晰人声", "流行", "摇滚", "古典"), EqualizerPreset.BuiltIns.map { it.name })
        assertEquals(listOf(6, 5, 3, 1, 0, 0, 0, 0, 0, 0), EqualizerPreset.BuiltIns[1].gains)
        assertEquals(-6, EqualizerPreset.headroomDb(true, EqualizerPreset.BuiltIns[1].gains))
        assertEquals(0, EqualizerPreset.headroomDb(false, EqualizerPreset.BuiltIns[1].gains))
    }

    @Test fun shareCodeInteropWithDesktopPwEq1Format() {
        val custom = EqualizerPreset("深夜人声", listOf(-2, -1, 0, 1, 3, 4, 3, 1, 0, -1))
        val encoded = custom.share()
        assertTrue(encoded.startsWith("PW-EQ1:"))
        assertTrue(encoded.contains("\"Name\":\"深夜人声\""))
        assertTrue(encoded.contains("\"Gains\":[-2,-1,0,1,3,4,3,1,0,-1]"))

        val decoded = EqualizerPreset.parse(encoded)
        assertEquals(custom, decoded)

        // Also accepts camelCase keys
        val camel = EqualizerPreset.parse("""PW-EQ1:{"name":"Warm","gains":[3,2,1,0,0,0,-1,-1,-2,-2]}""")
        assertNotNull(camel)
        assertEquals("Warm", camel!!.name)

        // Rejects invalid codes
        assertNull(EqualizerPreset.parse("INVALID:{}"))
        assertNull(EqualizerPreset.parse("""PW-EQ1:{"Name":"Bad","Gains":[13,0,0,0,0,0,0,0,0,0]}"""))
        assertNull(EqualizerPreset.parse("""PW-EQ1:{"Name":"Short","Gains":[0,0,0]}"""))
        assertNull(EqualizerPreset.parse("""PW-EQ1:{"Name":"Float","Gains":[1.5,0,0,0,0,0,0,0,0,0]}"""))
        assertNull(EqualizerPreset.parse("""PW-EQ1:{"Name":"  padded  ","Gains":[0,0,0,0,0,0,0,0,0,0]}"""))
    }

    @Test fun storePersistsAtomicallyRejectsDuplicatesAndSyncsBridge() {
        val temp = File.createTempFile("prism-eq-test", ".json")
        temp.delete()
        try {
            var syncedEnabled = false
            var syncedGains: List<Int> = emptyList()
            val store = PrismEqualizerStore(temp) { e, g -> syncedEnabled = e; syncedGains = g }

            store.setEnabled(true)
            store.setGains(listOf(4, 3, 2, 0, -2, -1, 1, 3, 4, 3))
            assertTrue(syncedEnabled)
            assertEquals(listOf(4, 3, 2, 0, -2, -1, 1, 3, 4, 3), syncedGains)

            val custom = EqualizerPreset("My Studio", listOf(2, 1, 0, 0, 1, 2, 1, 0, -1, -2))
            store.savePreset(custom)
            assertEquals(1, store.config.value.saved.size)

            // Rejects case-insensitive duplicate against built-ins and custom presets
            assertTrue(runCatching { store.savePreset(custom.copy(name = "my studio")) }.isFailure)
            assertTrue(runCatching { store.savePreset(EqualizerPreset("摇滚", EqualizerPreset.FlatGains)) }.isFailure)

            // Reload from disk verifies atomic persistence
            val reloaded = PrismEqualizerStore(temp) { _, _ -> }
            assertTrue(reloaded.config.value.enabled)
            assertEquals(custom.gains, reloaded.config.value.gains)
            assertEquals(listOf(custom), reloaded.config.value.saved)

            // Import share code saves and enables
            val shareCode = EqualizerPreset("EDM", listOf(8, 6, 3, 0, -1, 0, 2, 4, 5, 4)).share()
            val (imported, cfg) = reloaded.importPresetCode(shareCode)
            assertEquals("EDM", imported.name)
            assertEquals(2, cfg.saved.size)

            reloaded.deletePreset("My Studio")
            assertEquals(listOf("EDM"), reloaded.config.value.saved.map { it.name })
        } finally {
            temp.delete()
        }
    }

    @Test fun biquadDspAppliesFrequencyShapingWithHeadroomAndZeroClipping() {
        val sampleRate = 48_000
        val frames = 4_800 // 100ms
        val bank = EqualizerBiquadBank(sampleRate, channelCount = 2)

        fun sineRms(freqHz: Double): Double {
            bank.resetState()
            val buf = FloatArray(frames * 2)
            for (i in 0 until frames) {
                val sample = (0.5 * sin(2.0 * PI * freqHz * i / sampleRate)).toFloat()
                buf[i * 2] = sample
                buf[i * 2 + 1] = sample
            }
            bank.processInterleavedFloats(buf, frames)
            // Measure steady-state second half of buffer
            var sumSq = 0.0
            var peak = 0.0
            var count = 0
            for (i in (frames / 2) until frames) {
                val v = buf[i * 2].toDouble()
                assertFalse("DSP output must be finite", v.isNaN() || v.isInfinite())
                peak = maxOf(peak, abs(v))
                sumSq += v * v
                count++
            }
            assertTrue("Headroom must prevent clipping (peak=$peak)", peak <= 1.0)
            return sqrt(sumSq / count)
        }

        // Disabled -> exact passthrough (~0.5 / sqrt(2) = 0.35355)
        bank.updateParameters(false, IntArray(10) { 12 })
        val flatRms1k = sineRms(1000.0)
        assertEquals(0.5 / sqrt(2.0), flatRms1k, 0.005)

        // +12 dB boost at 1 kHz (band 5) with -12 dB headroom:
        // 1 kHz stays near input RMS (~0 dB net), 63 Hz drops by ~12 dB (~0.25x)!
        val boost1k = IntArray(10).apply { this[5] = 12 }
        bank.updateParameters(true, boost1k)
        val boosted1kRms = sineRms(1000.0)
        val attenuated63Rms = sineRms(63.0)
        assertEquals(flatRms1k, boosted1kRms, 0.03)
        assertTrue("Expected >= 10 dB separation between boosted 1kHz and unboosted 63Hz", boosted1kRms / attenuated63Rms > 3.2)

        // -12 dB cut at 1 kHz (no boost -> 0 dB headroom): 1 kHz drops by ~12 dB, 63 Hz stays flat!
        val cut1k = IntArray(10).apply { this[5] = -12 }
        bank.updateParameters(true, cut1k)
        val cut1kRms = sineRms(1000.0)
        val unaffected63Rms = sineRms(63.0)
        assertEquals(flatRms1k, unaffected63Rms, 0.02)
        assertTrue("Expected >= 10 dB attenuation at 1kHz cut", unaffected63Rms / cut1kRms > 3.2)

        // Nyquist guard at 22.05 kHz: boosting only 16 kHz must bypass band 9 WITHOUT applying -12 dB headroom!
        val lowRateBank = EqualizerBiquadBank(22_050, channelCount = 1)
        val only16k = IntArray(10).apply { this[9] = 12 }
        lowRateBank.updateParameters(true, only16k)
        assertFalse(lowRateBank.hasActiveBands)
        assertEquals(1.0, lowRateBank.headroomLinear, 1e-9)

        // Non-finite sample must not poison subsequent valid samples
        bank.resetState()
        bank.updateParameters(true, boost1k)
        val afterNan = bank.processSample(0, Double.NaN)
        assertTrue(afterNan.isFinite())
        val nextValid = bank.processSample(0, 0.5)
        assertTrue(nextValid.isFinite() && abs(nextValid) > 0.01)
    }

    @androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
    @Test fun audioProcessorFollowsMedia3IsActiveContractAndSurvivesGaplessChannelChange() {
        val snapshot = PrismEqualizerBridge.Snapshot(true, intArrayOf(4, 3, 2, 0, -1, 0, 2, 3, 4, 2), 1L)
        val processor = PrismEqualizerAudioProcessor { snapshot }
        val stereo = AudioProcessor.AudioFormat(48_000, 2, C.ENCODING_PCM_16BIT)
        val mono = AudioProcessor.AudioFormat(44_100, 1, C.ENCODING_PCM_16BIT)

        // configure() MUST return stereo (NOT_SET would mean broken isActive() contract!) before flush()
        val configured = processor.configure(stereo)
        assertEquals(stereo, configured)
        assertTrue(processor.isActive())
        processor.flush()

        // Gapless stereo -> mono reconfigure while draining final stereo buffer BEFORE flush() must NOT throw AIOOBE!
        assertEquals(mono, processor.configure(mono))
        val stereoBuf = ByteBuffer.allocateDirect(64).order(ByteOrder.nativeOrder())
        repeat(32) { stereoBuf.putShort(10_000) }
        stereoBuf.flip()
        processor.queueInput(stereoBuf)
        val out = processor.output
        assertEquals(64, out.remaining())

        // After flush(), mono processing runs cleanly too
        processor.flush()
        val monoBuf = ByteBuffer.allocateDirect(32).order(ByteOrder.nativeOrder())
        repeat(16) { monoBuf.putShort(8_000) }
        monoBuf.flip()
        processor.queueInput(monoBuf)
        assertEquals(32, processor.output.remaining())
    }
}
