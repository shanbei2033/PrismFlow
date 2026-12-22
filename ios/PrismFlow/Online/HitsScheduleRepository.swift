import Foundation

// MARK: - HITS Schedule Parser & Weak-Network Resilient Repository

public enum HitsScheduleError: Error, Sendable {
    case invalidManifest
    case invalidSchedule
    case fetchFailed
}

public enum PrismRadioCatalogError: Error, Sendable, Equatable {
    case emptyPayload
    case payloadTooLarge
    case invalidUTF8
    case invalidJSON
    case unsupportedSchemaVersion(Int)
    case unsupportedAlgorithm(String)
    case insufficientChannels(Int)
    case duplicateChannelId(String)
    case insufficientTracks(Int)
    case invalidTrack(String)
    case forbiddenAudiusTrack(String)
    case duplicateTrackId(String)
}

private final class ActiveRadioEngineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: PrismRadioCatalogEngine

    init(_ initial: PrismRadioCatalogEngine) {
        self.engine = initial
    }

    func get() -> PrismRadioCatalogEngine {
        lock.lock()
        defer { lock.unlock() }
        return engine
    }

    func set(_ next: PrismRadioCatalogEngine) {
        lock.lock()
        engine = next
        lock.unlock()
    }
}

private let hitsJsDelivrCdnRoot = "https://cdn.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/"
private let hitsJsDelivrFastlyRoot = "https://fastly.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/"
private let hitsRawRoot = "https://raw.githubusercontent.com/shanbei2033/prismwave-hits/main/"
private let hitsApiRoot = "https://api.github.com/repos/shanbei2033/prismwave-hits/contents/"
private let hitsMaxBytes = 4 * 1024 * 1024

private func parseISO8601Date(_ raw: String) -> Date? {
    let f1 = ISO8601DateFormatter()
    f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f1.date(from: raw) { return d }
    let f2 = ISO8601DateFormatter()
    f2.formatOptions = [.withInternetDateTime]
    return f2.date(from: raw)
}

public func parseHitsSchedule(raw: String) throws -> HitsSchedule {
    let clean = raw.hasPrefix("\u{FEFF}") ? String(raw.dropFirst()) : raw
    guard let data = clean.data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw HitsScheduleError.invalidSchedule
    }
    let dateString = jsonString(json["edition_date"])
    guard dateString.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else {
        throw HitsScheduleError.invalidSchedule
    }

    func parseWindow(_ obj: [String: Any]) -> HitsWindow? {
        guard let start = parseISO8601Date(jsonString(obj["start_at"])),
              let end = parseISO8601Date(jsonString(obj["end_at"])),
              end > start else {
            return nil
        }
        return HitsWindow(start: start, end: end)
    }

    let rawTracks = (json["tracks"] as? [[String: Any]]) ?? []
    let programs: [HitsProgram] = rawTracks.compactMap { item in
        let id = jsonString(item["station_track_id"])
        let title = jsonString(item["title"])
        let artist = jsonString(item["artist"])
        guard !id.isEmpty, !title.isEmpty, !artist.isEmpty,
              let window = parseWindow(item) else {
            return nil
        }
        let provider = {
            let p = jsonString(item["audio_provider"])
            return p.isEmpty ? "HITS" : p
        }()
        let explicitURL = normalizeAudioStreamURL(jsonString(item["audio_url"]))
        let providerTrackId = jsonStringOrNumber(item["provider_track_id"])
        let validAudiusId = providerTrackId.range(of: #"^[A-Za-z0-9_-]{1,64}$"#, options: .regularExpression) != nil
            ? providerTrackId : nil
        let normalizedProvider = normalizeOnlineProvider(provider)
        let audioURL: String?
        if let explicitURL {
            audioURL = explicitURL
        } else if normalizedProvider == "audius", let aid = validAudiusId {
            audioURL = "https://api.audius.co/v1/tracks/\(aid)/stream"
        } else if !providerTrackId.isEmpty && normalizedProvider != "online" {
            // Virtual descriptor resolved on-demand via OnlinePlaybackResolver so HITS tracks stay playable!
            audioURL = "online://\(normalizedProvider)/\(urlEncodeQueryComponent(providerTrackId))"
        } else {
            // Editorial virtual descriptor resolved cross-platform by (title, artist) so HITS never dead-ends!
            audioURL = "online://editorial/\(urlEncodeQueryComponent(id))"
        }

        let coverURL = normalizeOnlineMediaURL(jsonString(item["cover_url"]))
        return HitsProgram(
            id: id,
            title: title,
            artist: artist,
            album: jsonString(item["album"]),
            provider: provider,
            audioUrl: audioURL,
            coverUrl: coverURL,
            window: window,
            durationMs: max(0, jsonInt64(item["duration_ms"]))
        )
    }.sorted { $0.window.start < $1.window.start }

    let offAir = ((json["off_air_windows"] as? [[String: Any]]) ?? []).compactMap(parseWindow)
    return HitsSchedule(dateString: dateString, programs: programs, offAir: offAir)
}

public func utcDateString(for date: Date) -> String {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
}

public func beijingDateString(for date: Date) -> String {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
}

// MARK: - Cross-Platform `prism-radio-v1` Deterministic PRNG, Catalog Engine & Auto-Skip Policy

/// Bit-exact SplitMix64 PRNG seeded by FNV-1a 64-bit hash of UTF-8 `"{channelId}:{YYYY-MM-DD}"`.
/// Produces identical sequences across iOS (Swift), Android (Kotlin), and Windows (C#).
public struct PrismRadioSplitMix64: Sendable {
    public static let fnv1aOffsetBasis: UInt64 = 0xCBF2_9CE4_8422_2325
    public static let fnv1aPrime: UInt64 = 0x0000_0100_0000_01B3

    public var state: UInt64

    public init(seed: UInt64) {
        self.state = seed
    }

    public static func fnv1a64(_ text: String) -> UInt64 {
        var hash: UInt64 = fnv1aOffsetBasis
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* fnv1aPrime
        }
        return hash
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    public mutating func nextIndex(upperBound: Int) -> Int {
        guard upperBound > 1 else { return 0 }
        return Int(next() % UInt64(upperBound))
    }

