import Foundation

// MARK: - Public Home Repository (Staggered GitHub Raw/API Race + Weak-Network Stale Cache)

public enum PublicHomeFeedError: Error, Sendable {
    case issue(PublicHomeIssue)
}

public func classifyPublicHomeIssue(_ error: Error) -> PublicHomeIssue {
    if let feedErr = error as? PublicHomeFeedError, case let .issue(reason) = feedErr {
        return reason
    }
    if let netErr = error as? WeakNetworkError {
        switch netErr {
        case .timeout: return .timeout
        case .sizeExceeded: return .size
        case .httpStatus: return .http
        default: return .network
        }
    }
    if let urlErr = error as? URLError {
        switch urlErr.code {
        case .timedOut: return .timeout
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .secureConnectionFailed:
            return .tls
        default: return .network
        }
    }
    return .network
}

public func parsePublicHome(raw: String, language: String = "zh-Hans") throws -> PublicHomeFeed {
    guard let data = raw.data(using: .utf8),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw PublicHomeFeedError.issue(.format)
    }
    let schemaVersion = jsonInt(root["schemaVersion"])
    guard (1...8).contains(schemaVersion) else {
        throw PublicHomeFeedError.issue(.schema)
    }
    let hasTop = root["topPlaylist"] != nil && !(root["topPlaylist"] is NSNull)
    let hasSections = root["sections"] != nil && !(root["sections"] is NSNull)
    if (hasTop && !(root["topPlaylist"] is [String: Any])) ||
        (hasSections && !(root["sections"] is [Any])) ||
        (!root.keys.contains("topPlaylist") && !root.keys.contains("sections")) {
        throw PublicHomeFeedError.issue(.format)
    }

    func localizedText(_ obj: [String: Any], key: String) -> String {
        if let dict = obj[key] as? [String: Any] {
            let lang = jsonString(dict[language])
            if !lang.isEmpty { return lang }
            let zh = jsonString(dict["zh-Hans"])
            if !zh.isEmpty { return zh }
            return jsonString(dict["en-US"])
        }
        return jsonString(obj[key])
    }

    func parseSection(_ obj: [String: Any], limit: Int = 30) -> PublicHomeSection {
        let key = jsonString(obj["id"])
        let records = (obj["tracks"] as? [[String: Any]]) ?? []
        var tracks: [CatalogTrack] = []
        var seenIds = Set<String>()

        for (i, row) in records.prefix(limit).enumerated() {
            let title = jsonString(row["title"])
            guard !title.isEmpty else { continue }
            let provider: String? = {
                let raw = jsonString(row["audioProvider"])
                guard !raw.isEmpty else { return nil }
                let normalized = normalizeOnlineProvider(raw)
                return normalized == "online" ? nil : normalized
            }()
            let trackId: String? = {
                let tid = jsonStringOrNumber(row["providerTrackId"])
                return tid.isEmpty ? nil : tid
            }()
            let id = (trackId != nil && provider != nil) ? "\(provider!):\(trackId!)" : "editorial:\(key):\(i)"
            guard seenIds.insert(id).inserted else { continue }

            let rawAudio = jsonString(row["audioUrl"])
            let directAudius: String? = {
                guard let u = isValidHTTPSURL(rawAudio),
                      provider == "audius",
                      let tid = trackId,
                      tid.range(of: #"^[A-Za-z0-9]{1,32}$"#, options: .regularExpression) != nil,
                      u.host?.lowercased() == "api.audius.co",
                      u.path == "/v1/tracks/\(tid)/stream",
                      u.query == nil else { return nil }
                return u.absoluteString
            }()

            // Every online home track carries a resolvable playback URI (direct Audius HTTPS or online:// descriptor)
            // so tapping it resolves & plays on-demand via OnlinePlaybackResolver instead of dead-ending!
            let playbackUri: String?
            if let directAudius {
                playbackUri = directAudius
            } else if let provider, let trackId {
                playbackUri = "online://\(normalizeOnlineProvider(provider))/\(urlEncodeQueryComponent(trackId))"
            } else {
                playbackUri = "online://editorial/\(urlEncodeQueryComponent(id))"
            }

            let coverUri = normalizeOnlineMediaURL(jsonString(row["coverUrl"]))
            let isrc = {
                let s = jsonString(row["isrc"])
                return s.isEmpty ? nil : s
            }()

            tracks.append(CatalogTrack(
                id: id,
                title: title,
                artist: jsonString(row["artist"]),
                album: jsonString(row["album"]),
                durationMs: max(0, jsonInt64(row["durationMs"])),
                artworkUri: coverUri,
                playbackUri: playbackUri,
                provider: provider,
                providerTrackId: trackId,
                isrc: isrc,
                isLocal: false
            ))
        }

        return PublicHomeSection(
            id: key,
            title: localizedText(obj, key: "title"),
            subtitle: localizedText(obj, key: "subtitle"),
            tracks: tracks
        )
    }

    let rawSections = (root["sections"] as? [[String: Any]]) ?? []
    let cards = rawSections.prefix(25)
        .map { parseSection($0, limit: 30) }
        .filter { !$0.tracks.isEmpty }

    let trending: PublicHomeSection? = (root["topPlaylist"] as? [String: Any])
        .map { parseSection($0, limit: 100) }
        .flatMap { $0.tracks.isEmpty ? nil : $0 }

    let rawAlbums = (root["albumRecommendations"] as? [[String: Any]]) ?? []
    let albums: [PublicHomeAlbum] = rawAlbums.prefix(15).compactMap { row in
        let title = {
            let t = jsonString(row["title"])
            return t.isEmpty ? jsonString(row["name"]) : t
        }()
        guard !title.isEmpty else { return nil }
        let id = {
            let aid = jsonStringOrNumber(row["albumId"])
            return aid.isEmpty ? jsonStringOrNumber(row["id"]) : aid
        }()
        return PublicHomeAlbum(
            id: id,
            title: title,
            artist: jsonString(row["artist"]),
            coverUri: normalizeOnlineMediaURL(jsonString(row["coverUrl"]))
        )
    }

    return PublicHomeFeed(
        editionDate: jsonString(root["editionDate"]),
        trending: trending,
        channels: cards.filter { !$0.id.hasPrefix("style-") },
        explore: cards.filter { $0.id.hasPrefix("style-") },
        albums: albums
    )
}

