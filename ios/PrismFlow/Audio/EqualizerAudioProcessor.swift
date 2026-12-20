import AVFoundation
import AudioToolbox
import CoreMedia
import Foundation
import MediaToolbox
import os

// MARK: - Biquad Coefficient & DSP Math (Audio EQ Cookbook, 1-Octave Q = sqrt(2))

public struct EqualizerBiquadCoefficients: Equatable, Sendable {
    public var b0: Double
    public var b1: Double
    public var b2: Double
    public var a1: Double
    public var a2: Double
    public var isActive: Bool

    public static let bypass = EqualizerBiquadCoefficients(
        b0: 1.0, b1: 0.0, b2: 0.0, a1: 0.0, a2: 0.0, isActive: false
    )

    /// Computes peaking EQ biquad coefficients matching Desktop PrismWave's 1-octave bandwidth (`Q = sqrt(2)`).
    /// Returns `.bypass` when gain is 0 dB or center frequency approaches Nyquist (`>= 0.48 * sampleRate`).
    public static func peaking(frequencyHz: Double, sampleRate: Double, gainDb: Double, q: Double = 1.4142135623730951) -> EqualizerBiquadCoefficients {
        guard abs(gainDb) > 0.001,
              sampleRate > 1_000,
              frequencyHz > 1,
              frequencyHz < sampleRate * 0.48,
              q > 0.05 else {
            return .bypass
        }

        let amplitude = pow(10.0, gainDb / 40.0)
        let omega0 = 2.0 * Double.pi * frequencyHz / sampleRate
        let cosW0 = cos(omega0)
        let sinW0 = sin(omega0)
        let alpha = sinW0 / (2.0 * q)

        let rawB0 = 1.0 + alpha * amplitude
        let rawB1 = -2.0 * cosW0
        let rawB2 = 1.0 - alpha * amplitude
        let rawA0 = 1.0 + alpha / amplitude
        let rawA1 = -2.0 * cosW0
        let rawA2 = 1.0 - alpha / amplitude

        guard rawA0.isFinite, abs(rawA0) > 1e-12 else { return .bypass }
        let invA0 = 1.0 / rawA0
        return EqualizerBiquadCoefficients(
            b0: rawB0 * invA0,
            b1: rawB1 * invA0,
            b2: rawB2 * invA0,
            a1: rawA1 * invA0,
            a2: rawA2 * invA0,
            isActive: true
        )
    }

    /// Evaluates steady-state magnitude response |H(e^{j*w})| in dB at a probe frequency (useful for tests & curves).
    public func magnitudeDb(atFrequencyHz frequencyHz: Double, sampleRate: Double) -> Double {
        guard isActive, sampleRate > 0 else { return 0 }
        let w = 2.0 * Double.pi * frequencyHz / sampleRate
        let cosW = cos(w)
        let sinW = sin(w)
        let cos2W = cos(2.0 * w)
        let sin2W = sin(2.0 * w)

        let numRe = b0 + b1 * cosW + b2 * cos2W
        let numIm = -b1 * sinW - b2 * sin2W
        let denRe = 1.0 + a1 * cosW + a2 * cos2W
        let denIm = -a1 * sinW - a2 * sin2W

        let numMag2 = numRe * numRe + numIm * numIm
        let denMag2 = max(denRe * denRe + denIm * denIm, 1e-30)
        let mag = sqrt(numMag2 / denMag2)
        return 20.0 * log10(max(mag, 1e-12))
    }
}

// MARK: - Bit-Packed Lock-Free Parameter Codec (1 enabled bit + 10 x 5-bit gains = 51 bits)

public enum EqualizerPackedParameters {
    public static func pack(enabled: Bool, gains: [Int]) -> UInt64 {
        let clamped = EqualizerPreset.clampedGains(gains)
        var bits: UInt64 = enabled ? 1 : 0
        for i in 0..<EqualizerPreset.bandCount {
            let shifted = UInt64(clamped[i] + EqualizerPreset.gainLimit) & 0x1F
            bits |= (shifted << UInt64(1 + i * 5))
        }
        return bits
    }