    public mutating func shuffled<T>(_ elements: [T]) -> [T] {
        guard elements.count > 1 else { return elements }
        var copy = elements
        for i in stride(from: copy.count - 1, through: 1, by: -1) {
            let j = nextIndex(upperBound: i + 1)
            if i != j {
                copy.swapAt(i, j)
            }
        }
        return copy
    }
}

/// Pure, `Sendable` Radio failure policy: failure auto-skip is explicitly disabled so Radio stays on the
/// scheduled live slot, surfaces a clear error with manual Retry, and advances strictly on natural rollover.
public enum PrismRadioSkipPolicy: Sendable {
    public static let autoSkipOnFailureEnabled: Bool = false
    public static let maxConsecutiveSkips: Int = 0

    /// Concise localized error surfaced when the current scheduled live Radio track cannot resolve or play.
    public static var trackUnavailableErrorMessage: String {
        PrismL10n.tr(
            "当前曲目暂无可用音源，可点击重试或等待下一首节目",
            "Track unavailable — tap Retry or wait for the next program"
        )
    }

    /// Always returns `nil` while `autoSkipOnFailureEnabled == false` so failed live Radio slots NEVER
    /// auto-jump to subsequent tracks in the schedule.
    public static func nextPlayableProgram(
        after current: HitsProgram,
        in programs: [HitsProgram],
        failedIds: Set<String>,
        consecutiveSkips: Int,
        maxSkips: Int = maxConsecutiveSkips
    ) -> HitsProgram? {
        guard autoSkipOnFailureEnabled, consecutiveSkips < maxSkips, programs.count > 1 else {
            return nil
        }
        let startIdx = programs.firstIndex(where: { $0.id == current.id }) ?? 0
        for offset in 1..<programs.count {
            let idx = (startIdx + offset) % programs.count
            let candidate = programs[idx]
            if candidate.id != current.id,
               !failedIds.contains(candidate.id),
               let audio = candidate.audioUrl,
               !audio.isEmpty {
                return candidate
            }
        }
        return nil
    }
}

/// Pure, zero-network `PRISM-RADIO-V1` 24-hour curated FM schedule generator.
public final class PrismRadioCatalogEngine: Sendable {
    public static let requiredSchemaVersion: Int = 1
    public static let requiredScheduleAlgorithm: String = "prism-radio-v1"
    public static let minRequiredChannels: Int = 4
    public static let minRequiredTracks: Int = 50
    public static let maxCloudCatalogBytes: Int = 2 * 1024 * 1024
    public static let cloudCacheDirectoryName: String = "PrismRadio"
    public static let cloudCacheFileName: String = "radio-catalog-v1.json"

    private static let activeEngineBox = ActiveRadioEngineBox(PrismRadioCatalogEngine.loadBootEngine())

    /// Instant & synchronous cold-start active engine (cloud disk cache -> bundled JSON -> minimal fallback).
    public static var active: PrismRadioCatalogEngine {
        activeEngineBox.get()
    }

    /// Backwards-compatible alias for `active`. Always reflects the latest hot-swapped engine.
    public static var shared: PrismRadioCatalogEngine {
        activeEngineBox.get()
    }

    public static func setActive(_ engine: PrismRadioCatalogEngine) {
        activeEngineBox.set(engine)
    }

    public static let beijingTimeZoneOffsetSeconds: Int = 8 * 3600
    public static let minProgramDurationMs: Int64 = 180_000
    public static let artistSpacingWindow: Int = 3
    private static let dayDurationMs: Int64 = 86_400_000

    public let catalog: PrismRadioCatalog
    public let loadedFromBundle: Bool
    public let loadedFromCloudCache: Bool

    public init(
        catalog: PrismRadioCatalog,
        loadedFromBundle: Bool = false,
        loadedFromCloudCache: Bool = false
    ) {
        self.catalog = catalog
        self.loadedFromBundle = loadedFromBundle
        self.loadedFromCloudCache = loadedFromCloudCache
    }

