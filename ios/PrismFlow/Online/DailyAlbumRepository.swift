import Foundation

// MARK: - Daily Album Repository (Asia/Shanghai Daily Rotation + Atomic Disk Cache)

public func shanghaiDateString(for date: Date = Date()) -> String {
    let tz = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = tz
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
}

public func isValidNetEaseNumericId(_ id: String) -> Bool {
    (1...19).contains(id.count) &&
        id.allSatisfy({ $0 >= "0" && $0 <= "9" }) &&
        id.contains(where: { $0 != "0" })
}

public func parseDailyAlbum(day: String, root: [String: Any]) -> DailyAlbumEdition? {
    guard let album = root["album"] as? [String: Any] else { return nil }
    let title = jsonString(album["name"])
    let id = jsonStringOrNumber(album["id"])
    guard !title.isEmpty, isValidNetEaseNumericId(id) else { return nil }
    let artist = jsonString((album["artist"] as? [String: Any])?["name"])
    guard !artist.isEmpty else { return nil }

    guard let songs = root["songs"] as? [[String: Any]],
          (3...100).contains(songs.count) else { return nil }
    let declaredSize = jsonInt(album["size"], default: songs.count)
    if declaredSize != songs.count { return nil }

    let rawCover = jsonString(album["picUrl"]).replacingOccurrences(of: "http://", with: "https://")
    let cover: String? = {
        guard let url = isValidHTTPSURL(rawCover),
              url.host?.lowercased().hasSuffix(".music.126.net") == true else { return nil }
        return url.absoluteString
    }()

    var tracks: [CatalogTrack] = []
    var seenIds = Set<String>()
    for row in songs {
        let songId = jsonStringOrNumber(row["id"])
        let name = jsonString(row["name"])
        guard isValidNetEaseNumericId(songId), !name.isEmpty else { return nil }
        let fullId = "netease:\(songId)"
        guard seenIds.insert(fullId).inserted else { return nil }

        let performers = (row["ar"] as? [[String: Any]]) ?? (row["artists"] as? [[String: Any]]) ?? []
        let credited = performers.map { jsonString($0["name"]) }.filter { !$0.isEmpty }.joined(separator: ", ")
        let durationMs = max(0, jsonInt64(row["dt"], default: jsonInt64(row["duration"])))

        tracks.append(CatalogTrack(
            id: fullId,
            title: name,
            artist: credited.isEmpty ? artist : credited,
            album: title,
            durationMs: durationMs,
            artworkUri: cover,
            playbackUri: "online://netease/\(songId)",
            provider: "netease",
            providerTrackId: songId,
            isLocal: false
        ))
    }

    return DailyAlbumEdition(
        day: day,
        album: PublicHomeAlbum(id: id, title: title, artist: artist, coverUri: cover),
        tracks: tracks
    )
}

public final class DailyAlbumRepository: @unchecked Sendable {
    public static let shared = DailyAlbumRepository()
    private static let maxBytes = 1024 * 1024

    private let client: ChinaWeakNetworkClient
    private let cacheFileURL: URL
    private let lock = NSLock()

    public init(client: ChinaWeakNetworkClient = .shared, storageDirectory: URL? = nil) {
        self.client = client
        let base = storageDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.cacheFileURL = base.appendingPathComponent("daily-album-native-v1.json")
    }

    public func load(candidates: [PublicHomeAlbum], online: Bool) async -> DailyAlbumEdition? {
        let (todayString, epochDay) = shanghaiDateInfo()
        let cached = readCache()
        if !online || cached?.day == todayString {
            return cached
        }

        let deadline = monotonicMillis() + 8_000
        let initialIds = deduplicatedOrdered(candidates.map(\.id).filter(isValidNetEaseNumericId))
        let ids: [String]
        if !initialIds.isEmpty {
            ids = initialIds
        } else if let discovered = await fetchNewAlbumIds(deadlineElapsedMs: deadline) {
            ids = discovered
        } else {
            return cached
        }

        guard !ids.isEmpty else { return cached }
        let startIndex = Int(((epochDay % Int64(ids.count)) + Int64(ids.count)) % Int64(ids.count))
        let rotated = Array(ids[startIndex...]) + Array(ids[..<startIndex])
        let ordered = rotated.sorted { lhs, rhs in
            let lSame = lhs == cached?.album.id
            let rSame = rhs == cached?.album.id
            return !lSame && rSame
        }

        for id in ordered.prefix(3) {
            if Task.isCancelled || monotonicMillis() >= deadline { break }
            guard let doc = await requestNetEaseJSON(path: "/api/v1/album/\(id)", deadlineElapsedMs: deadline),
                  let edition = parseDailyAlbum(day: todayString, root: doc),
                  edition.album.id == id else { continue }
            writeCache(day: todayString, dataObject: doc)
            return edition
        }
        return cached
    }

    private func fetchNewAlbumIds(deadlineElapsedMs: Int64) async -> [String]? {
        guard let root = await requestNetEaseJSON(path: "/api/discovery/newAlbum", deadlineElapsedMs: deadlineElapsedMs),
              let albums = root["albums"] as? [[String: Any]] else {
            return nil
        }
        return deduplicatedOrdered(
            albums.prefix(70).compactMap { row -> String? in
                guard jsonInt(row["size"]) >= 3 else { return nil }
                let id = jsonStringOrNumber(row["id"])
                return isValidNetEaseNumericId(id) ? id : nil
            }
        )
    }

    private func requestNetEaseJSON(path: String, deadlineElapsedMs: Int64) async -> [String: Any]? {
        guard let remaining = remainingOperationTimeout(deadlineElapsedMs: deadlineElapsedMs, nowElapsedMs: monotonicMillis()),
              let url = URL(string: "https://music.163.com\(path)") else {
            return nil
        }
        let budget = Int(min(remaining, 3_000))
        do {
            let response = try await client.get(
                url: url,
                headers: [
                    "Referer": "https://music.163.com/",
                    "Accept": "application/json"
                ],
                timeout: NetworkTimeoutBudget(connectMillis: budget, readMillis: budget, totalMillis: budget),
                maxBytes: Self.maxBytes,
                maxRetries: 0,
                deadlineElapsedMs: deadlineElapsedMs
            )
            guard response.status == 200 else { return nil }
            return try? JSONSerialization.jsonObject(with: response.data) as? [String: Any]
        } catch {
            return nil
        }
    }

    private func shanghaiDateInfo() -> (dayString: String, epochDay: Int64) {
        let now = Date()
        let tz = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!
        let dayString = shanghaiDateString(for: now)
        let localSeconds = Int64(now.timeIntervalSince1970) + Int64(tz.secondsFromGMT(for: now))
        return (dayString, localSeconds / 86_400)
    }

    private func readCache() -> DailyAlbumEdition? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: cacheFileURL),
              data.count <= Self.maxBytes,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let day = json["day"] as? String,
              let doc = json["data"] as? [String: Any] else {
            return nil
        }
        return parseDailyAlbum(day: day, root: doc)
    }

    private func writeCache(day: String, dataObject: [String: Any]) {
        lock.lock()
        defer { lock.unlock() }
        let wrapper: [String: Any] = ["day": day, "data": dataObject]
        guard let bytes = try? JSONSerialization.data(withJSONObject: wrapper) else { return }
        let dir = cacheFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? bytes.write(to: cacheFileURL, options: .atomic)
    }
}