    @inline(__always)
    public static func isEnabled(_ packed: UInt64) -> Bool {
        (packed & 1) != 0
    }

    @inline(__always)
    public static func bandGain(_ packed: UInt64, index: Int) -> Int {
        let raw = Int((packed >> UInt64(1 + index * 5)) & 0x1F)
        let gain = raw - EqualizerPreset.gainLimit
        return min(max(gain, -EqualizerPreset.gainLimit), EqualizerPreset.gainLimit)
    }

    public static func unpack(_ packed: UInt64) -> (enabled: Bool, gains: [Int]) {
        let enabled = isEnabled(packed)
        var gains = [Int](repeating: 0, count: EqualizerPreset.bandCount)
        for i in 0..<EqualizerPreset.bandCount {
            gains[i] = bandGain(packed, index: i)
        }
        return (enabled, gains)
    }
}

// MARK: - Heap-Allocated Wait-Free Parameter Bridge (Stable Memory Address for os_unfair_lock)

private struct PackedParamBridgeRaw {
    var lock: os_unfair_lock = os_unfair_lock()
    var packed: UInt64 = EqualizerPackedParameters.pack(enabled: false, gains: EqualizerPreset.flatGains)
}

private final class SharedParamBridge: @unchecked Sendable {
    let raw: UnsafeMutablePointer<PackedParamBridgeRaw>

    init(initialPacked: UInt64) {
        let ptr = UnsafeMutablePointer<PackedParamBridgeRaw>.allocate(capacity: 1)
        ptr.initialize(to: PackedParamBridgeRaw(lock: os_unfair_lock(), packed: initialPacked))
        self.raw = ptr
    }

    deinit {
        raw.deinitialize(count: 1)
        raw.deallocate()
    }

    func store(_ packed: UInt64) {
        os_unfair_lock_lock(&raw.pointee.lock)
        raw.pointee.packed = packed
        os_unfair_lock_unlock(&raw.pointee.lock)
    }

    func loadBlocking() -> UInt64 {
        os_unfair_lock_lock(&raw.pointee.lock)
        let value = raw.pointee.packed
        os_unfair_lock_unlock(&raw.pointee.lock)
        return value
    }
}

// MARK: - Pure Value-Type Real-Time DSP State (ZERO ARC, ZERO Allocations, ZERO Locks in Process)

private struct EqualizerDSPState {
    static let maxSupportedChannels = 8
    static let bandCount = EqualizerPreset.bandCount
    static let delayStateCount = maxSupportedChannels * bandCount * 2
    private static let frequenciesDouble: (Double, Double, Double, Double, Double, Double, Double, Double, Double, Double) = (
        31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000
    )

    var sampleRate: Double
    var channelCount: Int
    var appliedPacked: UInt64
    var isActive: Bool
    var headroomLinear: Double
    let bands: UnsafeMutablePointer<EqualizerBiquadCoefficients>
    let delayStates: UnsafeMutablePointer<Double>

    init(sampleRate: Double = 44_100, channels: Int = 2) {
        self.sampleRate = sampleRate > 1_000 ? sampleRate : 44_100
        self.channelCount = min(max(channels, 1), Self.maxSupportedChannels)
        self.appliedPacked = UInt64.max
        self.isActive = false
        self.headroomLinear = 1.0
        self.bands = UnsafeMutablePointer<EqualizerBiquadCoefficients>.allocate(capacity: Self.bandCount)
        self.bands.initialize(repeating: .bypass, count: Self.bandCount)
        self.delayStates = UnsafeMutablePointer<Double>.allocate(capacity: Self.delayStateCount)
        self.delayStates.initialize(repeating: 0, count: Self.delayStateCount)
    }

    func destroy() {
        bands.deinitialize(count: Self.bandCount)
        bands.deallocate()
        delayStates.deinitialize(count: Self.delayStateCount)
        delayStates.deallocate()
    }