    public static func defaultCloudCacheURL() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent(cloudCacheDirectoryName, isDirectory: true)
            .appendingPathComponent(cloudCacheFileName)
    }

    public static func stripUTF8BOM(_ data: Data) -> Data {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return Data(data.dropFirst(3))
        }
        return data
    }

    /// Strictly parses and validates a `radio-catalog-v1.json` payload before caching or hot-swapping.
    /// Rejects malformed, oversized (> 2 MB), wrong-schema, under-populated (< 4 channels / < 50 tracks),
    /// duplicate-ID, or `audius`-containing payloads.
    public static func parse(
        data: Data,
        loadedFromCloudCache: Bool = false
    ) throws -> PrismRadioCatalogEngine {
        guard !data.isEmpty else {
            throw PrismRadioCatalogError.emptyPayload
        }
        guard data.count <= maxCloudCatalogBytes else {
            throw PrismRadioCatalogError.payloadTooLarge
        }
        let cleanData = stripUTF8BOM(data)
        guard !cleanData.isEmpty else {
            throw PrismRadioCatalogError.emptyPayload
        }
        guard String(data: cleanData, encoding: .utf8) != nil else {
            throw PrismRadioCatalogError.invalidUTF8
        }

        let decoded: PrismRadioCatalog
        do {
            decoded = try JSONDecoder().decode(PrismRadioCatalog.self, from: cleanData)
        } catch {
            throw PrismRadioCatalogError.invalidJSON
        }

        guard decoded.schemaVersion == requiredSchemaVersion else {
            throw PrismRadioCatalogError.unsupportedSchemaVersion(decoded.schemaVersion)
        }
        guard decoded.scheduleAlgorithm == requiredScheduleAlgorithm else {
            throw PrismRadioCatalogError.unsupportedAlgorithm(decoded.scheduleAlgorithm)
        }
        guard decoded.channels.count >= minRequiredChannels else {
            throw PrismRadioCatalogError.insufficientChannels(decoded.channels.count)
        }

        var seenChannelIds = Set<String>()
        for channel in decoded.channels {
            let id = channel.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else {
                throw PrismRadioCatalogError.insufficientChannels(decoded.channels.count)
            }
            guard seenChannelIds.insert(id).inserted else {
                throw PrismRadioCatalogError.duplicateChannelId(id)
            }
        }

        guard decoded.tracks.count >= minRequiredTracks else {
            throw PrismRadioCatalogError.insufficientTracks(decoded.tracks.count)
        }

        var seenTrackIds = Set<String>()
        seenTrackIds.reserveCapacity(decoded.tracks.count)
        for track in decoded.tracks {
            let id = track.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !title.isEmpty, !artist.isEmpty, track.durationMs > 0 else {
                throw PrismRadioCatalogError.invalidTrack(id)
            }
            let lowerId = id.lowercased()
            if lowerId.contains("audius") || lowerId.contains("http://") || lowerId.contains("https://") {
                throw PrismRadioCatalogError.forbiddenAudiusTrack(id)
            }
            guard seenTrackIds.insert(id).inserted else {
                throw PrismRadioCatalogError.duplicateTrackId(id)
            }
        }

        return PrismRadioCatalogEngine(
            catalog: decoded,
            loadedFromBundle: false,
            loadedFromCloudCache: loadedFromCloudCache
        )
    }

    public static func loadFromDiskCache(at url: URL? = nil) -> PrismRadioCatalogEngine? {
        let targetURL = url ?? defaultCloudCacheURL()
        guard let values = try? targetURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize,
              size > 0,
              size <= maxCloudCatalogBytes,
              let data = try? Data(contentsOf: targetURL) else {
            return nil
        }
        return try? parse(data: data, loadedFromCloudCache: true)
    }

    /// Cold-start boot priority:
    /// (a) Valid cached cloud `Caches/PrismRadio/radio-catalog-v1.json` ->
    /// (b) Bundled `radio-catalog-v1.json` ->
    /// (c) Embedded minimal fallback.
    public static func loadBootEngine(
        cacheURL: URL? = nil,
        bundles: [Bundle]? = nil
    ) -> PrismRadioCatalogEngine {
        if let cached = loadFromDiskCache(at: cacheURL) {
            return cached
        }
        return loadFromBundle(bundles: bundles)
    }

    public static func loadFromBundle(bundles: [Bundle]? = nil) -> PrismRadioCatalogEngine {
        let searchBundles = bundles ?? [Bundle.main, Bundle(for: HitsScheduleRepository.self)]
        let decoder = JSONDecoder()
        for bundle in searchBundles {
            let candidateURLs: [URL] = [
                bundle.url(forResource: "radio-catalog-v1", withExtension: "json"),
                bundle.url(forResource: "radio-catalog-v1", withExtension: "json", subdirectory: "Resources"),
            ].compactMap { $0 }
            for url in candidateURLs {
                if let rawData = try? Data(contentsOf: url) {
                    let cleanData = stripUTF8BOM(rawData)
                    if let decoded = try? decoder.decode(PrismRadioCatalog.self, from: cleanData),
                       !decoded.channels.isEmpty,
                       !decoded.tracks.isEmpty {
                        return PrismRadioCatalogEngine(
                            catalog: decoded,
                            loadedFromBundle: true,
                            loadedFromCloudCache: false
                        )
                    }
                }
            }
        }
        return PrismRadioCatalogEngine(
            catalog: emergencyFallbackCatalog,
            loadedFromBundle: false,
            loadedFromCloudCache: false
        )
    }

    public var channels: [PrismRadioChannel] {
        catalog.channels
    }

    public func canonicalChannelId(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty, catalog.channels.contains(where: { $0.id == trimmed }) {
            return trimmed
        }
        if catalog.channels.contains(where: { $0.id == PrismRadioCatalog.defaultChannelId }) {
            return PrismRadioCatalog.defaultChannelId
        }
        return catalog.channels.first?.id ?? PrismRadioCatalog.defaultChannelId
    }

    public func channel(for id: String) -> PrismRadioChannel {
        let canonical = canonicalChannelId(id)
        if let found = catalog.channels.first(where: { $0.id == canonical }) {
            return found
        }
        return Self.emergencyFallbackCatalog.channels[0]
    }

    public func daypart(at date: Date) -> PrismRadioDaypart {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: Self.beijingTimeZoneOffsetSeconds)!
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let minutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        return PrismRadioDaypart.from(beijingMinutesOfDay: minutes)
    }

    public func daypartLabel(
        for channelId: String,
        at date: Date = Date(),
        language: PrismAppLanguage = PrismL10n.resolvedLanguage
    ) -> String? {
        guard channel(for: channelId).usesDayparts else { return nil }
        return daypart(at: date).localizedLabel(for: language)
    }

    /// Generates the deterministic 24-hour Beijing (`UTC+8`) schedule for `channelId` on `date`,
    /// bit-exact with `shared/radio/PRISM-RADIO-V1-SPEC.md` §3 across iOS, Android, and Windows.
    public func generateSchedule(
        channelId rawChannelId: String = PrismRadioCatalog.defaultChannelId,
        date: Date = Date()
    ) -> HitsSchedule {
        let dateString = beijingDateString(for: date)
        return generateSchedule(channelId: rawChannelId, beijingDate: dateString)
    }

    public func generateSchedule(
        channelId rawChannelId: String,
        beijingDate dateString: String
    ) -> HitsSchedule {
        let activeChannel = channel(for: rawChannelId)
        let channelId = activeChannel.id
        let dayStart = Self.beijingDayStart(forBeijingDate: dateString)

        let channelPool = catalog.tracks.filter { $0.channels.contains(channelId) }
        let basePool = channelPool.isEmpty ? catalog.tracks : channelPool
        guard !basePool.isEmpty else {
            return HitsSchedule(
                dateString: dateString,
                programs: [],
                offAir: [],
                timeZoneOffsetSeconds: Self.beijingTimeZoneOffsetSeconds
            )
        }

        var daypartPools: [String: [PrismRadioCatalogTrack]] = [:]
        if activeChannel.usesDayparts {
            for dp in PrismRadioDaypart.allCases {
                let matching = basePool.filter { $0.dayparts.contains(dp.rawValue) }
                daypartPools[dp.rawValue] = matching.isEmpty ? basePool : matching
            }
        }

        let seed = PrismRadioSplitMix64.fnv1a64("\(channelId):\(dateString)")
        var rng = PrismRadioSplitMix64(seed: seed)
        var queues: [String: [PrismRadioCatalogTrack]] = [:]
        var recentArtists: [String] = []
        recentArtists.reserveCapacity(Self.artistSpacingWindow + 1)
        var lastTrackId: String?

        var programs: [HitsProgram] = []
        programs.reserveCapacity(360)
        var cursorMs: Int64 = 0
        var slot = 0

        func normalizedArtist(_ artist: String) -> String {
            artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }

        func pickNextTrack(
            from queue: inout [PrismRadioCatalogTrack],
            pool: [PrismRadioCatalogTrack]
        ) -> PrismRadioCatalogTrack {
            if queue.isEmpty {
                queue.append(contentsOf: rng.shuffled(pool))
            }

            func findMatch(windowLen: Int) -> Int? {
                let start = windowLen > 0 ? max(0, recentArtists.count - windowLen) : recentArtists.count
                for idx in 0..<queue.count {
                    let candidate = queue[idx]
                    if candidate.id == lastTrackId { continue }
                    let artistKey = normalizedArtist(candidate.artist)
                    var collision = false
                    if start < recentArtists.count {
                        for r in start..<recentArtists.count {
                            if recentArtists[r] == artistKey {
                                collision = true
                                break
                            }
                        }
                    }
                    if !collision {
                        return idx
                    }
                }
                return nil
            }

            var match = findMatch(windowLen: Self.artistSpacingWindow)
            if match == nil && queue.count < pool.count {
                queue.append(contentsOf: rng.shuffled(pool))
                match = findMatch(windowLen: Self.artistSpacingWindow)
            }
            if let match {
                return queue.remove(at: match)
            }
            for w in stride(from: Self.artistSpacingWindow - 1, through: 0, by: -1) {
                if let relaxed = findMatch(windowLen: w) {
                    return queue.remove(at: relaxed)
                }
            }
            return queue.removeFirst()
        }

        while cursorMs < Self.dayDurationMs {
            slot += 1
            let dp = PrismRadioDaypart.from(beijingMinutesOfDay: Int(cursorMs / 60_000))
            let poolKey = activeChannel.usesDayparts ? dp.rawValue : "all"
            let pool = activeChannel.usesDayparts ? (daypartPools[dp.rawValue] ?? basePool) : basePool

            var queue: [PrismRadioCatalogTrack]
            if let existing = queues[poolKey] {
                queue = existing
            } else {
                queue = rng.shuffled(pool)
            }

            let track = pickNextTrack(from: &queue, pool: pool)
            queues[poolKey] = queue

            let durationMs = max(track.durationMs, Self.minProgramDurationMs)
            let endMs = min(cursorMs + durationMs, Self.dayDurationMs)
            let start = dayStart.addingTimeInterval(Double(cursorMs) / 1000.0)
            let end = dayStart.addingTimeInterval(Double(endMs) / 1000.0)
            let slotString = String(format: "%03d", slot)

            programs.append(
                HitsProgram(
                    id: "\(channelId):\(dateString):\(slotString):\(track.id)",
                    title: track.title,
                    artist: track.artist,
                    album: track.album,
                    provider: "PRISM-FM",
                    audioUrl: "online://radio/\(channelId)/\(track.id)",
                    coverUrl: nil,
                    window: HitsWindow(start: start, end: end),
                    durationMs: durationMs
                )
            )

            recentArtists.append(normalizedArtist(track.artist))
            if recentArtists.count > Self.artistSpacingWindow {
                recentArtists.removeFirst()
            }
            lastTrackId = track.id
            cursorMs = endMs
        }

        return HitsSchedule(
            dateString: dateString,
            programs: programs,
            offAir: [],
            timeZoneOffsetSeconds: Self.beijingTimeZoneOffsetSeconds
        )
    }

    private static func beijingDayStart(forBeijingDate dateString: String) -> Date {
        let parts = dateString.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return Date() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: beijingTimeZoneOffsetSeconds)!
        return calendar.date(from: DateComponents(
            timeZone: calendar.timeZone,
            year: parts[0],
            month: parts[1],
            day: parts[2],
            hour: 0,
            minute: 0,
            second: 0
        )) ?? Date()
    }

    /// Minimal built-in fallback used ONLY if `radio-catalog-v1.json` is unavailable in an isolated test harness.
    public static let emergencyFallbackCatalog = PrismRadioCatalog(
        schemaVersion: 1,
        scheduleAlgorithm: "prism-radio-v1",
        timezone: "Asia/Shanghai",
        channels: [
            PrismRadioChannel(
                id: "curated-fm",
                nameZhHans: "精选综合 FM",
                nameZhHant: "精選綜合 FM",
                nameEn: "Curated FM",
                taglineZhHans: "随北京时间变换早午晚与深夜氛围",
                taglineZhHant: "隨北京時間變換早午晚與深夜氛圍",
                taglineEn: "Daypart-curated vibes all day long",
                usesDayparts: true
            ),
            PrismRadioChannel(
                id: "cpop-fm",
                nameZhHans: "华语金曲 FM",
                nameZhHant: "華語金曲 FM",
                nameEn: "Mandopop & Cantopop FM",
                taglineZhHans: "高口碑耐听华语与港乐经典",
                taglineZhHant: "高口碑耐聽華語與港樂經典",
                taglineEn: "Timeless Mandopop & Cantopop classics",
                usesDayparts: false
            ),
            PrismRadioChannel(
                id: "western-fm",
                nameZhHans: "欧美流行 FM",
                nameZhHant: "歐美流行 FM",
                nameEn: "Global Pop & Classics FM",
                taglineZhHans: "高辨识度欧美流行与经典热单",
                taglineZhHant: "高辨識度歐美流行與經典熱單",
                taglineEn: "Iconic global pop & timeless hits",
                usesDayparts: false
            ),
            PrismRadioChannel(
                id: "night-citypop-fm",
                nameZhHans: "深夜微醺 FM",
                nameZhHant: "深夜微醺 FM",
                nameEn: "Late Night & CityPop FM",
                taglineZhHans: "CityPop、日系精选与深夜 R&B 氛围",
                taglineZhHant: "CityPop、日系精選與深夜 R&B 氛圍",
                taglineEn: "CityPop, J-Pop gems & late-night R&B",
                usesDayparts: false
            ),
        ],
        tracks: [
            PrismRadioCatalogTrack(id: "fallback-eason-ten-years", title: "十年", artist: "陈奕迅", album: "黑白灰", durationMs: 205_000, channels: ["cpop-fm", "curated-fm"], dayparts: ["morning", "afternoon", "evening"]),
            PrismRadioCatalogTrack(id: "fallback-jay-qingtian", title: "晴天", artist: "周杰伦", album: "叶惠美", durationMs: 269_000, channels: ["cpop-fm", "curated-fm"], dayparts: ["morning", "afternoon"]),
            PrismRadioCatalogTrack(id: "fallback-faye-hongdou", title: "红豆", artist: "王菲", album: "唱游", durationMs: 255_000, channels: ["cpop-fm", "curated-fm"], dayparts: ["evening", "latenight"]),
            PrismRadioCatalogTrack(id: "fallback-khalil-love", title: "爱爱爱", artist: "方大同", album: "爱爱爱", durationMs: 213_000, channels: ["cpop-fm", "curated-fm"], dayparts: ["afternoon", "evening", "latenight"]),
            PrismRadioCatalogTrack(id: "fallback-weeknd-blinding", title: "Blinding Lights", artist: "The Weeknd", album: "After Hours", durationMs: 200_000, channels: ["western-fm", "curated-fm"], dayparts: ["afternoon", "evening"]),
            PrismRadioCatalogTrack(id: "fallback-daft-getlucky", title: "Get Lucky", artist: "Daft Punk", album: "Random Access Memories", durationMs: 248_000, channels: ["western-fm", "curated-fm"], dayparts: ["morning", "afternoon"]),
            PrismRadioCatalogTrack(id: "fallback-frank-pinkwhite", title: "Pink + White", artist: "Frank Ocean", album: "Blonde", durationMs: 184_000, channels: ["western-fm", "night-citypop-fm", "curated-fm"], dayparts: ["evening", "latenight"]),
            PrismRadioCatalogTrack(id: "fallback-mariya-plastic", title: "Plastic Love", artist: "竹内まりや", album: "VARIETY", durationMs: 293_000, channels: ["night-citypop-fm", "curated-fm"], dayparts: ["evening", "latenight"]),
            PrismRadioCatalogTrack(id: "fallback-utada-firstlove", title: "First Love", artist: "宇多田ヒカル", album: "First Love", durationMs: 258_000, channels: ["night-citypop-fm", "curated-fm"], dayparts: ["morning", "latenight"]),
            PrismRadioCatalogTrack(id: "fallback-coldplay-yellow", title: "Yellow", artist: "Coldplay", album: "Parachutes", durationMs: 266_000, channels: ["western-fm", "curated-fm"], dayparts: ["morning", "evening"]),
        ]
    )
}

