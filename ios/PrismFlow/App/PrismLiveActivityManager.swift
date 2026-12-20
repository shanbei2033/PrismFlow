import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(ActivityKit)
import ActivityKit
#endif

// MARK: - Scheme A: System Dynamic Island & Lock Screen Live Activity Manager (Zero App Groups!)

@MainActor
public final class PrismLiveActivityManager {
    public static let shared = PrismLiveActivityManager()

    #if canImport(ActivityKit)
    private var currentActivity: Activity<PrismLiveActivityAttributes>?
    private var currentTrackId: String?
    private var cachedCoverKey: String?
    private var cachedCoverJPEG: Data?
    private var lastUpdateDate: Date = .distantPast
    private var lastSentLyric: String?
    private var lastSentIsPlaying: Bool?
    private var coverCompressionTask: Task<Void, Never>?
    #endif

    private init() {}

    /// Extracts a vivid accent color hex (`0xRRGGBB`) from `PrismFlowMesh` for Dynamic Island tinting.
    public static func dominantAccentHex(from mesh: PrismFlowMesh) -> UInt32 {
        // Sample the middle-top & middle-bottom swatches and pick the most saturated luminous tone.
        guard mesh.rgb.count >= 18 else { return 0x8F8AE8 }
        var bestHex: UInt32 = 0x8F8AE8
        var bestScore: Float = -1
        for i in 0..<6 {
            let r = min(max(mesh.rgb[i * 3] / 255.0, 0), 1)
            let g = min(max(mesh.rgb[i * 3 + 1] / 255.0, 0), 1)
            let b = min(max(mesh.rgb[i * 3 + 2] / 255.0, 0), 1)
            let hi = max(r, max(g, b))
            let lo = min(r, min(g, b))
            let sat = hi > 0.001 ? (hi - lo) / hi : 0
            let lum = 0.213 * r + 0.715 * g + 0.072 * b
            let score = sat * 0.75 + (1.0 - abs(lum - 0.58)) * 0.25
            if score > bestScore {
                bestScore = score
                // Lift slightly so accent glows crisply on pure #000000 Dynamic Island obsidian
                let lift: Float = lum < 0.35 ? (0.48 / max(lum, 0.08)) : 1.0
                let nr = UInt32(min(max(Int((r * lift) * 255.0), 0), 255))
                let ng = UInt32(min(max(Int((g * lift) * 255.0), 0), 255))
                let nb = UInt32(min(max(Int((b * lift) * 255.0), 0), 255))
                bestHex = (nr << 16) | (ng << 8) | nb
            }
        }
        return bestHex
    }

