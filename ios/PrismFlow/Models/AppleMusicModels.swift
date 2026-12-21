import Foundation

// MARK: - Canonical Apple Music Constants & Authorization

public enum AppleMusicConstants {
    public static let providerId = "apple_music"
    public static let uriScheme = "applemusic"
}

public let AppleMusicProviderID = AppleMusicConstants.providerId

public enum AppleMusicAuthorizationStatus: String, Codable, Equatable, Hashable, Sendable {
    case notDetermined
    case authorized
    case denied
    case restricted
    case unavailable

    public var isAuthorized: Bool {
        self == .authorized
    }
}

public enum PlaybackBackendKind: String, Codable, Equatable, Hashable, Sendable {
    case avPlayer
    case appleMusic
}

// MARK: - System Apple Music Snapshot & Playback Results

public enum SystemAppleMusicPlaybackState: Int, Codable, Equatable, Hashable, Sendable {
    case stopped = 0
    case playing = 1
    case paused = 2
    case interrupted = 3
    case seekingForward = 4
    case seekingBackward = 5
}

public struct SystemAppleMusicSnapshot: Equatable, Sendable {
    public let hasSession: Bool
    public let isPlaying: Bool
    public let playbackState: SystemAppleMusicPlaybackState
    public let identity: String
    public let persistentID: String
    public let storeID: String?
    public let title: String
    public let artist: String
    public let album: String
    public let positionMs: Int64
    public let durationMs: Int64
    public let artworkData: Data?

    public init(
        hasSession: Bool,
        isPlaying: Bool,
        playbackState: SystemAppleMusicPlaybackState = .stopped,
        identity: String,
        persistentID: String = "0",
        storeID: String? = nil,
        title: String,
        artist: String = "",
        album: String = "",
        positionMs: Int64 = 0,
        durationMs: Int64 = 0,
        artworkData: Data? = nil
    ) {
        self.hasSession = hasSession
        self.isPlaying = isPlaying
        self.playbackState = playbackState
        self.identity = identity
        self.persistentID = persistentID
        self.storeID = storeID
        self.title = title
        self.artist = artist
        self.album = album
        self.positionMs = max(0, positionMs)
        self.durationMs = max(0, durationMs)
        self.artworkData = artworkData
    }
}

public enum AppleMusicPlaybackResult: Equatable, Sendable {
    case started(durationMs: Int64)
    case unauthorized
    case unavailable(String)
    case cancelled
}

// MARK: - Smooth Monotonic Progress Anchor (Zero-XPC 200ms Clock Interpolation)

/// Smooth monotonic clock anchor for Apple Music XPC playback:
/// - Interpolates elapsed time from hardware monotonic time (`CACurrentMediaTime()`) between adaptive XPC polls.
/// - Applies a 140ms jitter deadband (strict 1.000s/s progression), 35% soft blend with whole-second monotonic floor
///   for 140ms..650ms drift, and immediate hard snap on >650ms external jumps or discontinuities.
public struct AppleMusicProgressAnchor: Equatable, Sendable {
    public var positionSec: Double
    public var hostTimeSec: Double
    public var durationSec: Double
    public var isAdvancing: Bool
    public var generation: UInt64

    public static let zero = AppleMusicProgressAnchor(
        positionSec: 0,
        hostTimeSec: 0,
        durationSec: 0,
        isAdvancing: false,
        generation: 0
    )

    public init(
        positionSec: Double,
        hostTimeSec: Double,
        durationSec: Double,
        isAdvancing: Bool,
        generation: UInt64 = 0
    ) {
        self.positionSec = max(0, positionSec.isFinite ? positionSec : 0)
        self.hostTimeSec = hostTimeSec.isFinite ? hostTimeSec : 0
        self.durationSec = max(0, durationSec.isFinite ? durationSec : 0)
        self.isAdvancing = isAdvancing
        self.generation = generation
    }

    public func interpolatedSeconds(at hostNow: Double) -> Double {
        let dur = durationSec
        let base = dur > 0 ? min(dur, positionSec) : positionSec
        guard isAdvancing else { return max(0, base) }
        let elapsed = max(0, hostNow - hostTimeSec)
        let raw = base + elapsed
        return dur > 0 ? min(dur, max(0, raw)) : max(0, raw)
    }