public final class HitsScheduleRepository: HitsRadioServiceProtocol, @unchecked Sendable {
    public static let shared = HitsScheduleRepository(syncGlobalActive: true)

    public static let radioCatalogPath = "radio/radio-catalog-v1.json"
    public static let cloudCatalogMaxBytes = PrismRadioCatalogEngine.maxCloudCatalogBytes
    public static let defaultCloudCatalogTTLSeconds: TimeInterval = 6 * 3600

    /// China-fast CDN ladder for `radio/radio-catalog-v1.json` (same mirror order as Home Trends).
    public static let radioCatalogMirrorEndpoints: [(url: String, accept: String, staggerMs: UInt64)] = [
        (hitsJsDelivrCdnRoot + radioCatalogPath, "application/json, text/plain;q=0.8", 0),
        (hitsJsDelivrFastlyRoot + radioCatalogPath, "application/json, text/plain;q=0.8", 0),
        (hitsRawRoot + radioCatalogPath, "application/json, text/plain;q=0.8", 250)
    ]

    private static let cloudCatalogRaceTimeoutSeconds: TimeInterval = 5.0
    private static let cloudCatalogRequestTimeout = NetworkTimeoutBudget(
        connectMillis: 2_500,
        readMillis: 4_000,
        totalMillis: 5_000
    )