    public func sync(
        enabled: Bool,
        track: PlaybackTrack?,
        isPlaying: Bool,
        artworkImage: UIImage?,
        artworkKey: String,
        accentHex: UInt32,
        lyricLine: String?,
        positionMs: Int64,
        durationMs: Int64,
        forceImmediate: Bool = false
    ) {
        #if canImport(ActivityKit)
        guard enabled, let track else {
            endAll()
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            return
        }

        let trackChanged = (currentTrackId != track.id)
        let playStateChanged = (lastSentIsPlaying != isPlaying)
        let lyricChanged = (lastSentLyric != lyricLine)

        // Never push redundant ActivityKit IPC when nothing meaningful changed (ProgressView(timerInterval:)
        // ticks natively on SpringBoard without needing 4s polling!).
        guard forceImmediate || trackChanged || playStateChanged || lyricChanged else {
            return
        }

        let now = Date()
        if !forceImmediate && !trackChanged && !playStateChanged && lyricChanged {
            if now.timeIntervalSince(lastUpdateDate) < 1.1 {
                return
            }
        }

        let compressedCover: Data? = (cachedCoverKey == artworkKey) ? cachedCoverJPEG : nil

        let contentState = PrismLiveActivityAttributes.ContentState(
            trackTitle: track.title.isEmpty ? PrismL10n.tr("未知曲目", "Unknown track") : track.title,
            artist: track.artist.isEmpty ? "PrismFlow" : track.artist,
            isPlaying: isPlaying,
            coverJPEGData: compressedCover,
            accentHex: accentHex,
            lyricLine: lyricLine,
            elapsedSeconds: Double(max(0, positionMs)) / 1000.0,
            durationSeconds: Double(max(0, durationMs)) / 1000.0,
            updatedAt: now
        )

        lastUpdateDate = now
        lastSentIsPlaying = isPlaying
        lastSentLyric = lyricLine

        if currentActivity == nil || trackChanged {
            startOrReplaceActivity(trackId: track.id, state: contentState)
        } else if let activity = currentActivity {
            let content = ActivityContent(state: contentState, staleDate: now.addingTimeInterval(300))
            Task {
                await activity.update(content)
            }
        }

        // Compress artwork strictly off-MainActor into <= maxCoverJPEGBytes JPEG keyed by exact artworkKey
        // so track skips or manual cover edits NEVER reuse a stale song's artwork!
        if let artworkImage, cachedCoverKey != artworkKey || cachedCoverJPEG == nil {
            let targetTrackId = track.id
            let targetKey = artworkKey
            coverCompressionTask?.cancel()
            coverCompressionTask = Task.detached(priority: .utility) { [weak self] in
                let jpeg = Self.compressForActivityKit(image: artworkImage)
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.currentTrackId == targetTrackId else { return }
                    self.cachedCoverKey = targetKey
                    self.cachedCoverJPEG = jpeg
                    if let jpeg, let activity = self.currentActivity {
                        let refreshed = PrismLiveActivityAttributes.ContentState(
                            trackTitle: contentState.trackTitle,
                            artist: contentState.artist,
                            isPlaying: self.lastSentIsPlaying ?? contentState.isPlaying,
                            coverJPEGData: jpeg,
                            accentHex: accentHex,
                            lyricLine: self.lastSentLyric ?? contentState.lyricLine,
                            elapsedSeconds: contentState.elapsedSeconds,
                            durationSeconds: contentState.durationSeconds,
                            updatedAt: contentState.updatedAt
                        )
                        let updatedContent = ActivityContent(state: refreshed, staleDate: Date().addingTimeInterval(300))
                        Task {
                            await activity.update(updatedContent)
                        }
                    }
                }
            }
        }
        #endif
    }

    public func endAll() {
        #if canImport(ActivityKit)
        coverCompressionTask?.cancel()
        coverCompressionTask = nil
        currentTrackId = nil
        cachedCoverKey = nil
        cachedCoverJPEG = nil
        lastSentIsPlaying = nil
        lastSentLyric = nil
        currentActivity = nil
        let existing = Activity<PrismLiveActivityAttributes>.activities
        guard !existing.isEmpty else { return }
        Task {
            for activity in existing {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        #endif
    }

    #if canImport(ActivityKit)
    private func startOrReplaceActivity(trackId: String, state: PrismLiveActivityAttributes.ContentState) {
        let staleActivities = Activity<PrismLiveActivityAttributes>.activities
        currentTrackId = trackId
        let attributes = PrismLiveActivityAttributes(trackId: trackId)
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(300))

        // Reuse the active Live Activity in-place when possible so the Dynamic Island morphs
        // smoothly on track change without tearing down and re-requesting a new Activity!
        if let existing = currentActivity ?? staleActivities.first, existing.activityState == .active {
            currentActivity = existing
            Task {
                await existing.update(content)
            }
            for extra in staleActivities where extra.id != existing.id {
                Task { await extra.end(nil, dismissalPolicy: .immediate) }
            }
            return
        }

        do {
            currentActivity = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
        } catch {
            currentActivity = nil
        }
    }

    /// Compresses a cover `UIImage` into a sharp mini JPEG strictly `<= maxCoverJPEGBytes` (2,400 bytes)
    /// so Base64-encoded ActivityKit JSON stays well under Apple's 4,096-byte hard ceiling with ZERO App Groups.
    private nonisolated static func compressForActivityKit(image: UIImage) -> Data? {
        let maxBytes = PrismLiveActivityAttributes.ContentState.maxCoverJPEGBytes
        let candidates: [(CGFloat, CGFloat)] = [
            (76, 0.46),
            (68, 0.40),
            (60, 0.34),
            (52, 0.28),
            (44, 0.22),
            (36, 0.20),
        ]
        for (side, quality) in candidates {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
            let resized = renderer.image { _ in
                let imgSize = image.size
                let scale = max(side / max(imgSize.width, 1), side / max(imgSize.height, 1))
                let drawW = imgSize.width * scale
                let drawH = imgSize.height * scale
                let origin = CGPoint(x: (side - drawW) * 0.5, y: (side - drawH) * 0.5)
                image.draw(in: CGRect(origin: origin, size: CGSize(width: drawW, height: drawH)))
            }
            if let data = resized.jpegData(compressionQuality: quality),
               !data.isEmpty,
               data.count <= maxBytes {
                return data
            }
        }
        return nil
    }
    #endif
}
