import Foundation

// MARK: - HITS Schedule Parser & Weak-Network Resilient Repository

public enum HitsScheduleError: Error, Sendable {
    case invalidManifest
    case invalidSchedule
    case fetchFailed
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

public final class HitsScheduleRepository: HitsRadioServiceProtocol, @unchecked Sendable {
    public static let shared = HitsScheduleRepository()

    private let client: ChinaWeakNetworkClient
    private let cacheFileURL: URL
    private let cacheLock = NSLock()
    private let customFetch: (@Sendable (String) async throws -> String)?

    public init(
        client: ChinaWeakNetworkClient = .shared,
        storageDirectory: URL? = nil,
        fetch: (@Sendable (String) async throws -> String)? = nil
    ) {
        self.client = client
        self.customFetch = fetch
        let base = storageDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.cacheFileURL = base.appendingPathComponent("hits-schedule-cache-v1.json")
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

    // MARK: - HitsRadioServiceProtocol

    public func fetchSchedule(forceRefresh: Bool = false) async -> HitsSchedule? {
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