    mutating func configureFormat(sampleRate: Double, channels: Int) {
        let clampedRate = sampleRate > 1_000 ? sampleRate : 44_100
        let clampedChannels = min(max(channels, 1), Self.maxSupportedChannels)
        let rateChanged = abs(clampedRate - self.sampleRate) > 0.5
        self.sampleRate = clampedRate
        self.channelCount = clampedChannels
        resetStates()
        if rateChanged && appliedPacked != UInt64.max {
            let current = appliedPacked
            appliedPacked = UInt64.max
            applyPackedIfNeeded(current)
        }
    }

    mutating func resetStates() {
        delayStates.update(repeating: 0, count: Self.delayStateCount)
    }

    @inline(__always)
    private mutating func resetBandStates(bandIndex: Int) {
        for ch in 0..<Self.maxSupportedChannels {
            let sIdx = (ch * Self.bandCount + bandIndex) * 2
            delayStates[sIdx] = 0
            delayStates[sIdx + 1] = 0
        }
    }

    mutating func applyPackedIfNeeded(_ packed: UInt64) {
        guard packed != appliedPacked else { return }
        let wasActive = isActive
        appliedPacked = packed

        let enabled = EqualizerPackedParameters.isEnabled(packed)
        if !enabled {
            isActive = false
            headroomLinear = 1.0
            for i in 0..<Self.bandCount {
                bands[i] = .bypass
            }
            if wasActive {
                resetStates()
            }
            return
        }

        var maxGain = 0
        var anyActive = false
        for i in 0..<Self.bandCount {
            let wasBandActive = bands[i].isActive
            let gain = EqualizerPackedParameters.bandGain(packed, index: i)
            let coeff = EqualizerBiquadCoefficients.peaking(
                frequencyHz: Self.frequency(at: i),
                sampleRate: sampleRate,
                gainDb: Double(gain)
            )
            bands[i] = coeff
            if coeff.isActive {
                anyActive = true
                if gain > maxGain { maxGain = gain }
                // Zero stale per-band delay states whenever a band wakes from bypass (eliminates re-enable click).
                if !wasBandActive {
                    resetBandStates(bandIndex: i)
                }
            }
        }

        isActive = anyActive
        headroomLinear = maxGain > 0 ? pow(10.0, -Double(maxGain) / 20.0) : 1.0

        if !wasActive && isActive {
            resetStates()
        } else if wasActive && !isActive {
            resetStates()
        }
    }

    mutating func processFloat32NonInterleaved(channelData: UnsafeMutablePointer<Float>, channelIndex: Int, frameCount: Int) {
        guard isActive, frameCount > 0, channelIndex >= 0, channelIndex < Self.maxSupportedChannels else { return }
        let headroom = headroomLinear
        let stateBase = channelIndex * Self.bandCount * 2

        for frame in 0..<frameCount {
            let raw = Double(channelData[frame])
            var x = (raw.isFinite ? raw : 0.0) * headroom
            for b in 0..<Self.bandCount {
                let coeff = bands[b]
                if !coeff.isActive { continue }
                let sIdx = stateBase + b * 2
                let z1 = delayStates[sIdx]
                let z2 = delayStates[sIdx + 1]
                let y = coeff.b0 * x + z1
                delayStates[sIdx] = coeff.b1 * x - coeff.a1 * y + z2
                delayStates[sIdx + 1] = coeff.b2 * x - coeff.a2 * y
                x = y
            }
            channelData[frame] = x.isFinite ? Float(x) : 0
        }

        sanitizeChannelStates(stateBase: stateBase)
    }