    private enum CloudCatalogRaceOutcome: Sendable {
        case success(Data, PrismRadioCatalogEngine)
        case failure
        case timeout
    }

    public var catalogEngine: PrismRadioCatalogEngine {
        engineBox.get()
    }

    /// True when this repository serves the curated `PRISM-RADIO-V1` catalog rather than a legacy custom schedule fetcher.
    public var usesCuratedRadioCatalog: Bool {
        customFetch == nil
    }

    private let engineBox: ActiveRadioEngineBox
    private let syncGlobalActive: Bool
    private let client: ChinaWeakNetworkClient
    private let cacheFileURL: URL
    private let cloudCatalogCacheURL: URL
    private let cloudCatalogTTLSeconds: TimeInterval
    private let cacheLock = NSLock()
    private let cloudStateLock = NSLock()
    private var lastCloudRefreshAt: Date?
    private var inFlightCloudRefresh: Task<Bool, Never>?
    private var scheduleCache: [String: HitsSchedule] = [:]
    private let customFetch: (@Sendable (String) async throws -> String)?
    private let customCloudFetch: (@Sendable (URL) async throws -> Data)?
    private let nowProvider: @Sendable () -> Date

    public convenience init(
        client: ChinaWeakNetworkClient = .shared,
        storageDirectory: URL? = nil,
        fetch: (@Sendable (String) async throws -> String)? = nil,
        catalogEngine: PrismRadioCatalogEngine? = nil,
        cloudCatalogCacheURL: URL? = nil,
        cloudFetch: (@Sendable (URL) async throws -> Data)? = nil,
        cloudCatalogTTLSeconds: TimeInterval = HitsScheduleRepository.defaultCloudCatalogTTLSeconds,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            client: client,
            storageDirectory: storageDirectory,
            fetch: fetch,
            catalogEngine: catalogEngine,
            cloudCatalogCacheURL: cloudCatalogCacheURL,
            cloudFetch: cloudFetch,
            cloudCatalogTTLSeconds: cloudCatalogTTLSeconds,
            nowProvider: nowProvider,
            syncGlobalActive: false
        )
    }

    private init(
        client: ChinaWeakNetworkClient = .shared,
        storageDirectory: URL? = nil,
        fetch: (@Sendable (String) async throws -> String)? = nil,
        catalogEngine: PrismRadioCatalogEngine? = nil,
        cloudCatalogCacheURL: URL? = nil,
        cloudFetch: (@Sendable (URL) async throws -> Data)? = nil,
        cloudCatalogTTLSeconds: TimeInterval = HitsScheduleRepository.defaultCloudCatalogTTLSeconds,
        nowProvider: @escaping @Sendable () -> Date = { Date() },
        syncGlobalActive: Bool
    ) {
        self.client = client
        self.customFetch = fetch
        self.customCloudFetch = cloudFetch
        self.syncGlobalActive = syncGlobalActive
        self.cloudCatalogTTLSeconds = max(0, cloudCatalogTTLSeconds)
        self.nowProvider = nowProvider

        let base = storageDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.cacheFileURL = base.appendingPathComponent("hits-schedule-cache-v1.json")

        let resolvedCloudCacheURL = cloudCatalogCacheURL ?? PrismRadioCatalogEngine.defaultCloudCacheURL()
        self.cloudCatalogCacheURL = resolvedCloudCacheURL

        let bootEngine: PrismRadioCatalogEngine
        if let explicitEngine = catalogEngine {
            bootEngine = explicitEngine
        } else if syncGlobalActive {
            bootEngine = PrismRadioCatalogEngine.active
        } else if cloudCatalogCacheURL != nil {
            bootEngine = PrismRadioCatalogEngine.loadBootEngine(cacheURL: resolvedCloudCacheURL)
        } else {
            bootEngine = PrismRadioCatalogEngine.active
        }
        self.engineBox = ActiveRadioEngineBox(bootEngine)

        if bootEngine.loadedFromCloudCache,
           let values = try? resolvedCloudCacheURL.resourceValues(forKeys: [.contentModificationDateKey]),
           let modifiedAt = values.contentModificationDate,
           modifiedAt <= nowProvider() {
            self.lastCloudRefreshAt = modifiedAt
        }
    }

    public static func hitsMirrorEndpoints(for path: String) -> [(url: String, accept: String, staggerMs: UInt64)] {
        [
            (hitsJsDelivrCdnRoot + path, "application/json", 0),
            (hitsJsDelivrFastlyRoot + path, "application/json", 0),
            (hitsRawRoot + path, "application/json", 250),
            (hitsApiRoot + path + "?ref=main", "application/vnd.github.raw+json", 900)
        ]
    }

    public func cachedScheduleSync() -> HitsSchedule? {
        readCachedSchedule()
    }

    // MARK: - Cloud-First + Local-Fallback Catalog Sync (`shanbei2033/prismwave-hits`)

    /// Races the 3 China-fast endpoints for `radio/radio-catalog-v1.json` (`<= 5s`, `<= 2 MB`),
    /// strictly validates the payload via `PrismRadioCatalogEngine.parse(data:)`, atomically persists
    /// clean UTF-8 JSON to `Caches/PrismRadio/radio-catalog-v1.json`, hot-swaps the active engine,
    /// and clears the schedule cache. Deduplicates concurrent calls and respects a 6-hour TTL unless `force == true`.
    @discardableResult
    public func refreshCloudCatalogIfNeeded(force: Bool = false) async -> Bool {
        guard let task = beginOrJoinCloudRefresh(force: force) else {
            return false
        }
        return await task.value
    }

    /// Launches a non-blocking background cloud catalog refresh without delaying Frame 0 schedule reads.
    public func triggerBackgroundCloudCatalogRefresh(force: Bool = false) {
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            _ = await self.refreshCloudCatalogIfNeeded(force: force)
        }
    }

    private func beginOrJoinCloudRefresh(force: Bool) -> Task<Bool, Never>? {
        cloudStateLock.lock()
        defer { cloudStateLock.unlock() }
        if let existing = inFlightCloudRefresh {
            return existing
        }
        if !force,
           let last = lastCloudRefreshAt,
           nowProvider().timeIntervalSince(last) < cloudCatalogTTLSeconds {
            return nil
        }
        let task = Task<Bool, Never> { [self] in
            await self.performCloudCatalogRefresh()
        }
        inFlightCloudRefresh = task
        return task
    }

    private func finishCloudRefresh(success: Bool, completedAt: Date) {
        cloudStateLock.lock()
        if success {
            lastCloudRefreshAt = completedAt
        }
        inFlightCloudRefresh = nil
        cloudStateLock.unlock()
    }

    private func applyHotSwappedEngine(_ engine: PrismRadioCatalogEngine) {
        engineBox.set(engine)
        if syncGlobalActive {
            PrismRadioCatalogEngine.setActive(engine)
        }
        clearScheduleCache()
    }

    private func clearScheduleCache() {
        cloudStateLock.lock()
        scheduleCache.removeAll()
        cloudStateLock.unlock()
    }

    private func cachedOrGeneratedSchedule(channelId: String, date: Date) -> HitsSchedule {
        let engine = engineBox.get()
        let canonicalChannel = engine.canonicalChannelId(channelId)
        let dateKey = beijingDateString(for: date)
        let cacheKey = "\(canonicalChannel)|\(dateKey)"

        cloudStateLock.lock()
        if let cached = scheduleCache[cacheKey] {
            cloudStateLock.unlock()
            return cached
        }
        cloudStateLock.unlock()

        let generated = engine.generateSchedule(channelId: canonicalChannel, beijingDate: dateKey)

        // Only cache if the engine did not hot-swap while generating.
        if engineBox.get() === engine {
            cloudStateLock.lock()
            if engineBox.get() === engine {
                if scheduleCache.count >= 16 {
                    scheduleCache.removeAll(keepingCapacity: true)
                }
                scheduleCache[cacheKey] = generated
            }
            cloudStateLock.unlock()
        }
        return generated
    }

    private func writeCloudCatalogCacheAtomically(_ cleanUTF8Data: Data) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let dir = cloudCatalogCacheURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try cleanUTF8Data.write(to: cloudCatalogCacheURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func performCloudCatalogRefresh() async -> Bool {
        var didUpdate = false
        defer {
            finishCloudRefresh(success: didUpdate, completedAt: nowProvider())
        }

        if customCloudFetch == nil {
            guard OnlineMaterialsPolicy.isEnabled(), client.connectivity.isOnline else {
                return false
            }
        }

        guard let (cleanData, parsedEngine) = await raceCloudCatalogEndpoints() else {
            return false
        }

        guard writeCloudCatalogCacheAtomically(cleanData) else {
            return false
        }

        applyHotSwappedEngine(parsedEngine)
        didUpdate = true
        return true
    }

    private func raceCloudCatalogEndpoints() async -> (Data, PrismRadioCatalogEngine)? {
        let endpoints = Self.radioCatalogMirrorEndpoints
        let timeoutNanos = UInt64(Self.cloudCatalogRaceTimeoutSeconds * 1_000_000_000)
        let deadlineMs = monotonicMillis() + Int64(Self.cloudCatalogRaceTimeoutSeconds * 1_000)

        return await withTaskGroup(of: CloudCatalogRaceOutcome.self) { group in
            for entry in endpoints {
                group.addTask { [self] in
                    if entry.staggerMs > 0 {
                        try? await Task.sleep(nanoseconds: entry.staggerMs * 1_000_000)
                    }
                    if Task.isCancelled { return .failure }
                    guard let url = URL(string: entry.url) else { return .failure }
                    do {
                        let rawData: Data
                        if let customCloudFetch = self.customCloudFetch {
                            rawData = try await customCloudFetch(url)
                        } else {
                            let response = try await self.client.get(
                                url: url,
                                headers: ["Accept": entry.accept],
                                timeout: Self.cloudCatalogRequestTimeout,
                                maxBytes: Self.cloudCatalogMaxBytes,
                                maxRetries: 0,
                                deadlineElapsedMs: deadlineMs
                            )
                            guard response.status == 200 else {
                                return .failure
                            }
                            rawData = response.data
                        }
                        let cleanData = PrismRadioCatalogEngine.stripUTF8BOM(rawData)
                        let engine = try PrismRadioCatalogEngine.parse(data: cleanData, loadedFromCloudCache: true)
                        return .success(cleanData, engine)
                    } catch {
                        return .failure
                    }
                }
            }

            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNanos)
                return .timeout
            }

            var failedCount = 0
            for await outcome in group {
                switch outcome {
                case .success(let data, let engine):
                    group.cancelAll()
                    return (data, engine)
                case .timeout:
                    group.cancelAll()
                    return nil
                case .failure:
                    failedCount += 1
                    if failedCount >= endpoints.count {
                        group.cancelAll()
                        return nil
                    }
                }
            }
            return nil
        }
    }

    // MARK: - Curated 4-Channel PRISM-RADIO-V1 Schedule (`0ms` Instant Generation)

    public func fetchSchedule(
        channelId: String,
        date: Date = Date(),
        forceRefresh: Bool = false
    ) async -> HitsSchedule? {
        if forceRefresh {
            _ = await refreshCloudCatalogIfNeeded(force: true)
            return cachedOrGeneratedSchedule(channelId: channelId, date: date)
        }
        let schedule = cachedOrGeneratedSchedule(channelId: channelId, date: date)
        triggerBackgroundCloudCatalogRefresh(force: false)
        return schedule
    }

    public func fetchLatestSchedule(
        channelId: String = PrismRadioCatalog.defaultChannelId,
        date: Date = Date(),
        forceRefresh: Bool = false
    ) async -> HitsSchedule? {
        await fetchSchedule(channelId: channelId, date: date, forceRefresh: forceRefresh)
    }

    // MARK: - HitsRadioServiceProtocol

    public func fetchSchedule(forceRefresh: Bool = false) async -> HitsSchedule? {
        if customFetch == nil {
            let schedule = cachedOrGeneratedSchedule(
                channelId: PrismRadioCatalog.defaultChannelId,
                date: nowProvider()
            )
            triggerBackgroundCloudCatalogRefresh(force: forceRefresh)
            return schedule
        }
        if !forceRefresh, let cached = readCachedSchedule(), cached.dateString == utcDateString(for: Date()) {
            return cached
        }
        do {
            return try await load(now: Date())
        } catch {
            // Stale-cache resilience for China weak networks.
            return readCachedSchedule()
        }
    }

    public func load(now: Date = Date()) async throws -> HitsSchedule {
        let today = utcDateString(for: now)
        do {
            let schedule = try await loadDate(today)
            return schedule
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Fall back to latest.json manifest pointing to active edition date.
        }

        let rawManifest = try await fetchResource(path: "latest.json")
        let manifestText = rawManifest.hasPrefix("\u{FEFF}") ? String(rawManifest.dropFirst()) : rawManifest
        guard let mData = manifestText.data(using: .utf8),
              let manifest = try? JSONSerialization.jsonObject(with: mData) as? [String: Any] else {
            throw HitsScheduleError.invalidManifest
        }
        let activeDate = jsonString(manifest["active_edition_date"])
        let scheduleURL = jsonString(manifest["schedule_url"])
        guard activeDate.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
              scheduleURL == "\(hitsRawRoot)schedules/\(activeDate).json" else {
            throw HitsScheduleError.invalidManifest
        }
        if activeDate == today {
            throw HitsScheduleError.fetchFailed
        }
        return try await loadDate(activeDate)
    }

    private func loadDate(_ dateString: String) async throws -> HitsSchedule {
        let body = try await fetchResource(path: "schedules/\(dateString).json")
        let schedule = try parseHitsSchedule(raw: body)
        guard schedule.dateString == dateString else {
            throw HitsScheduleError.invalidSchedule
        }
        writeCachedRaw(body)
        return schedule
    }

    private func fetchResource(path: String) async throws -> String {
        if let customFetch {
            return try await customFetch(path)
        }
        guard path == "latest.json" ||
            path.range(of: #"^schedules/\d{4}-\d{2}-\d{2}\.json$"#, options: .regularExpression) != nil else {
            throw HitsScheduleError.invalidSchedule
        }

        let endpoints = Self.hitsMirrorEndpoints(for: path)

        return try await withThrowingTaskGroup(of: Result<String, Error>.self) { group in
            for entry in endpoints {
                group.addTask { [self] in
                    if entry.staggerMs > 0 {
                        try? await Task.sleep(nanoseconds: entry.staggerMs * 1_000_000)
                    }
                    if Task.isCancelled { return .failure(CancellationError()) }
                    guard let url = URL(string: entry.url) else { return .failure(HitsScheduleError.fetchFailed) }
                    do {
                        let response = try await self.client.get(
                            url: url,
                            headers: ["Accept": entry.accept],
                            timeout: .hitsSchedule,
                            maxBytes: hitsMaxBytes,
                            maxRetries: 0
                        )
                        guard response.status == 200,
                              let text = String(data: response.data, encoding: .utf8) else {
                            return .failure(HitsScheduleError.fetchFailed)
                        }
                        let clean = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
                        guard let d = clean.data(using: .utf8),
                              let json = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                            return .failure(HitsScheduleError.invalidSchedule)
                        }
                        if path == "latest.json" {
                            let ed = jsonString(json["active_edition_date"])
                            guard jsonString(json["schedule_url"]) == "\(hitsRawRoot)schedules/\(ed).json" else {
                                return .failure(HitsScheduleError.invalidManifest)
                            }
                        } else {
                            let ed = jsonString(json["edition_date"])
                            guard path == "schedules/\(ed).json",
                                  json["tracks"] is [Any],
                                  jsonInt(json["schema_version"], default: 1) == 1 else {
                                return .failure(HitsScheduleError.invalidSchedule)
                            }
                        }
                        return .success(text)
                    } catch {
                        return .failure(error)
                    }
                }
            }

            var firstError: Error?
            for try await result in group {
                switch result {
                case .success(let body):
                    group.cancelAll()
                    return body
                case .failure(let err):
                    if firstError == nil { firstError = err }
                }
            }
            throw firstError ?? HitsScheduleError.fetchFailed
        }
    }

    private func readCachedSchedule() -> HitsSchedule? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let data = try? Data(contentsOf: cacheFileURL),
              data.count <= hitsMaxBytes,
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return try? parseHitsSchedule(raw: text)
    }

    private func writeCachedRaw(_ text: String) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let data = text.data(using: .utf8) else { return }
        let dir = cacheFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: cacheFileURL, options: .atomic)
    }
}

