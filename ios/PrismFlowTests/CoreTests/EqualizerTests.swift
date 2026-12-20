import Combine
import Foundation
import XCTest
@testable import PrismFlow

final class EqualizerTests: XCTestCase {

    private var tempDir: URL!
    private var cancellables: Set<AnyCancellable> = []

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismFlowEQTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        cancellables.removeAll()
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Built-In Presets, Frequencies & Desktop PW-EQ1: Interop

    func testDesktopPrismWaveBuiltInPresetsAndFrequenciesMatchExactly() {
        XCTAssertEqual(EqualizerPreset.frequencies, [31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000])
        XCTAssertEqual(EqualizerPreset.frequencyLabels, ["31", "63", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"])
        XCTAssertEqual(EqualizerPreset.builtIns.count, 6)
        XCTAssertEqual(EqualizerPreset.builtIns[0], EqualizerPreset(name: "平直", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]))
        XCTAssertEqual(EqualizerPreset.builtIns[1], EqualizerPreset(name: "低音增强", gains: [6, 5, 3, 1, 0, 0, 0, 0, 0, 0]))
        XCTAssertEqual(EqualizerPreset.builtIns[2], EqualizerPreset(name: "清晰人声", gains: [-3, -2, -1, 0, 2, 3, 4, 2, 0, -1]))
        XCTAssertEqual(EqualizerPreset.builtIns[3], EqualizerPreset(name: "流行", gains: [-1, 1, 2, 2, 1, 0, 2, 3, 2, 1]))
        XCTAssertEqual(EqualizerPreset.builtIns[4], EqualizerPreset(name: "摇滚", gains: [4, 3, 2, 0, -2, -1, 1, 3, 4, 3]))
        XCTAssertEqual(EqualizerPreset.builtIns[5], EqualizerPreset(name: "古典", gains: [3, 2, 1, 0, -1, -1, 0, 1, 2, 3]))
        XCTAssertTrue(EqualizerPreset.builtIns.allSatisfy(\.isValid))
    }

    func testShareCodeDesktopInteropAndValidation() throws {
        // Exact Desktop C# JsonSerializer output (PascalCase Name/Gains)
        let desktopCode = #"PW-EQ1:{"Name":"深夜人声","Gains":[-2,-1,0,1,3,4,3,1,0,-1]}"#
        let parsed = try XCTUnwrap(EqualizerPreset.parse(desktopCode))
        XCTAssertEqual(parsed.name, "深夜人声")
        XCTAssertEqual(parsed.gains, [-2, -1, 0, 1, 3, 4, 3, 1, 0, -1])

        // share() emits exact Desktop PascalCase PW-EQ1: code
        let shared = parsed.share()
        XCTAssertTrue(shared.hasPrefix("PW-EQ1:"))
        XCTAssertTrue(shared.contains("\"Name\":\"深夜人声\""))
        XCTAssertTrue(shared.contains("\"Gains\":[-2,-1,0,1,3,4,3,1,0,-1]"))
        XCTAssertEqual(EqualizerPreset.parse(shared), parsed)

        // Also accepts lowercase/camelCase keys & surrounding whitespace
        let camelCode = "  PW-EQ1:{\"name\":\"Camel\",\"gains\":[1,2,3,0,0,0,0,0,0,-1]}  "
        XCTAssertEqual(EqualizerPreset.parse(camelCode)?.name, "Camel")

        // Rejects invalid prefix, >512 chars, out-of-range gains, wrong band count, control chars, padded name
        XCTAssertNil(EqualizerPreset.parse(nil))
        XCTAssertNil(EqualizerPreset.parse("{\"Name\":\"NoPrefix\",\"Gains\":[0,0,0,0,0,0,0,0,0,0]}"))
        XCTAssertNil(EqualizerPreset.parse("PW-EQ1:{\"Name\":\"BadGain\",\"Gains\":[13,0,0,0,0,0,0,0,0,0]}"))
        XCTAssertNil(EqualizerPreset.parse("PW-EQ1:{\"Name\":\"ShortGains\",\"Gains\":[0,0,0]}"))
        XCTAssertNil(EqualizerPreset.parse("PW-EQ1:{\"Name\":\" LeadingSpace\",\"Gains\":[0,0,0,0,0,0,0,0,0,0]}"))
        XCTAssertNil(EqualizerPreset.parse("PW-EQ1:{\"Name\":\"Bad\\nCtrl\",\"Gains\":[0,0,0,0,0,0,0,0,0,0]}"))
        XCTAssertNil(EqualizerPreset.parse("PW-EQ1:{\"Name\":\"\(String(repeating: "A", count: 25))\",\"Gains\":[0,0,0,0,0,0,0,0,0,0]}"))
        XCTAssertNil(EqualizerPreset.parse("PW-EQ1:" + String(repeating: " ", count: 520)))
    }

    func testHeadroomPreAttenuationPreventsClipping() {
        XCTAssertEqual(EqualizerPreset.headroomDb(for: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]), 0)
        XCTAssertEqual(EqualizerPreset.headroomDb(for: [-6, -3, -1, 0, 0, 0, 0, 0, 0, 0]), 0)
        XCTAssertEqual(EqualizerPreset.headroomDb(for: [6, 5, 3, 1, 0, 0, 0, 0, 0, 0]), -6)
        XCTAssertEqual(EqualizerPreset.headroomDb(for: [-12, 0, 12, 4, 0, 0, 0, 0, 0, 0]), -12)

        let disabledState = EqualizerState(enabled: false, gains: [6, 5, 3, 1, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(disabledState.headroomDb, 0)
        XCTAssertFalse(disabledState.isActive)

        let enabledState = EqualizerState(enabled: true, gains: [6, 5, 3, 1, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(enabledState.headroomDb, -6)
        XCTAssertTrue(enabledState.isActive)
        XCTAssertEqual(enabledState.activePresetName, "低音增强")
    }

    // MARK: - EqualizerStore Persistence, Validation & Re-Entrant Safety

    func testEqualizerStorePersistenceCustomPresetsAndReentrantSubscribers() throws {
        let store = EqualizerStore(storageDirectory: tempDir)
        XCTAssertFalse(store.state.enabled)
        XCTAssertEqual(store.state.gains, EqualizerPreset.flatGains)

        // Verify re-entrant subscriber reading store.state does not deadlock
        var reads = 0
        store.statePublisher.sink { _ in
            _ = store.state.enabled
            reads += 1
        }.store(in: &cancellables)

        store.setEnabled(true)
        store.setBand(index: 0, gain: 99) // Clamped to +12
        store.setBand(index: 9, gain: -99) // Clamped to -12
        XCTAssertEqual(store.state.gains[0], 12)
        XCTAssertEqual(store.state.gains[9], -12)
        XCTAssertGreaterThanOrEqual(reads, 4)

        // Built-in duplicate name rejected
        XCTAssertThrowsError(try store.savePreset(EqualizerPreset(name: "摇滚", gains: EqualizerPreset.flatGains))) { err in
            XCTAssertEqual(err as? EqualizerError, .duplicatePresetName)
        }

        // Valid custom preset saved + applied + persisted
        let custom = EqualizerPreset(name: "MyStudio", gains: [3, 2, 1, 0, 0, 1, 2, 3, 2, 1])
        try store.savePreset(custom)
        XCTAssertEqual(store.state.savedPresets, [custom])
        XCTAssertEqual(store.state.gains, custom.gains)

        // Case-insensitive duplicate rejected
        XCTAssertThrowsError(try store.savePreset(EqualizerPreset(name: "mystudio", gains: EqualizerPreset.flatGains))) { err in
            XCTAssertEqual(err as? EqualizerError, .duplicatePresetName)
        }

        // Import via Desktop PW-EQ1: share code
        let imported = try store.importShareCode(#"PW-EQ1:{"Name":"DesktopMix","Gains":[4,3,1,0,-1,0,1,2,3,4]}"#)
        XCTAssertEqual(imported.name, "DesktopMix")
        XCTAssertEqual(store.state.savedPresets.count, 2)

        // Reload from disk
        let reloaded = EqualizerStore(storageDirectory: tempDir)
        XCTAssertTrue(reloaded.state.enabled)
        XCTAssertEqual(reloaded.state.gains, imported.gains)
        XCTAssertEqual(reloaded.state.savedPresets.map(\.name), ["MyStudio", "DesktopMix"])

        // Delete custom preset & reset to flat
        XCTAssertTrue(reloaded.deletePreset(named: "mystudio"))
        XCTAssertFalse(reloaded.deletePreset(named: "摇滚")) // Built-in cannot be deleted
        reloaded.resetToFlat()
        XCTAssertEqual(reloaded.state.gains, EqualizerPreset.flatGains)
        XCTAssertEqual(reloaded.state.savedPresets.map(\.name), ["DesktopMix"])
    }

    // MARK: - Packed Parameters & Real-Time Biquad DSP Verification

    func testPackedParametersCodecRoundTrip() {
        let gains = [-12, -7, -1, 0, 1, 5, 12, -12, 6, 0]
        let packedOn = EqualizerPackedParameters.pack(enabled: true, gains: gains)
        let unpackedOn = EqualizerPackedParameters.unpack(packedOn)
        XCTAssertTrue(unpackedOn.enabled)
        XCTAssertEqual(unpackedOn.gains, gains)

        let packedOff = EqualizerPackedParameters.pack(enabled: false, gains: gains)
        let unpackedOff = EqualizerPackedParameters.unpack(packedOff)
        XCTAssertFalse(unpackedOff.enabled)
        XCTAssertEqual(unpackedOff.gains, gains)
    }

    func testBiquadCoefficientsAndFrequencyResponse() {
        let sampleRate = 48_000.0

        // 0 dB gain -> bypass
        let flat = EqualizerBiquadCoefficients.peaking(frequencyHz: 1000, sampleRate: sampleRate, gainDb: 0)
        XCTAssertFalse(flat.isActive)
        XCTAssertEqual(flat.magnitudeDb(atFrequencyHz: 1000, sampleRate: sampleRate), 0, accuracy: 0.001)

        // +6 dB peaking at 1 kHz: ~+6 dB at 1 kHz, near 0 dB far away (31 Hz & 16 kHz)
        let boost1k = EqualizerBiquadCoefficients.peaking(frequencyHz: 1000, sampleRate: sampleRate, gainDb: 6)
        XCTAssertTrue(boost1k.isActive)
        XCTAssertEqual(boost1k.magnitudeDb(atFrequencyHz: 1000, sampleRate: sampleRate), 6.0, accuracy: 0.1)
        XCTAssertEqual(boost1k.magnitudeDb(atFrequencyHz: 31, sampleRate: sampleRate), 0.0, accuracy: 0.25)
        XCTAssertEqual(boost1k.magnitudeDb(atFrequencyHz: 16_000, sampleRate: sampleRate), 0.0, accuracy: 0.25)

        // -6 dB cut at 250 Hz: ~-6 dB at 250 Hz
        let cut250 = EqualizerBiquadCoefficients.peaking(frequencyHz: 250, sampleRate: sampleRate, gainDb: -6)
        XCTAssertEqual(cut250.magnitudeDb(atFrequencyHz: 250, sampleRate: sampleRate), -6.0, accuracy: 0.1)

        // Nyquist safety: 16 kHz band at 22,050 Hz sample rate safely bypasses instead of going unstable
        let nyquistGuarded = EqualizerBiquadCoefficients.peaking(frequencyHz: 16_000, sampleRate: 22_050, gainDb: 12)
        XCTAssertFalse(nyquistGuarded.isActive)
    }

    func testRealtimeKernelAppliesExpectedGainAndHeadroomAcrossFormats() {
        let sampleRate = 48_000.0
        let frameCount = 4_800 // 100ms steady-state sine
        let kernel = EqualizerRealtimeKernel(sampleRate: sampleRate, channels: 2)

        // 1. Disabled -> bit-exact passthrough
        let original = (0..<frameCount).map { i in
            Float(0.5 * sin(2.0 * Double.pi * 1000.0 * Double(i) / sampleRate))
        }
        var bypassBuffer = original
        kernel.applyPackedIfNeeded(EqualizerPackedParameters.pack(enabled: false, gains: [0, 0, 0, 0, 0, 12, 0, 0, 0, 0]))
        bypassBuffer.withUnsafeMutableBufferPointer { ptr in
            kernel.processFloat32NonInterleaved(channelData: ptr.baseAddress!, channelIndex: 0, frameCount: frameCount)
        }
        XCTAssertEqual(bypassBuffer, original)

        // 2. +6 dB boost at 1 kHz (band 5) with -6 dB headroom -> 1 kHz stays near ~0 dB relative to input
        //    while unboosted 125 Hz drops by ~6 dB (~0.5x amplitude), and output never clips above 1.0!
        let gains = [0, 0, 0, 0, 0, 6, 0, 0, 0, 0]
        kernel.applyPackedIfNeeded(EqualizerPackedParameters.pack(enabled: true, gains: gains))

        var sine1k = (0..<frameCount).map { i in
            Float(0.8 * sin(2.0 * Double.pi * 1000.0 * Double(i) / sampleRate))
        }
        var sine125 = (0..<frameCount).map { i in
            Float(0.8 * sin(2.0 * Double.pi * 125.0 * Double(i) / sampleRate))
        }
        let rmsIn1k = rms(sine1k, skip: 1_200)
        let rmsIn125 = rms(sine125, skip: 1_200)

        sine1k.withUnsafeMutableBufferPointer { ptr in
            kernel.processFloat32NonInterleaved(channelData: ptr.baseAddress!, channelIndex: 0, frameCount: frameCount)
        }
        sine125.withUnsafeMutableBufferPointer { ptr in
            kernel.processFloat32NonInterleaved(channelData: ptr.baseAddress!, channelIndex: 1, frameCount: frameCount)
        }

        let rmsOut1k = rms(sine1k, skip: 1_200)
        let rmsOut125 = rms(sine125, skip: 1_200)
        let ratioDb1k = 20.0 * log10(rmsOut1k / rmsIn1k)
        let ratioDb125 = 20.0 * log10(rmsOut125 / rmsIn125)

        // Net 1kHz response = -6 dB headroom + 6 dB band boost = ~0 dB; 125Hz response = ~-6 dB
        XCTAssertEqual(ratioDb1k, 0.0, accuracy: 0.35)
        XCTAssertEqual(ratioDb125, -6.0, accuracy: 0.35)
        XCTAssertLessThanOrEqual(sine1k.map(abs).max() ?? 0, 0.85)

        // 3. Interleaved Float32 & Int16 paths run cleanly with finite outputs and zero NaN poisoning
        //    (a NaN on frame 0 ch 0 must NOT poison subsequent valid frames 1 & 2 on ch 0!)
        var interleavedF32: [Float] = [Float.nan, 0.5, -0.5, 0.25, 0.4, -0.1]
        interleavedF32.withUnsafeMutableBufferPointer { ptr in
            kernel.processFloat32Interleaved(samples: ptr.baseAddress!, channels: 2, frameCount: 3)
        }
        XCTAssertTrue(interleavedF32.allSatisfy(\.isFinite))
        XCTAssertGreaterThan(abs(interleavedF32[2]), 0.01)
        XCTAssertGreaterThan(abs(interleavedF32[4]), 0.01)

        var interleavedI16: [Int16] = [16_000, -16_000, 8_000, -8_000]
        interleavedI16.withUnsafeMutableBufferPointer { ptr in
            kernel.processInt16Interleaved(samples: ptr.baseAddress!, channels: 2, frameCount: 2)
        }
        XCTAssertEqual(interleavedI16.count, 4)

        // 4. Nyquist-bypassed band must NOT trigger false headroom attenuation (bit-exact passthrough at 22.05 kHz)
        let lowRateKernel = EqualizerRealtimeKernel(sampleRate: 22_050, channels: 2)
        lowRateKernel.applyPackedIfNeeded(
            EqualizerPackedParameters.pack(enabled: true, gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 12])
        )
        let lowRateOriginal: [Float] = [0.5, -0.5, 0.25, -0.25]
        var lowRateBuffer = lowRateOriginal
        lowRateBuffer.withUnsafeMutableBufferPointer { ptr in
            lowRateKernel.processFloat32NonInterleaved(channelData: ptr.baseAddress!, channelIndex: 0, frameCount: 4)
        }
        XCTAssertEqual(lowRateBuffer, lowRateOriginal)
    }

    private func rms(_ samples: [Float], skip: Int) -> Double {
        let slice = samples.dropFirst(skip)
        let sumSq = slice.reduce(0.0) { $0 + Double($1) * Double($1) }
        return sqrt(sumSq / Double(max(1, slice.count)))
    }
}