    mutating func processFloat32Interleaved(samples: UnsafeMutablePointer<Float>, channels: Int, frameCount: Int) {
        guard isActive, frameCount > 0, channels > 0 else { return }
        let activeChannels = min(channels, Self.maxSupportedChannels)
        let headroom = headroomLinear

        for frame in 0..<frameCount {
            let frameOffset = frame * channels
            for ch in 0..<activeChannels {
                let stateBase = ch * Self.bandCount * 2
                let raw = Double(samples[frameOffset + ch])
                var x = (raw.isFinite ? raw : 0.0) * headroom
                for b in 0..<Self.bandCount {
                    let coeff = bands[b]
                    if !coeff.isActive { continue }
                    let sIdx = stateBase + b * 2
                    let z1 = delayStates[sIdx]
                    let z2 = delayStates[sIdx + 1]
                    let y = coeff.b0 * x + z1
                    delayStates[sIdx] = coeff.b1 * x - coeff.a1 * y + z2
                    delayStates[sIdx + 1] = coeff.b2 * x - coeff.a2 * y
                    x = y
                }
                samples[frameOffset + ch] = x.isFinite ? Float(x) : 0
            }
        }

        for ch in 0..<activeChannels {
            sanitizeChannelStates(stateBase: ch * Self.bandCount * 2)
        }
    }

    mutating func processInt16Interleaved(samples: UnsafeMutablePointer<Int16>, channels: Int, frameCount: Int) {
        guard isActive, frameCount > 0, channels > 0 else { return }
        let activeChannels = min(channels, Self.maxSupportedChannels)
        let headroom = headroomLinear
        let invScale = 1.0 / 32_768.0

        for frame in 0..<frameCount {
            let frameOffset = frame * channels
            for ch in 0..<activeChannels {
                let stateBase = ch * Self.bandCount * 2
                var x = Double(samples[frameOffset + ch]) * invScale * headroom
                for b in 0..<Self.bandCount {
                    let coeff = bands[b]
                    if !coeff.isActive { continue }
                    let sIdx = stateBase + b * 2
                    let z1 = delayStates[sIdx]
                    let z2 = delayStates[sIdx + 1]
                    let y = coeff.b0 * x + z1
                    delayStates[sIdx] = coeff.b1 * x - coeff.a1 * y + z2
                    delayStates[sIdx + 1] = coeff.b2 * x - coeff.a2 * y
                    x = y
                }
                let clamped = x.isFinite ? min(max(x * 32_768.0, -32_768.0), 32_767.0) : 0
                samples[frameOffset + ch] = Int16(clamped)
            }
        }

        for ch in 0..<activeChannels {
            sanitizeChannelStates(stateBase: ch * Self.bandCount * 2)
        }
    }

    mutating func processInt16NonInterleaved(channelData: UnsafeMutablePointer<Int16>, channelIndex: Int, frameCount: Int) {
        guard isActive, frameCount > 0, channelIndex >= 0, channelIndex < Self.maxSupportedChannels else { return }
        let headroom = headroomLinear
        let invScale = 1.0 / 32_768.0
        let stateBase = channelIndex * Self.bandCount * 2

        for frame in 0..<frameCount {
            var x = Double(channelData[frame]) * invScale * headroom
            for b in 0..<Self.bandCount {
                let coeff = bands[b]
                if !coeff.isActive { continue }
                let sIdx = stateBase + b * 2
                let z1 = delayStates[sIdx]
                let z2 = delayStates[sIdx + 1]
                let y = coeff.b0 * x + z1
                delayStates[sIdx] = coeff.b1 * x - coeff.a1 * y + z2
                delayStates[sIdx + 1] = coeff.b2 * x - coeff.a2 * y
                x = y
            }
            let clamped = x.isFinite ? min(max(x * 32_768.0, -32_768.0), 32_767.0) : 0
            channelData[frame] = Int16(clamped)
        }

        sanitizeChannelStates(stateBase: stateBase)
    }

    @inline(__always)
    private mutating func sanitizeChannelStates(stateBase: Int) {
        for i in 0..<(Self.bandCount * 2) {
            let v = delayStates[stateBase + i]
            if !v.isFinite || abs(v) < 1e-22 {
                delayStates[stateBase + i] = 0
            }
        }
    }