// MARK: - HitsSession Pure Coordinator (1:1 Port of Android HitsSession)

public final class HitsSession<PriorState> {
    private let snapshot: () -> PriorState
    private let playAtOffset: (HitsProgram, Int64) -> Void
    private let pauseStation: () -> Void
    private let restorePrior: (PriorState) -> Void

    private var saved: PriorState?
    private var currentSlot: String?
    private var playingSlot: String?
    private var failedSlot: String?

    public var isActive: Bool { saved != nil }

    public init(
        snapshot: @escaping () -> PriorState,
        playAtOffset: @escaping (HitsProgram, Int64) -> Void,
        pauseStation: @escaping () -> Void,
        restorePrior: @escaping (PriorState) -> Void
    ) {
        self.snapshot = snapshot
        self.playAtOffset = playAtOffset
        self.pauseStation = pauseStation
        self.restorePrior = restorePrior
    }

    @discardableResult
    public func start(schedule: HitsSchedule, now: Date) -> HitsPosition {
        if !isActive { saved = snapshot() }
        return tick(schedule: schedule, now: now)
    }

    @discardableResult
    public func tick(schedule: HitsSchedule, now: Date) -> HitsPosition {
        let position = schedule.position(at: now)
        if !isActive { return position }
        let program = position.current
        let slot = program.map { "\($0.id):\($0.window.start.timeIntervalSince1970)" }
        if slot != currentSlot {
            failedSlot = nil
            currentSlot = slot
        }
        if let slot, slot == failedSlot {
            return HitsPosition(
                status: .playbackFailed,
                current: position.current,
                next: position.next,
                elapsedMs: position.elapsedMs
            )
        }
        if let program, let slot, position.status == .live {
            if playingSlot != slot {
                playingSlot = slot
                playAtOffset(program, position.elapsedMs)
                if slot == failedSlot {
                    return HitsPosition(
                        status: .playbackFailed,
                        current: position.current,
                        next: position.next,
                        elapsedMs: position.elapsedMs
                    )
                }
            }
        } else if playingSlot != nil {
            playingSlot = nil
            pauseStation()
        }
        return position
    }

    public func playbackFailed() {
        guard isActive, playingSlot != nil else { return }
        failedSlot = playingSlot
        playingSlot = nil
        pauseStation()
    }

    @discardableResult
    public func retry(schedule: HitsSchedule, now: Date) -> HitsPosition {
        failedSlot = nil
        playingSlot = nil
        return tick(schedule: schedule, now: now)
    }

    public func stop() {
        guard let prior = saved else { return }
        saved = nil
        currentSlot = nil
        playingSlot = nil
        failedSlot = nil
        restorePrior(prior)
    }
}