public final class PublicHomeRepository: PublicHomeServiceProtocol, @unchecked Sendable {
    public static let shared = PublicHomeRepository()

    public static let jsDelivrCdnFeedURL = "https://cdn.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/home/latest_home.json"
    public static let jsDelivrFastlyFeedURL = "https://fastly.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/home/latest_home.json"
    public static let rawFeedURL = "https://raw.githubusercontent.com/shanbei2033/prismwave-hits/main/home/latest_home.json"
    public static let apiFeedURL = "https://api.github.com/repos/shanbei2033/prismwave-hits/contents/home/latest_home.json?ref=main"
    public static let maxBytes = 2 * 1024 * 1024

    /// Ordered Mainland-China-first mirror race: fast jsDelivr edges start at 0ms alongside staggered GitHub raw/API.
    public static let homeMirrorEndpoints: [(url: String, accept: String, staggerMs: UInt64)] = [
        (jsDelivrCdnFeedURL, "application/json, text/plain;q=0.8", 0),
        (jsDelivrFastlyFeedURL, "application/json, text/plain;q=0.8", 0),
        (rawFeedURL, "application/json, text/plain;q=0.8", 250),
        (apiFeedURL, "application/vnd.github.raw+json", 900)
    ]

    private let client: ChinaWeakNetworkClient
    private let dailyAlbumRepo: DailyAlbumRepository
    private let cacheFileURL: URL
    private let cacheLock = NSLock()

    public init(
        client: ChinaWeakNetworkClient = .shared,
        dailyAlbumRepo: DailyAlbumRepository = .shared,
        storageDirectory: URL? = nil
    ) {
        self.client = client
        self.dailyAlbumRepo = dailyAlbumRepo
        let base = storageDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.cacheFileURL = base.appendingPathComponent("public-home-v1.json")
    }