    @inline(__always)
    private static func frequency(at index: Int) -> Double {
        switch index {
        case 0: return frequenciesDouble.0
        case 1: return frequenciesDouble.1
        case 2: return frequenciesDouble.2
        case 3: return frequenciesDouble.3
        case 4: return frequenciesDouble.4
        case 5: return frequenciesDouble.5
        case 6: return frequenciesDouble.6
        case 7: return frequenciesDouble.7
        case 8: return frequenciesDouble.8
        default: return frequenciesDouble.9
        }
    }
}

/// Public testable wrapper around the exact `EqualizerDSPState` used inside CoreAudio's `MTAudioProcessingTap`.
public final class EqualizerRealtimeKernel: @unchecked Sendable {
    public static let maxSupportedChannels = EqualizerDSPState.maxSupportedChannels
    private var dsp: EqualizerDSPState

    public init(sampleRate: Double = 44_100, channels: Int = 2) {
        self.dsp = EqualizerDSPState(sampleRate: sampleRate, channels: channels)
    }

    deinit {
        dsp.destroy()
    }

    public func configureFormat(sampleRate: Double, channels: Int) {
        dsp.configureFormat(sampleRate: sampleRate, channels: channels)
    }

    public func resetStates() {
        dsp.resetStates()
    }

    public func applyPackedIfNeeded(_ packed: UInt64) {
        dsp.applyPackedIfNeeded(packed)
    }

    public func processFloat32NonInterleaved(channelData: UnsafeMutablePointer<Float>, channelIndex: Int, frameCount: Int) {
        dsp.processFloat32NonInterleaved(channelData: channelData, channelIndex: channelIndex, frameCount: frameCount)
    }

    public func processFloat32Interleaved(samples: UnsafeMutablePointer<Float>, channels: Int, frameCount: Int) {
        dsp.processFloat32Interleaved(samples: samples, channels: channels, frameCount: frameCount)
    }

    public func processInt16Interleaved(samples: UnsafeMutablePointer<Int16>, channels: Int, frameCount: Int) {
        dsp.processInt16Interleaved(samples: samples, channels: channels, frameCount: frameCount)
    }

    public func processInt16NonInterleaved(channelData: UnsafeMutablePointer<Int16>, channelIndex: Int, frameCount: Int) {
        dsp.processInt16NonInterleaved(channelData: channelData, channelIndex: channelIndex, frameCount: frameCount)
    }
}

// MARK: - MTAudioProcessingTap Raw C Storage & Callbacks (Zero ARC, Zero Allocs, Zero Blocking Locks)

private struct TapRawStorage {
    var retainedBridge: Unmanaged<SharedParamBridge>
    var bridgePtr: UnsafeMutablePointer<PackedParamBridgeRaw>
    var dsp: EqualizerDSPState
    var lastLoadedPacked: UInt64
    var isFloat: Bool
    var isSignedInt16: Bool
    var isNonInterleaved: Bool
    var channelCount: Int
}

private let eqTapInitCallback: MTAudioProcessingTapInitCallback = { _, clientInfo, tapStorageOut in
    guard let clientInfo else { return }
    let bridge = Unmanaged<SharedParamBridge>.fromOpaque(clientInfo).takeUnretainedValue()
    let initialPacked = bridge.loadBlocking()
    var dsp = EqualizerDSPState(sampleRate: 44_100, channels: 2)
    dsp.applyPackedIfNeeded(initialPacked)

    let storage = UnsafeMutablePointer<TapRawStorage>.allocate(capacity: 1)
    storage.initialize(to: TapRawStorage(
        retainedBridge: Unmanaged.passRetained(bridge),
        bridgePtr: bridge.raw,
        dsp: dsp,
        lastLoadedPacked: initialPacked,
        isFloat: true,
        isSignedInt16: false,
        isNonInterleaved: true,
        channelCount: 2
    ))
    tapStorageOut.pointee = UnsafeMutableRawPointer(storage)
}

