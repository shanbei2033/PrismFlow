import Foundation

// MARK: - Public Multi-Source Search Repository (NetEase + QQ + GDStudio + Audius, All Directly Playable)

public enum PublicSource: String, CaseIterable, Sendable {
    case netease
    case qq
    case audius
    case gdstudio
}

public enum PublicSearchIssue: String, Sendable, Equatable {
    case signInRequired
    case accessDenied
    case rateLimited
    case networkOrProtocol
}

public struct PublicSearchResult: Sendable {
    public let tracks: [CatalogTrack]
    public let failures: [PublicSource: PublicSearchIssue]

    public init(tracks: [CatalogTrack] = [], failures: [PublicSource: PublicSearchIssue] = [:]) {
        self.tracks = tracks
        self.failures = failures
    }
}

public func parsePublicSearchResponse(
    source: PublicSource,
    status: Int,
    data: Data
) -> PublicSearchResult {
    func issue(for code: Int) -> PublicSearchIssue {
        switch code {
        case 301, 401: return .signInRequired
        case 403: return .accessDenied
        case 429: return .rateLimited
        default: return .networkOrProtocol
        }
    }
    guard (200...299).contains(status) else {
        return PublicSearchResult(failures: [source: issue(for: status)])
    }
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        OnlineLookupDiagnostics.shared.record(OnlineLookupDiagnostic(
            provider: source.rawValue, status: status, parse: "invalid", failure: .parse
        ))
        return PublicSearchResult(failures: [source: .networkOrProtocol])
    }
    if source == .netease && jsonInt(json["code"]) != 200 {
        return PublicSearchResult(failures: [source: issue(for: jsonInt(json["code"]))])
    }
    if source == .qq && jsonInt(json["code"], default: -1) != 0 {
        return PublicSearchResult(failures: [source: issue(for: jsonInt(json["code"], default: -1))])
    }

    let rawRows: [[String: Any]]
    switch source {
    case .audius:
        rawRows = (json["data"] as? [[String: Any]]) ?? []
    case .netease:
        rawRows = ((json["result"] as? [String: Any])?["songs"] as? [[String: Any]]) ?? []
    case .qq:
        rawRows = (((json["data"] as? [String: Any])?["song"] as? [String: Any])?["itemlist"] as? [[String: Any]]) ?? []
    case .gdstudio:
        rawRows = []
    }

    var tracks: [CatalogTrack] = []
    for row in rawRows.prefix(25) {
        switch source {
        case .qq:
            let mid = jsonString(row["mid"])
            let name = jsonString(row["name"])
            guard mid.range(of: #"^[A-Za-z0-9]{1,32}$"#, options: .regularExpression) != nil,
                  !name.isEmpty else { continue }
            let albumRaw = jsonString(row["albumname"])
            let albumName = !albumRaw.isEmpty ? albumRaw : jsonString(row["album"])
            let albumMid = [row["album_mid"], row["albummid"], row["albumMid"]]
                .map(jsonString)
                .first(where: { !$0.isEmpty })
            let artwork = albumMid.map { "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(urlEncodeQueryComponent($0)).jpg" }
            let intervalSec = jsonDouble(row["interval"]) ?? 0
            tracks.append(CatalogTrack(
                id: "qq:\(mid)",
                title: name,
                artist: jsonString(row["singer"]),
                album: albumName,
                durationMs: intervalSec > 0 ? Int64(intervalSec * 1000.0) : 0,
                artworkUri: artwork,
                playbackUri: "online://qq/\(mid)",
                provider: "qq",
                providerTrackId: mid,
                isLocal: false,
                sourceLabel: "QQ 音乐"
            ))

        case .netease:
            let id = jsonStringOrNumber(row["id"])
            let title = jsonString(row["name"])
            guard isValidNetEaseNumericId(id), !title.isEmpty else { continue }
            let artists = (row["ar"] as? [[String: Any]]) ?? (row["artists"] as? [[String: Any]]) ?? []
            let artistName = artists.map { jsonString($0["name"]) }.filter { !$0.isEmpty }.joined(separator: ", ")
            let albumObj = (row["al"] as? [String: Any]) ?? (row["album"] as? [String: Any])
            let albumName = jsonString(albumObj?["name"])
            let rawArt = jsonString(albumObj?["picUrl"])
            let artwork: String? = {
                guard let normalized = normalizeOnlineMediaURL(rawArt) else { return nil }
                if normalized.hasSuffix("/18686200114669622.jpg") || normalized.hasSuffix("/5639395138885805.jpg") {
                    return nil
                }
                return normalized
            }()
            let durationMs = max(0, jsonInt64(row["dt"], default: jsonInt64(row["duration"])))

            tracks.append(CatalogTrack(
                id: "netease:\(id)",
                title: title,
                artist: artistName,
                album: albumName,
                durationMs: durationMs,
                artworkUri: artwork,
                playbackUri: "online://netease/\(id)",
                provider: "netease",
                providerTrackId: id,
                isLocal: false,
                sourceLabel: "网易云音乐"
            ))

        case .audius:
            let id = jsonString(row["id"])
            let title = jsonString(row["title"])
            guard id.range(of: #"^[A-Za-z0-9]{1,32}$"#, options: .regularExpression) != nil,
                  !title.isEmpty else { continue }
            let artist = jsonString((row["user"] as? [String: Any])?["name"])
            let isStreamable = jsonBool(row["is_streamable"]) &&
                !jsonBool(row["is_stream_gated"], default: true) &&
                !jsonBool(row["is_unlisted"], default: true) &&
                !jsonBool(row["is_delete"]) &&
                !jsonBool(row["is_scheduled_release"]) &&
                jsonBool((row["access"] as? [String: Any])?["stream"])
            let streamUrl = isStreamable ? "https://api.audius.co/v1/tracks/\(id)/stream" : "online://audius/\(id)"
            let rawArt = jsonString((row["artwork"] as? [String: Any])?["480x480"]).replacingOccurrences(of: "http://", with: "https://")
            let artwork = isValidHTTPSURL(rawArt)?.absoluteString
            let durationMs = min(max(0, jsonInt64(row["duration"])), 86_400) * 1_000

            tracks.append(CatalogTrack(
                id: "audius:\(id)",
                title: title,
                artist: artist,
                album: "",
                durationMs: durationMs,
                artworkUri: artwork,
                playbackUri: streamUrl,
                provider: "audius",
                providerTrackId: id,
                isLocal: false,
                sourceLabel: "Audius"
            ))

        case .gdstudio:
            break
        }
    }

    OnlineLookupDiagnostics.shared.record(OnlineLookupDiagnostic(
        provider: source.rawValue,
        status: status,
        parse: "valid",
        failure: tracks.isEmpty ? .noMatch : .none
    ))
    return PublicSearchResult(tracks: tracks)
}

/// Prioritizes verified NetEase tracks at the top of online search results when the user has an authenticated NetEase VIP account.
public func prioritizeSearchTracks(_ tracks: [CatalogTrack], preferNetEaseVip: Bool) -> [CatalogTrack] {
    guard preferNetEaseVip else { return tracks }
    var netEaseDirect: [CatalogTrack] = []
    var others: [CatalogTrack] = []
    netEaseDirect.reserveCapacity(tracks.count)
    others.reserveCapacity(tracks.count)
    for track in tracks {
        if normalizeOnlineProvider(track.provider) == "netease" && !(track.providerTrackId ?? "").isEmpty {
            netEaseDirect.append(track)
        } else {
            others.append(track)
        }
    }
    return netEaseDirect + others
}

public final class PublicSearchRepository: OnlineSearchServiceProtocol, @unchecked Sendable {
    public static let shared = PublicSearchRepository()

    private let client: ChinaWeakNetworkClient
    private let gdStudio: GDStudioClient
    private let directProviders: DirectChinaProviders
    private let playbackResolver: OnlinePlaybackResolverProtocol
    private let qualityProvider: @Sendable () -> OnlineQualityPreference
    private let netEaseVipProvider: @Sendable () -> Bool

    public init(
        client: ChinaWeakNetworkClient = .shared,
        gdStudio: GDStudioClient = .shared,
        directProviders: DirectChinaProviders = .shared,
        playbackResolver: OnlinePlaybackResolverProtocol = OnlinePlaybackResolver.shared,
        qualityProvider: @escaping @Sendable () -> OnlineQualityPreference = { .high320 },
        netEaseVipProvider: @escaping @Sendable () -> Bool = { NetEaseAccountService.shared.isVipAuthenticated }
    ) {
        self.client = client
        self.gdStudio = gdStudio
        self.directProviders = directProviders
        self.playbackResolver = playbackResolver
        self.qualityProvider = qualityProvider
        self.netEaseVipProvider = netEaseVipProvider
    }

    // MARK: - OnlineSearchServiceProtocol

    public func searchTracks(query: String) async -> [CatalogTrack] {
        await search(query: query, debounceMs: 0).tracks
    }

    public func resolvePlayback(for track: CatalogTrack) async -> ProviderPlaybackResult {
        if let resolution = await playbackResolver.resolve(track: track, quality: qualityProvider()) {
            return .ready(mediaUri: resolution.playbackUrl, headers: resolution.headers)
        }
        return client.connectivity.isOnline ? .failed(.unavailable) : .failed(.network)
    }

    /// Progressive streaming search: yields merged, deduplicated results the instant EACH source finishes
    /// (NetEase ~180ms, QQ ~180ms, GDStudio ~250ms) — never blocks UI display waiting on slow overseas Audius!
    public func searchStreaming(query: String, debounceMs: Int64 = 120) -> AsyncStream<[CatalogTrack]> {
        AsyncStream { continuation in
            let task = Task { [self] in
                defer { continuation.finish() }
                let trimmed = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
                guard !trimmed.isEmpty, OnlineMaterialsPolicy.isEnabled() else {
                    continuation.yield([])
                    return
                }
                if debounceMs > 0 {
                    let clamped = min(debounceMs, 500)
                    try? await Task.sleep(nanoseconds: UInt64(clamped) * 1_000_000)
                    if Task.isCancelled { return }
                }

                let encoded = urlEncodeQueryComponent(trimmed)
                let audiusDegraded = await client.circuitBreaker.isDegraded(host: "api.audius.co")

                var directSources: [(PublicSource, String, [String: String], NetworkTimeoutBudget)] = [
                    (.netease, "https://music.163.com/api/cloudsearch/pc?s=\(encoded)&type=1&limit=15", ["Referer": "https://music.163.com/", "Accept": "application/json"], .publicSearch),
                    (.qq, "https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg?key=\(encoded)&format=json", ["Referer": "https://y.qq.com/", "Accept": "application/json"], .publicSearch)
                ]
                if !audiusDegraded {
                    directSources.append((.audius, "https://api.audius.co/v1/tracks/search?query=\(encoded)&limit=15&app_name=PrismWave", ["Accept": "application/json"], .audiusSearch))
                }

                await withTaskGroup(of: PublicSearchResult.self) { group in
                    for (source, endpoint, headers, budget) in directSources {
                        group.addTask { [self] in
                            guard let url = URL(string: endpoint) else {
                                return PublicSearchResult(failures: [source: .networkOrProtocol])
                            }
                            do {
                                let response = try await self.client.get(
                                    url: url,
                                    headers: headers,
                                    timeout: budget,
                                    maxBytes: 1_048_576,
                                    maxRetries: 0
                                )
                                return parsePublicSearchResponse(source: source, status: response.status, data: response.data)
                            } catch is CancellationError {
                                return PublicSearchResult()
                            } catch {
                                return PublicSearchResult(failures: [source: .networkOrProtocol])
                            }
                        }
                    }

                    for directProvider in ["kuwo", "migu"] {
                        group.addTask { [directProviders] in
                            let hits = await directProviders.search(provider: directProvider, query: trimmed, timeout: .publicSearch)
                            return PublicSearchResult(tracks: hits.map { $0.toCatalogTrack() })
                        }
                    }

                    for gdSrc in ["netease", "kuwo", "joox"] {
                        group.addTask { [gdStudio] in
                            let hits = await gdStudio.searchSingleSource(source: gdSrc, query: trimmed, count: 8, lane: .playback)
                            return PublicSearchResult(tracks: hits.map { $0.toCatalogTrack() })
                        }
                    }

                    let preferNetEaseVip = self.netEaseVipProvider()
                    var allTracks: [CatalogTrack] = []
                    var seenIds = Set<String>()
                    for await batch in group {
                        if Task.isCancelled { break }
                        var added = false
                        for track in batch.tracks where seenIds.insert(track.id).inserted {
                            allTracks.append(track)
                            added = true
                        }
                        if added {
                            continuation.yield(prioritizeSearchTracks(allTracks, preferNetEaseVip: preferNetEaseVip))
                        }
                    }
                    if allTracks.isEmpty && !Task.isCancelled {
                        continuation.yield([])
                    }
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func search(query: String, debounceMs: Int64 = 120) async -> PublicSearchResult {
        let trimmed = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        guard !trimmed.isEmpty, OnlineMaterialsPolicy.isEnabled() else {
            return PublicSearchResult()
        }
        if debounceMs > 0 {
            let clamped = min(debounceMs, 500)
            try? await Task.sleep(nanoseconds: UInt64(clamped) * 1_000_000)
            if Task.isCancelled { return PublicSearchResult() }
        }

        let encoded = urlEncodeQueryComponent(trimmed)
        let audiusDegraded = await client.circuitBreaker.isDegraded(host: "api.audius.co")

        var directSources: [(PublicSource, String, [String: String], NetworkTimeoutBudget)] = [
            (.netease, "https://music.163.com/api/cloudsearch/pc?s=\(encoded)&type=1&limit=15", ["Referer": "https://music.163.com/", "Accept": "application/json"], .publicSearch),
            (.qq, "https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg?key=\(encoded)&format=json", ["Referer": "https://y.qq.com/", "Accept": "application/json"], .publicSearch)
        ]
        if !audiusDegraded {
            directSources.append((.audius, "https://api.audius.co/v1/tracks/search?query=\(encoded)&limit=15&app_name=PrismWave", ["Accept": "application/json"], .audiusSearch))
        }

        return await withTaskGroup(of: PublicSearchResult.self) { group in
            for (source, endpoint, headers, budget) in directSources {
                group.addTask { [self] in
                    guard let url = URL(string: endpoint) else {
                        return PublicSearchResult(failures: [source: .networkOrProtocol])
                    }
                    do {
                        let response = try await self.client.get(
                            url: url,
                            headers: headers,
                            timeout: budget,
                            maxBytes: 1_048_576,
                            maxRetries: 0
                        )
                        return parsePublicSearchResponse(source: source, status: response.status, data: response.data)
                    } catch is CancellationError {
                        return PublicSearchResult()
                    } catch {
                        return PublicSearchResult(failures: [source: .networkOrProtocol])
                    }
                }
            }

            for directProvider in ["kuwo", "migu"] {
                group.addTask { [directProviders] in
                    let hits = await directProviders.search(provider: directProvider, query: trimmed, timeout: .publicSearch)
                    return PublicSearchResult(tracks: hits.map { $0.toCatalogTrack() })
                }
            }

            // Stream each GDStudio search source independently on the playback lane so user search never queues behind Home covers.
            for gdSrc in ["netease", "kuwo", "joox"] {
                group.addTask { [gdStudio] in
                    let hits = await gdStudio.searchSingleSource(source: gdSrc, query: trimmed, count: 8, lane: .playback)
                    return PublicSearchResult(tracks: hits.map { $0.toCatalogTrack() })
                }
            }

            let preferNetEaseVip = self.netEaseVipProvider()
            var allTracks: [CatalogTrack] = []
            var seenIds = Set<String>()
            var allFailures: [PublicSource: PublicSearchIssue] = [:]

            for await batch in group {
                for track in batch.tracks where seenIds.insert(track.id).inserted {
                    allTracks.append(track)
                }
                for (k, v) in batch.failures {
                    allFailures[k] = v
                }
            }
            return PublicSearchResult(
                tracks: prioritizeSearchTracks(allTracks, preferNetEaseVip: preferNetEaseVip),
                failures: allFailures
            )
        }
    }
}