    /// Synchronous stale-while-revalidate disk cache lookup for instant cold-start Home rendering.
    public func cachedHomeFeedSync(language: String = "zh-Hans") -> PublicHomeFeed? {
        readCache(language: language)
    }

    public func loadHomeFeed(language: String = "zh-Hans", explicitlyRetried: Bool = false) async -> PublicHomeResult {
        if !client.connectivity.isOnline {
            if let cached = readCache(language: language) {
                return .loaded(data: cached, fromCache: true, issue: nil)
            }
            return .offline
        }

        let hasCache = readCache(language: language) != nil
        let budget = hasCache && !explicitlyRetried
            ? NetworkTimeoutBudget(connectMillis: 3_500, readMillis: 4_500, totalMillis: 7_500)
            : NetworkTimeoutBudget.publicHome

        do {
            let (freshBytes, parsed) = try await fetchFirstOfficialFeed(language: language, timeout: budget)
            if parsed.trending == nil && parsed.channels.isEmpty && parsed.explore.isEmpty {
                if let cached = readCache(language: language), cached.trending != nil {
                    return .loaded(data: cached, fromCache: true, issue: nil)
                }
                return .loaded(data: parsed, fromCache: false, issue: nil)
            }
            if parsed.trending == nil, let cached = readCache(language: language), let cachedTrending = cached.trending {
                let merged = PublicHomeFeed(
                    editionDate: parsed.editionDate,
                    trending: cachedTrending,
                    channels: parsed.channels,
                    explore: parsed.explore,
                    albums: parsed.albums
                )
                return .loaded(data: merged, fromCache: true, issue: nil)
            }
            writeCache(freshBytes)
            return .loaded(data: parsed, fromCache: false, issue: nil)
        } catch is CancellationError {
            return .unavailable(.timeout)
        } catch {
            let issue = classifyPublicHomeIssue(error)
            if let cached = readCache(language: language) {
                return .loaded(data: cached, fromCache: true, issue: issue)
            }
            return .unavailable(issue)
        }
    }

    public func loadDailyAlbum(candidates: [PublicHomeAlbum], online: Bool) async -> DailyAlbumEdition? {
        await dailyAlbumRepo.load(candidates: candidates, online: online)
    }

    private func fetchFirstOfficialFeed(language: String, timeout: NetworkTimeoutBudget) async throws -> (Data, PublicHomeFeed) {
        let endpoints = Self.homeMirrorEndpoints

        return try await withThrowingTaskGroup(of: Result<(Data, PublicHomeFeed), Error>.self) { group in
            for entry in endpoints {
                group.addTask { [self] in
                    if entry.staggerMs > 0 {
                        try? await Task.sleep(nanoseconds: entry.staggerMs * 1_000_000)
                    }
                    if Task.isCancelled { return .failure(CancellationError()) }
                    guard let url = URL(string: entry.url) else {
                        return .failure(PublicHomeFeedError.issue(.network))
                    }
                    do {
                        let response = try await self.client.get(
                            url: url,
                            headers: ["Accept": entry.accept],
                            timeout: timeout,
                            maxBytes: Self.maxBytes,
                            maxRetries: 0
                        )
                        if response.status != 200 {
                            return .failure(PublicHomeFeedError.issue(.http))
                        }
                        guard let text = String(data: response.data, encoding: .utf8) else {
                            return .failure(PublicHomeFeedError.issue(.format))
                        }
                        let feed = try parsePublicHome(raw: text, language: language)
                        return .success((response.data, feed))
                    } catch {
                        return .failure(error)
                    }
                }
            }

            var firstError: Error?
            for try await result in group {
                switch result {
                case .success(let pair):
                    group.cancelAll()
                    return pair
                case .failure(let err):
                    if !(err is CancellationError) && firstError == nil { firstError = err }
                }
            }
            throw firstError ?? PublicHomeFeedError.issue(.timeout)
        }
    }

    private func readCache(language: String) -> PublicHomeFeed? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let data = try? Data(contentsOf: cacheFileURL),
              data.count <= Self.maxBytes,
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return try? parsePublicHome(raw: text, language: language)
    }

    private func writeCache(_ data: Data) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let dir = cacheFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: cacheFileURL, options: .atomic)
    }
}