private let eqTapFinalizeCallback: MTAudioProcessingTapFinalizeCallback = { tap in
    let rawPtr = MTAudioProcessingTapGetStorage(tap)
    let storage = rawPtr.assumingMemoryBound(to: TapRawStorage.self)
    let bridgeRef = storage.pointee.retainedBridge
    storage.pointee.dsp.destroy()
    storage.deinitialize(count: 1)
    storage.deallocate()
    bridgeRef.release()
}

private let eqTapPrepareCallback: MTAudioProcessingTapPrepareCallback = { tap, _, processingFormat in
    let rawPtr = MTAudioProcessingTapGetStorage(tap)
    let storage = rawPtr.assumingMemoryBound(to: TapRawStorage.self)
    let asbd = processingFormat.pointee
    let flags = asbd.mFormatFlags
    let isLittleEndianPCM = asbd.mFormatID == kAudioFormatLinearPCM && (flags & kAudioFormatFlagIsBigEndian) == 0
    let isNonInterleaved = (flags & kAudioFormatFlagIsNonInterleaved) != 0
    let channels = max(1, Int(asbd.mChannelsPerFrame))

    let expectedFloatBytesPerFrame = UInt32(isNonInterleaved ? MemoryLayout<Float>.stride : channels * MemoryLayout<Float>.stride)
    let expectedInt16BytesPerFrame = UInt32(isNonInterleaved ? MemoryLayout<Int16>.stride : channels * MemoryLayout<Int16>.stride)

    let isFloat = isLittleEndianPCM &&
        (flags & kAudioFormatFlagIsFloat) != 0 &&
        asbd.mBitsPerChannel == 32 &&
        asbd.mBytesPerFrame == expectedFloatBytesPerFrame
    let isSignedInt16 = isLittleEndianPCM &&
        (flags & kAudioFormatFlagIsSignedInteger) != 0 &&
        asbd.mBitsPerChannel == 16 &&
        asbd.mBytesPerFrame == expectedInt16BytesPerFrame

    storage.pointee.isFloat = isFloat
    storage.pointee.isSignedInt16 = isSignedInt16
    storage.pointee.isNonInterleaved = isNonInterleaved
    storage.pointee.channelCount = channels
    storage.pointee.dsp.configureFormat(sampleRate: asbd.mSampleRate, channels: channels)
}

private let eqTapUnprepareCallback: MTAudioProcessingTapUnprepareCallback = { tap in
    let rawPtr = MTAudioProcessingTapGetStorage(tap)
    let storage = rawPtr.assumingMemoryBound(to: TapRawStorage.self)
    storage.pointee.dsp.resetStates()
}