    public func interpolatedPositionMs(at hostNow: Double) -> Int64 {
        Int64(interpolatedSeconds(at: hostNow) * 1000.0)
    }

    public func reconciled(
        reportedPosSec: Double,
        durationSec newDuration: Double,
        isAdvancing newAdvancing: Bool,
        hostNow: Double,
        discontinuity: Bool
    ) -> AppleMusicProgressAnchor {
        let safeDur = (newDuration.isFinite && newDuration > 0) ? newDuration : self.durationSec
        let finitePos = reportedPosSec.isFinite ? max(0, reportedPosSec) : 0
        let clampedPos = safeDur > 0 ? min(safeDur, finitePos) : finitePos

        if discontinuity || generation == 0 || newAdvancing != isAdvancing {
            return AppleMusicProgressAnchor(
                positionSec: clampedPos,
                hostTimeSec: hostNow,
                durationSec: safeDur,
                isAdvancing: newAdvancing,
                generation: generation &+ 1
            )
        }

        if !newAdvancing {
            if abs(clampedPos - positionSec) > 0.005 || abs(safeDur - durationSec) > 0.05 {
                return AppleMusicProgressAnchor(
                    positionSec: clampedPos,
                    hostTimeSec: hostNow,
                    durationSec: safeDur,
                    isAdvancing: false,
                    generation: generation
                )
            }
            return self
        }

        let predicted = interpolatedSeconds(at: hostNow)
        let drift = clampedPos - predicted

        // 140ms deadband absorbs routine XPC scheduling jitter
        if abs(drift) <= 0.14 {
            if abs(safeDur - durationSec) > 0.25 {
                var updated = self
                updated.durationSec = safeDur
                return updated
            }
            return self
        }

        // > 650ms indicates a true external seek or buffer jump: hard snap
        if abs(drift) > 0.65 {
            return AppleMusicProgressAnchor(
                positionSec: clampedPos,
                hostTimeSec: hostNow,
                durationSec: safeDur,
                isAdvancing: true,
                generation: generation &+ 1
            )
        }

        // 140ms..650ms gentle convergence without stepping backward across a whole second
        var blended = predicted + drift * 0.35
        if drift < 0 {
            let currentWholeFloor = floor(predicted + 0.001)
            blended = max(currentWholeFloor, blended)
        }
        blended = safeDur > 0 ? min(safeDur, max(0, blended)) : max(0, blended)
        return AppleMusicProgressAnchor(
            positionSec: blended,
            hostTimeSec: hostNow,
            durationSec: safeDur,
            isAdvancing: true,
            generation: generation
        )
    }
}

// MARK: - Injectable System Music Transport Seam (Real iPhone + Deterministic Simulator CI)

public enum AppleMusicPrepareOutcome: Equatable, Sendable {
    case ready(durationMs: Int64)
    case prepareFailed(String)
    case missingIdentifier
}

public protocol AppleMusicTransportProtocol: AnyObject, Sendable {
    func authorizationStatus() -> AppleMusicAuthorizationStatus
    func requestAuthorization() async -> AppleMusicAuthorizationStatus
    /// Enqueues a single track (local library match or numeric catalog storeId), sets repeat=.none / shuffle=.off,
    /// and prepares it asynchronously WITHOUT blocking the serial XPC queue during `prepareToPlay()`.
    func enqueueAndPrepare(
        storeId: String?,
        persistentId: String?,
        title: String,
        artist: String
    ) async -> AppleMusicPrepareOutcome
    func play()
    func pause()
    func pauseIfPlaying()
    func seek(toSeconds seconds: Double)
    func skipNext()
    func skipPrevious()
    /// Reads a snapshot off-main. `fetchArtwork` should only be true on identity change / bounded retry.
    func readSnapshot(fetchArtwork: Bool) async -> SystemAppleMusicSnapshot?
    /// Starts 1:1 ref-counted playback notifications; `onChange` fires on item or state changes.
    func beginNotifications(onChange: @escaping @Sendable () -> Void)
    func endNotifications()
}