private let eqTapProcessCallback: MTAudioProcessingTapProcessCallback = { tap, numberFrames, flags, bufferListInOut, numberFramesOut, flagsOut in
    var timeRange = CMTimeRange.zero
    let status = MTAudioProcessingTapGetSourceAudio(
        tap,
        numberFrames,
        bufferListInOut,
        flagsOut,
        &timeRange,
        numberFramesOut
    )
    guard status == noErr else { return }

    let frames = Int(numberFramesOut.pointee)
    guard frames > 0 else { return }

    let storage = MTAudioProcessingTapGetStorage(tap).assumingMemoryBound(to: TapRawStorage.self)
    if (flags & kMTAudioProcessingTapFlag_StartOfStream) != 0 ||
        (flagsOut.pointee & kMTAudioProcessingTapFlag_StartOfStream) != 0 {
        storage.pointee.dsp.resetStates()
    }

    let bridgePtr = storage.pointee.bridgePtr

    // Wait-free read: if writer is mid-3ns store, reuse cached packed parameters for this buffer.
    if os_unfair_lock_trylock(&bridgePtr.pointee.lock) {
        storage.pointee.lastLoadedPacked = bridgePtr.pointee.packed
        os_unfair_lock_unlock(&bridgePtr.pointee.lock)
    }

    let packed = storage.pointee.lastLoadedPacked
    storage.pointee.dsp.applyPackedIfNeeded(packed)
    guard storage.pointee.dsp.isActive else { return }

    let abl = UnsafeMutableAudioBufferListPointer(bufferListInOut)
    let isFloat = storage.pointee.isFloat
    let isSignedInt16 = storage.pointee.isSignedInt16
    let isNonInterleaved = storage.pointee.isNonInterleaved

    if isFloat {
        if isNonInterleaved {
            for ch in 0..<abl.count {
                guard let mData = abl[ch].mData else { continue }
                let sampleCount = min(frames, Int(abl[ch].mDataByteSize) / MemoryLayout<Float>.stride)
                storage.pointee.dsp.processFloat32NonInterleaved(
                    channelData: mData.assumingMemoryBound(to: Float.self),
                    channelIndex: ch,
                    frameCount: sampleCount
                )
            }
        } else if abl.count > 0, let mData = abl[0].mData {
            let channels = max(1, Int(abl[0].mNumberChannels))
            let maxFrames = Int(abl[0].mDataByteSize) / (MemoryLayout<Float>.stride * channels)
            storage.pointee.dsp.processFloat32Interleaved(
                samples: mData.assumingMemoryBound(to: Float.self),
                channels: channels,
                frameCount: min(frames, maxFrames)
            )
        }
    } else if isSignedInt16 {
        if isNonInterleaved {
            for ch in 0..<abl.count {
                guard let mData = abl[ch].mData else { continue }
                let sampleCount = min(frames, Int(abl[ch].mDataByteSize) / MemoryLayout<Int16>.stride)
                storage.pointee.dsp.processInt16NonInterleaved(
                    channelData: mData.assumingMemoryBound(to: Int16.self),
                    channelIndex: ch,
                    frameCount: sampleCount
                )
            }
        } else if abl.count > 0, let mData = abl[0].mData {
            let channels = max(1, Int(abl[0].mNumberChannels))
            let maxFrames = Int(abl[0].mDataByteSize) / (MemoryLayout<Int16>.stride * channels)
            storage.pointee.dsp.processInt16Interleaved(
                samples: mData.assumingMemoryBound(to: Int16.self),
                channels: channels,
                frameCount: min(frames, maxFrames)
            )
        }
    }
}

// MARK: - EqualizerAudioProcessor Facade for AVPlayerItem

/// Manages real-time 10-band EQ parameters and creates `AVMutableAudioMix` instances backed by
/// wait-free `MTAudioProcessingTap` callbacks for both local files and online streams in `AVPlayer`.
public final class EqualizerAudioProcessor: @unchecked Sendable {
    private let bridge: SharedParamBridge

    public init(enabled: Bool = false, gains: [Int] = EqualizerPreset.flatGains) {
        let packed = EqualizerPackedParameters.pack(enabled: enabled, gains: gains)
        self.bridge = SharedParamBridge(initialPacked: packed)
    }

    public var isEnabled: Bool {
        EqualizerPackedParameters.isEnabled(bridge.loadBlocking())
    }

    public var currentParameters: (enabled: Bool, gains: [Int]) {
        EqualizerPackedParameters.unpack(bridge.loadBlocking())
    }

    public func update(enabled: Bool, gains: [Int]) {
        let packed = EqualizerPackedParameters.pack(enabled: enabled, gains: gains)
        bridge.store(packed)
    }

    /// Creates an `AVMutableAudioMix` attaching the live 10-band EQ tap to the given `AVAssetTrack`.
    public func makeAudioMix(for audioTrack: AVAssetTrack) -> AVAudioMix? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(bridge).toOpaque(),
            init: eqTapInitCallback,
            finalize: eqTapFinalizeCallback,
            prepare: eqTapPrepareCallback,
            unprepare: eqTapUnprepareCallback,
            process: eqTapProcessCallback
        )

        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tap
        )
        guard status == noErr, let tap else {
            return nil
        }

        let params = AVMutableAudioMixInputParameters(track: audioTrack)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }
}
