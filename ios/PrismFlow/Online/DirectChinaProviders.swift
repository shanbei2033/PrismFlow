import Foundation

// MARK: - Direct Native Mainland China Platform Models & Pure Parsers (Desktop PrismWave Parity)

public struct DirectChinaTrack: Equatable, Hashable, Sendable {
    public let provider: String
    public let id: String
    public let title: String
    public let artist: String
    public let album: String
    public let durationMs: Int64
    public let coverUrl: String?
    public let directAudioUrl: String?
    public let mediaMid: String?

    public init(
        provider: String,
        id: String,
        title: String,
        artist: String,
        album: String = "",
        durationMs: Int64 = 0,
        coverUrl: String? = nil,
        directAudioUrl: String? = nil,
        mediaMid: String? = nil
    ) {
        self.provider = provider
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = max(0, durationMs)
        self.coverUrl = coverUrl
        self.directAudioUrl = directAudioUrl
        self.mediaMid = mediaMid
    }

    public func toCatalogTrack() -> CatalogTrack {
        let label: String
        switch normalizeOnlineProvider(provider) {
        case "netease": label = "网易云音乐"
        case "qq": label = "QQ 音乐"
        case "kuwo": label = "酷我音乐"
        case "migu": label = "咪咕音乐"
        case "kugou": label = "酷狗音乐"
        default: label = provider.uppercased()
        }
        return CatalogTrack(
            id: "\(provider):\(id)",
            title: title,
            artist: artist,
            album: album,
            durationMs: durationMs,
            artworkUri: coverUrl,
            playbackUri: directAudioUrl ?? "online://\(normalizeOnlineProvider(provider))/\(urlEncodeQueryComponent(id))",
            provider: provider,
            providerTrackId: id,
            isLocal: false,
            sourceLabel: label
        )
    }
}

// MARK: - NetEase Direct Parsers (With Strict 30s VIP Trial Rejection)

/// Parses NetEase `enhance/player/url/v1` or `enhance/player/url`.
/// Strictly rejects 30s VIP preview clips (`freeTrialInfo != null`, or `time <= 45_000` when `expectedDurationMs >= 90_000`)
/// so playback immediately falls back to full-track providers.
public func parseNetEaseDirectStreamURL(data: Data, expectedDurationMs: Int64 = 0) -> String? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let items = root["data"] as? [[String: Any]],
          let first = items.first else {
        return nil
    }
    if let code = first["code"], jsonInt(code, default: 200) != 200 {
        return nil
    }
    // Reject 30-second VIP preview snippets (freeTrialInfo is a non-null JSON object with start/end when truncated).
    if let trial = first["freeTrialInfo"], !(trial is NSNull) {
        if let dict = trial as? [String: Any], !dict.isEmpty {
            return nil
        }
        if let str = trial as? String, !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, str.lowercased() != "null" {
            return nil
        }
        if !(trial is [String: Any]) && !(trial is String) {
            return nil
        }
    }
    // Reject short audition clips:
    // - time <= 45s on a known full-length track (>= 90s)
    // - time <= 35s when duration is unknown (expectedDurationMs == 0, e.g. GDStudio/QQ/editorial tracks) or VIP-gated
    let returnedTimeMs = jsonInt64(first["time"])
    if returnedTimeMs > 0 {
        if expectedDurationMs >= 90_000 && returnedTimeMs <= 45_000 {
            return nil
        }
        if expectedDurationMs == 0 && returnedTimeMs <= 35_000 {
            return nil
        }
        if returnedTimeMs <= 35_000 {
            let fee = jsonInt(first["fee"])
            if fee == 1 || fee == 4 {
                return nil
            }
        }
    }
    return normalizeAudioStreamURL(jsonString(first["url"]))
}

/// Returns `true` if a NetEase `enhance/player/url` response explicitly returned a VIP trial clip (`freeTrialInfo` present or truncated short `time`).
public func isNetEaseTrialClipResponse(data: Data, expectedDurationMs: Int64 = 0) -> Bool {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let items = root["data"] as? [[String: Any]],
          let first = items.first else {
        return false
    }
    if let trial = first["freeTrialInfo"], !(trial is NSNull) {
        if let dict = trial as? [String: Any], !dict.isEmpty { return true }
        if let str = trial as? String, !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, str.lowercased() != "null" { return true }
        if !(trial is [String: Any]) && !(trial is String) { return true }
    }
    let returnedTimeMs = jsonInt64(first["time"])
    if returnedTimeMs > 0 {
        if expectedDurationMs >= 90_000 && returnedTimeMs <= 45_000 { return true }
        if expectedDurationMs == 0 && returnedTimeMs <= 35_000 { return true }
    }
    return false
}

public func parseNetEaseDirectSearchTracks(data: Data) -> [DirectChinaTrack] {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let result = root["result"] as? [String: Any],
          let songs = result["songs"] as? [[String: Any]] else {
        return []
    }
    var out: [DirectChinaTrack] = []
    var seen = Set<String>()
    for row in songs.prefix(12) {
        let id = jsonStringOrNumber(row["id"])
        let title = htmlDecodeMinimal(jsonString(row["name"]))
        guard !id.isEmpty, !title.isEmpty, seen.insert(id).inserted else { continue }
        let ar = (row["ar"] as? [[String: Any]]) ?? (row["artists"] as? [[String: Any]]) ?? []
        let artist = ar.map { htmlDecodeMinimal(jsonString($0["name"])) }.filter { !$0.isEmpty }.joined(separator: ", ")
        let al = (row["al"] as? [String: Any]) ?? (row["album"] as? [String: Any])
        let album = htmlDecodeMinimal(jsonString(al?["name"]))
        let cover = normalizeOnlineMediaURL(jsonString(al?["picUrl"]))
        let durationMs = max(0, jsonInt64(row["dt"], default: jsonInt64(row["duration"])))
        out.append(DirectChinaTrack(
            provider: "netease",
            id: id,
            title: title,
            artist: artist,
            album: album,
            durationMs: durationMs,
            coverUrl: cover
        ))
    }
    return out
}

// MARK: - Kuwo Direct Parsers

public func parseKuwoToken(fromSetCookie setCookie: String?) -> String? {
    guard let setCookie, !setCookie.isEmpty else { return nil }
    // Handle single or comma-joined Set-Cookie headers.
    for segment in setCookie.components(separatedBy: CharacterSet(charactersIn: ";,")) {
        let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("kw_token=") {
            let value = String(trimmed.dropFirst("kw_token=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
        }
    }
    return nil
}

public func parseKuwoDirectSearchTracks(data: Data) -> [DirectChinaTrack] {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let dataObj = root["data"] as? [String: Any],
          let list = dataObj["list"] as? [[String: Any]] else {
        return []
    }
    var out: [DirectChinaTrack] = []
    var seen = Set<String>()
    for item in list.prefix(12) {
        let id = jsonStringOrNumber(item["rid"])
        let title = htmlDecodeMinimal(jsonString(item["name"]))
        guard !id.isEmpty, !title.isEmpty, seen.insert(id).inserted else { continue }
        let artist = htmlDecodeMinimal(jsonString(item["artist"]))
        let album = htmlDecodeMinimal(jsonString(item["album"]))
        let durationSec = jsonDouble(item["duration"]) ?? 0
        var rawCover = [item["pic"], item["pic120"], item["albumpic"], item["albumPic"]]
            .map(jsonString)
            .first(where: { !$0.isEmpty })
        if let c = rawCover {
            rawCover = c.replacingOccurrences(of: "{size}", with: "500", options: .caseInsensitive)
        } else {
            let albumId = jsonStringOrNumber(item["albumid"]).isEmpty ? jsonStringOrNumber(item["albumId"]) : jsonStringOrNumber(item["albumid"])
            if !albumId.isEmpty {
                rawCover = "https://img4.kuwo.cn/star/albumcover/500/\(urlEncodeQueryComponent(albumId)).jpg"
            }
        }
        out.append(DirectChinaTrack(
            provider: "kuwo",
            id: id,
            title: title,
            artist: artist,
            album: album,
            durationMs: durationSec > 0 ? Int64(durationSec * 1000.0) : 0,
            coverUrl: normalizeOnlineMediaURL(rawCover)
        ))
    }
    return out
}

public func parseKuwoDirectPlayURL(data: Data) -> String? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let dataObj = root["data"] as? [String: Any] else {
        return nil
    }
    return normalizeAudioStreamURL(jsonString(dataObj["url"]))
}

// MARK: - Migu Direct Parsers

private func parseMiguDurationMs(_ raw: String) -> Int64 {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return 0 }
    if let sec = Double(trimmed), sec > 0 {
        return Int64(sec * 1000.0)
    }
    let parts = trimmed.split(separator: ":").compactMap { Double($0) }
    if parts.count == 2 {
        return Int64((parts[0] * 60.0 + parts[1]) * 1000.0)
    }
    if parts.count == 3 {
        return Int64((parts[0] * 3600.0 + parts[1] * 60.0 + parts[2]) * 1000.0)
    }
    return 0
}

private func parseMiguCover(_ item: [String: Any]) -> String? {
    for field in ["cover", "picUrl", "img3", "img2", "img1"] {
        var raw = jsonString(item[field])
        guard !raw.isEmpty else { continue }
        if raw.hasPrefix("/data/") || raw.hasPrefix("data/") {
            raw = "https://d.musicapp.migu.cn/" + raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        if let normalized = normalizeOnlineMediaURL(raw) {
            return normalized
        }
    }
    return nil
}

private func decodeMiguTrackItem(_ item: [String: Any]) -> DirectChinaTrack? {
    let copyrightId = jsonStringOrNumber(item["copyrightId"])
    let fallbackId = jsonStringOrNumber(item["id"])
    let id = !copyrightId.isEmpty ? copyrightId : fallbackId
    let songName = jsonString(item["songName"])
    let title = htmlDecodeMinimal(!songName.isEmpty ? songName : jsonString(item["title"]))
    guard !id.isEmpty, !title.isEmpty else { return nil }

    var artist = htmlDecodeMinimal(!jsonString(item["singerName"]).isEmpty ? jsonString(item["singerName"]) : jsonString(item["artist"]))
    if artist.isEmpty, let list = item["singerList"] as? [[String: Any]] {
        artist = list.map { htmlDecodeMinimal(jsonString($0["name"])) }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
    let albumName = jsonString(item["albumName"])
    let album = htmlDecodeMinimal(!albumName.isEmpty ? albumName : jsonString(item["album"]))
    let durationMs = parseMiguDurationMs(jsonStringOrNumber(item["duration"]))
    let directAudio = normalizeAudioStreamURL(jsonString(item["mp3"]))
    return DirectChinaTrack(
        provider: "migu",
        id: id,
        title: title,
        artist: artist,
        album: album,
        durationMs: durationMs,
        coverUrl: parseMiguCover(item),
        directAudioUrl: directAudio
    )
}

public func parseMiguDirectSearchTracks(data: Data) -> [DirectChinaTrack] {
    guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
    let items: [[String: Any]]
    if let arr = root as? [[String: Any]] {
        items = arr
    } else if let dict = root as? [String: Any] {
        if let dataObj = dict["data"] as? [String: Any], let musics = dataObj["musics"] as? [[String: Any]] {
            items = musics
        } else if let musics = dict["musics"] as? [[String: Any]] {
            items = musics
        } else {
            items = []
        }
    } else {
        items = []
    }
    var out: [DirectChinaTrack] = []
    var seen = Set<String>()
    for item in items.prefix(12) {
        if let track = decodeMiguTrackItem(item), seen.insert(track.id).inserted {
            out.append(track)
        }
    }
    return out
}

public func parseMiguDirectPlayURL(data: Data) -> String? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    if let dataObj = root["data"] as? [String: Any] {
        if let url = normalizeAudioStreamURL(jsonString(dataObj["playUrl"])) { return url }
        if let url = normalizeAudioStreamURL(jsonString(dataObj["mp3"])) { return url }
    }
    return normalizeAudioStreamURL(jsonString(root["playUrl"]))
}

// MARK: - Kugou Direct Parsers

public func parseKugouDirectSearchTracks(data: Data) -> [DirectChinaTrack] {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let dataObj = root["data"] as? [String: Any] else {
        return []
    }
    var out: [DirectChinaTrack] = []
    var seen = Set<String>()

    if let lists = dataObj["lists"] as? [[String: Any]] {
        for item in lists.prefix(12) {
            let fileHash = jsonString(item["FileHash"])
            let hqHash = jsonString(item["HQFileHash"])
            let id = !fileHash.isEmpty ? fileHash : hqHash
            let songName = jsonString(item["SongName"])
            let title = htmlDecodeMinimal(!songName.isEmpty ? songName : jsonString(item["FileName"]))
            guard !id.isEmpty, !title.isEmpty, seen.insert(id).inserted else { continue }
            let artist = htmlDecodeMinimal(jsonString(item["SingerName"]))
            let album = htmlDecodeMinimal(jsonString(item["AlbumName"]))
            let durationSec = jsonDouble(item["Duration"]) ?? 0
            let rawCover = jsonString(item["Image"]).replacingOccurrences(of: "{size}", with: "400", options: .caseInsensitive)
            out.append(DirectChinaTrack(
                provider: "kugou",
                id: id,
                title: title,
                artist: artist,
                album: album,
                durationMs: durationSec > 0 ? Int64(durationSec * 1000.0) : 0,
                coverUrl: normalizeOnlineMediaURL(rawCover)
            ))
        }
        return out
    }

    if let info = dataObj["info"] as? [[String: Any]] {
        for item in info.prefix(12) {
            let id = jsonString(item["hash"])
            let songName = jsonString(item["songname"])
            let title = htmlDecodeMinimal(!songName.isEmpty ? songName : jsonString(item["filename"]))
            guard !id.isEmpty, !title.isEmpty, seen.insert(id).inserted else { continue }
            let artist = htmlDecodeMinimal(jsonString(item["singername"]))
            let albumA = jsonString(item["album_name"])
            let album = htmlDecodeMinimal(!albumA.isEmpty ? albumA : jsonString(item["albumName"]))
            let durationSec = jsonDouble(item["duration"]) ?? 0
            let rawCover = jsonString(item["imgUrl"]).replacingOccurrences(of: "{size}", with: "400", options: .caseInsensitive)
            out.append(DirectChinaTrack(
                provider: "kugou",
                id: id,
                title: title,
                artist: artist,
                album: album,
                durationMs: durationSec > 0 ? Int64(durationSec * 1000.0) : 0,
                coverUrl: normalizeOnlineMediaURL(rawCover)
            ))
        }
    }
    return out
}

public func parseKugouDirectPlayURL(data: Data) -> String? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    if let direct = normalizeAudioStreamURL(jsonString(root["url"])) {
        return direct
    }
    if let backup = root["backup_url"] as? [Any] {
        for entry in backup {
            if let str = entry as? String, let normalized = normalizeAudioStreamURL(str) {
                return normalized
            }
        }
    }
    return nil
}

// MARK: - QQ Direct Parsers

public func parseQQDirectSearchTracks(data: Data) -> [DirectChinaTrack] {
    guard let root = decodeChinaJSONData(data) as? [String: Any],
          let dataObj = root["data"] as? [String: Any],
          let songObj = dataObj["song"] as? [String: Any] else {
        return []
    }
    var out: [DirectChinaTrack] = []
    var seen = Set<String>()

    // Smartbox format: data.song.itemlist
    if let items = songObj["itemlist"] as? [[String: Any]] {
        for item in items.prefix(12) {
            let id = jsonString(item["mid"])
            let title = htmlDecodeMinimal(jsonString(item["name"]))
            guard !id.isEmpty, !title.isEmpty, seen.insert(id).inserted else { continue }
            let artist = htmlDecodeMinimal(jsonString(item["singer"]))
            let albumRaw = jsonString(item["albumname"])
            let album = htmlDecodeMinimal(!albumRaw.isEmpty ? albumRaw : jsonString(item["album"]))
            let albumMid = [item["album_mid"], item["albummid"], item["albumMid"]]
                .map(jsonString)
                .first(where: { !$0.isEmpty })
            let cover = albumMid.map { "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(urlEncodeQueryComponent($0)).jpg" }
            let sec = jsonDouble(item["interval"]) ?? 0
            out.append(DirectChinaTrack(
                provider: "qq",
                id: id,
                title: title,
                artist: artist,
                album: album,
                durationMs: sec > 0 ? Int64(sec * 1000.0) : 0,
                coverUrl: cover
            ))
        }
        return out
    }

    // shc6/shc client_search_cp (new_json=1) & legacy format: data.song.list
    if let list = songObj["list"] as? [[String: Any]] {
        for item in list.prefix(12) {
            let midA = jsonString(item["mid"])
            let id = !midA.isEmpty ? midA : jsonString(item["songmid"])
            let t1 = jsonString(item["title"])
            let t2 = jsonString(item["name"])
            let title = htmlDecodeMinimal(!t1.isEmpty ? t1 : (!t2.isEmpty ? t2 : jsonString(item["songname"])))
            guard !id.isEmpty, !title.isEmpty, seen.insert(id).inserted else { continue }
            let singers = (item["singer"] as? [[String: Any]]) ?? []
            let artist = singers.map { htmlDecodeMinimal(jsonString($0["name"])) }.filter { !$0.isEmpty }.joined(separator: ", ")
            let albumObj = item["album"] as? [String: Any]
            let albumRaw = jsonString(albumObj?["name"])
            let album = htmlDecodeMinimal(!albumRaw.isEmpty ? albumRaw : jsonString(item["albumname"]))
            let albumMidA = jsonString(albumObj?["mid"])
            let albumMid = !albumMidA.isEmpty ? albumMidA : jsonString(item["albummid"])
            let cover = normalizeOnlineMediaURL(jsonString(albumObj?["picUrl"]))
                ?? (!albumMid.isEmpty ? "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(urlEncodeQueryComponent(albumMid)).jpg" : nil)
            let fileObj = item["file"] as? [String: Any]
            let rawMediaMid = [fileObj?["media_mid"], item["media_mid"], item["strMediaMid"]]
                .map(jsonString)
                .first(where: { !$0.isEmpty })
            let sec = jsonDouble(item["interval"]) ?? 0
            out.append(DirectChinaTrack(
                provider: "qq",
                id: id,
                title: title,
                artist: artist,
                album: album,
                durationMs: sec > 0 ? Int64(sec * 1000.0) : 0,
                coverUrl: cover,
                mediaMid: rawMediaMid
            ))
        }
    }
    return out
}

public func parseQQDirectPlayURL(data: Data) -> String? {
    guard let root = decodeChinaJSONData(data) as? [String: Any] else {
        return nil
    }
    // Check batched req_0..req_4 in quality-priority order (compatible with both batched POST and legacy req_0 responses).
    let reqKeys = ["req_0", "req_1", "req_2", "req_3", "req_4"]
    for reqKey in reqKeys {
        guard let reqObj = root[reqKey] as? [String: Any],
              let dataObj = reqObj["data"] as? [String: Any],
              let entries = dataObj["midurlinfo"] as? [[String: Any]],
              let first = entries.first else {
            continue
        }
        let purl = jsonString(first["purl"])
        guard !purl.isEmpty else { continue }
        if let direct = normalizeAudioStreamURL(purl) {
            return direct
        }
        let trimmed = purl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let sips = dataObj["sip"] as? [String] {
            if let httpsSip = sips.first(where: { $0.lowercased().hasPrefix("https://") && isPublicMediaStreamURL($0) }) {
                let base = httpsSip.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if let url = normalizeAudioStreamURL("\(base)/\(trimmed)") { return url }
            }
            if let httpSip = sips.first(where: { $0.lowercased().hasPrefix("http://") && isPublicMediaStreamURL($0) }) {
                let base = httpSip.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if let url = normalizeAudioStreamURL("\(base)/\(trimmed)") { return url }
            }
        }
        return normalizeAudioStreamURL("http://ws.stream.qqmusic.qq.com/\(trimmed)")
    }
    return nil
}

// MARK: - DirectChinaProviders Actor (Fast Native China Search + Stream Resolution)

public actor DirectChinaProviders {
    public static let shared = DirectChinaProviders()
    public static let desktopUserAgent = "Mozilla/5.0 PrismWave/1.0.0"

    private static let netEaseHeaders: [String: String] = [
        "Referer": "https://music.163.com/",
        "Origin": "https://music.163.com",
        "Accept": "application/json",
        "User-Agent": desktopUserAgent
    ]
    private static let kuwoHeaders: [String: String] = [
        "Referer": "https://www.kuwo.cn/",
        "Accept": "application/json",
        "User-Agent": desktopUserAgent
    ]
    private static let miguHeaders: [String: String] = [
        "Referer": "https://m.music.migu.cn/",
        "Accept": "application/json",
        "User-Agent": desktopUserAgent
    ]
    private static let kugouHeaders: [String: String] = [
        "Referer": "https://m.kugou.com/",
        "Accept": "application/json",
        "User-Agent": desktopUserAgent
    ]
    private static let qqHeaders: [String: String] = [
        "Referer": "https://y.qq.com/",
        "Accept": "application/json",
        "User-Agent": desktopUserAgent
    ]

    private struct SearchCacheEntry {
        let tracks: [DirectChinaTrack]
        let expiresAtMs: Int64
    }

    private let client: ChinaWeakNetworkClient
    private let headerOnlySession: URLSession
    private var kuwoToken: String?
    private var kuwoTokenFetchedAtMs: Int64 = 0
    private var searchCache: [String: SearchCacheEntry] = [:]

    public init(client: ChinaWeakNetworkClient = .shared) {
        self.client = client
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 3.0
        cfg.timeoutIntervalForResource = 4.0
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        self.headerOnlySession = URLSession(configuration: cfg)
    }

    deinit {
        headerOnlySession.invalidateAndCancel()
    }

    // MARK: - Direct Native Stream Resolution (100-300ms in Mainland China)

    public func resolveDirect(
        provider rawProvider: String,
        trackId: String,
        coverUrl: String? = nil,
        durationMs: Int64 = 0,
        quality: OnlineQualityPreference = .high320,
        netEaseCookieHeader: String? = nil,
        mediaMid: String? = nil
    ) async -> OnlinePlaybackResolution? {
        guard OnlineMaterialsPolicy.isEnabled(), !trackId.isEmpty else { return nil }
        let provider = normalizeOnlineProvider(rawProvider)
        switch provider {
        case "netease":
            return await resolveNetEaseDirect(
                trackId: trackId,
                coverUrl: coverUrl,
                durationMs: durationMs,
                quality: quality,
                cookieHeader: netEaseCookieHeader
            )
        case "kuwo":
            return await resolveKuwoDirect(trackId: trackId, coverUrl: coverUrl, durationMs: durationMs)
        case "migu":
            return await resolveMiguDirect(trackId: trackId, coverUrl: coverUrl, durationMs: durationMs)
        case "kugou":
            return await resolveKugouDirect(trackId: trackId, coverUrl: coverUrl, durationMs: durationMs)
        case "qq":
            return await resolveQQDirect(trackId: trackId, mediaMid: mediaMid, coverUrl: coverUrl, durationMs: durationMs, quality: quality)
        default:
            return nil
        }
    }

    public static func netEaseLevel(for quality: OnlineQualityPreference) -> (level: String, bitrate: Int) {
        switch quality {
        case .losslessFlac: return ("lossless", 999_000)
        case .high320: return ("exhigh", 320_000)
        case .standard128: return ("standard", 128_000)
        }
    }

    public func resolveNetEaseDirect(
        trackId: String,
        coverUrl: String? = nil,
        durationMs: Int64 = 0,
        quality: OnlineQualityPreference = .high320,
        cookieHeader: String? = nil
    ) async -> OnlinePlaybackResolution? {
        let encoded = urlEncodeQueryComponent(trackId)
        var headers = Self.netEaseHeaders
        let hasAuthCookie = cookieHeader?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        if let cookie = cookieHeader?.trimmingCharacters(in: .whitespacesAndNewlines), !cookie.isEmpty {
            headers["Cookie"] = "\(cookie); os=pc; appver=8.9.70"
        }

        let (level, bitrate) = Self.netEaseLevel(for: quality)

        // When user has authenticated NetEase cookies, prefer interface3 v1 POST endpoint for lossless/exhigh VIP streams.
        if hasAuthCookie,
           let v1URL = URL(string: "https://interface3.music.163.com/api/song/enhance/player/url/v1") {
            var postHeaders = headers
            postHeaders["Content-Type"] = "application/x-www-form-urlencoded"
            let encodeType = quality == .losslessFlac ? "flac" : "mp3"
            let formBody = Data("ids=%5B\(encoded)%5D&level=\(level)&encodeType=\(encodeType)".utf8)
            if let data = await postJSON(url: v1URL, headers: postHeaders, body: formBody) {
                if let streamURL = parseNetEaseDirectStreamURL(data: data, expectedDurationMs: durationMs) {
                    return OnlinePlaybackResolution(
                        playbackUrl: streamURL,
                        provider: "netease",
                        headers: playbackHeaders(for: "netease"),
                        coverUrl: coverUrl,
                        durationMs: durationMs > 0 ? durationMs : nil,
                        candidateKey: "direct:netease-vip:\(trackId)",
                        backupSourceName: "网易云 · 会员直连"
                    )
                }
                // If v1 explicitly returned a 30s VIP trial clip, fail over immediately instead of wasting a 2nd serial NetEase round-trip.
                if isNetEaseTrialClipResponse(data: data, expectedDurationMs: durationMs) {
                    return nil
                }
            }
        }

        guard let url = URL(string: "https://music.163.com/api/song/enhance/player/url?id=\(encoded)&ids=%5B\(encoded)%5D&br=\(bitrate)") else {
            return nil
        }
        guard let data = await fetchJSON(url: url, headers: headers),
              let streamURL = parseNetEaseDirectStreamURL(data: data, expectedDurationMs: durationMs) else {
            return nil
        }
        return OnlinePlaybackResolution(
            playbackUrl: streamURL,
            provider: "netease",
            headers: playbackHeaders(for: "netease"),
            coverUrl: coverUrl,
            durationMs: durationMs > 0 ? durationMs : nil,
            candidateKey: hasAuthCookie ? "direct:netease-vip:\(trackId)" : "direct:netease:\(trackId)",
            backupSourceName: hasAuthCookie ? "网易云 · 会员直连" : "网易云直连"
        )
    }

    public func resolveKuwoDirect(
        trackId: String,
        coverUrl: String? = nil,
        durationMs: Int64 = 0
    ) async -> OnlinePlaybackResolution? {
        let token = await getKuwoToken() ?? ""
        var headers = Self.kuwoHeaders
        if !token.isEmpty {
            headers["csrf"] = token
            headers["Cookie"] = "kw_token=\(token)"
        }
        guard let url = URL(string: "https://www.kuwo.cn/api/v1/www/music/playUrl?mid=\(urlEncodeQueryComponent(trackId))&type=music") else {
            return nil
        }
        guard let data = await fetchJSON(url: url, headers: headers),
              let streamURL = parseKuwoDirectPlayURL(data: data) else {
            return nil
        }
        return OnlinePlaybackResolution(
            playbackUrl: streamURL,
            provider: "kuwo",
            headers: playbackHeaders(for: "kuwo"),
            coverUrl: coverUrl,
            durationMs: durationMs > 0 ? durationMs : nil,
            candidateKey: "direct:kuwo:\(trackId)",
            backupSourceName: "酷我直连"
        )
    }

    public func resolveMiguDirect(
        trackId: String,
        coverUrl: String? = nil,
        durationMs: Int64 = 0
    ) async -> OnlinePlaybackResolution? {
        guard let url = URL(string: "https://m.music.migu.cn/migu/remoting/cms_audio_play?copyrightId=\(urlEncodeQueryComponent(trackId))") else {
            return nil
        }
        guard let data = await fetchJSON(url: url, headers: Self.miguHeaders),
              let streamURL = parseMiguDirectPlayURL(data: data) else {
            return nil
        }
        return OnlinePlaybackResolution(
            playbackUrl: streamURL,
            provider: "migu",
            headers: playbackHeaders(for: "migu"),
            coverUrl: coverUrl,
            durationMs: durationMs > 0 ? durationMs : nil,
            candidateKey: "direct:migu:\(trackId)",
            backupSourceName: "咪咕直连"
        )
    }

    public func resolveKugouDirect(
        trackId: String,
        coverUrl: String? = nil,
        durationMs: Int64 = 0
    ) async -> OnlinePlaybackResolution? {
        guard let url = URL(string: "https://m.kugou.com/app/i/getSongInfo.php?cmd=playInfo&hash=\(urlEncodeQueryComponent(trackId))") else {
            return nil
        }
        guard let data = await fetchJSON(url: url, headers: Self.kugouHeaders),
              let streamURL = parseKugouDirectPlayURL(data: data) else {
            return nil
        }
        return OnlinePlaybackResolution(
            playbackUrl: streamURL,
            provider: "kugou",
            headers: playbackHeaders(for: "kugou"),
            coverUrl: coverUrl,
            durationMs: durationMs > 0 ? durationMs : nil,
            candidateKey: "direct:kugou:\(trackId)",
            backupSourceName: "酷狗直连"
        )
    }

    public func resolveQQDirect(
        trackId: String,
        mediaMid: String? = nil,
        coverUrl: String? = nil,
        durationMs: Int64 = 0,
        quality: OnlineQualityPreference = .high320
    ) async -> OnlinePlaybackResolution? {
        guard let url = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg") else { return nil }
        let effectiveMid = (mediaMid?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? mediaMid!.trimmingCharacters(in: .whitespacesAndNewlines)
            : trackId

        // Batch quality filenames into ONE POST per `comm` (at most 2 HTTP calls total, never serial roundtrips).
        let filenames: [String?]
        switch quality {
        case .losslessFlac:
            filenames = ["F000\(effectiveMid).flac", "M800\(effectiveMid).mp3", "M500\(effectiveMid).mp3", "C400\(effectiveMid).m4a", nil]
        case .high320:
            filenames = ["M800\(effectiveMid).mp3", "M500\(effectiveMid).mp3", "C400\(effectiveMid).m4a", nil]
        case .standard128:
            filenames = ["M500\(effectiveMid).mp3", "C400\(effectiveMid).m4a", nil]
        }

        let commConfigs: [[String: Any]] = [
            ["ct": 24, "cv": 0, "uin": "0", "format": "json", "platform": "yqq"],
            ["ct": 11, "cv": 13050008, "uin": "0", "format": "json", "platform": "h5"]
        ]

        var postHeaders = Self.qqHeaders
        postHeaders["Origin"] = "https://y.qq.com"
        postHeaders["Content-Type"] = "application/json"

        for comm in commConfigs {
            if Task.isCancelled { return nil }
            var payloadObj: [String: Any] = ["comm": comm]
            for (idx, filename) in filenames.enumerated() {
                var param: [String: Any] = [
                    "guid": "0",
                    "songmid": [trackId],
                    "songtype": [0],
                    "uin": "0",
                    "loginflag": 0,
                    "platform": "20"
                ]
                if let filename {
                    param["filename"] = [filename]
                }
                payloadObj["req_\(idx)"] = [
                    "module": "vkey.GetVkeyServer",
                    "method": "CgiGetVkey",
                    "param": param
                ]
            }
            guard let bodyData = try? JSONSerialization.data(withJSONObject: payloadObj),
                  let data = await postJSON(url: url, headers: postHeaders, body: bodyData),
                  let streamURL = parseQQDirectPlayURL(data: data) else {
                continue
            }
            return OnlinePlaybackResolution(
                playbackUrl: streamURL,
                provider: "qq",
                headers: playbackHeaders(for: "qq"),
                coverUrl: coverUrl,
                durationMs: durationMs > 0 ? durationMs : nil,
                candidateKey: "direct:qq:\(trackId)",
                backupSourceName: "QQ音乐直连"
            )
        }
        return nil
    }

    // MARK: - Direct Native Platform Search

    public func search(
        provider rawProvider: String,
        query: String,
        timeout: NetworkTimeoutBudget = .directChinaAPI
    ) async -> [DirectChinaTrack] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard OnlineMaterialsPolicy.isEnabled(), !trimmed.isEmpty else { return [] }
        let provider = normalizeOnlineProvider(rawProvider)
        let cacheKey = "\(provider):\(trimmed.lowercased())"
        let now = monotonicMillis()
        if let cached = searchCache[cacheKey], now < cached.expiresAtMs {
            return cached.tracks
        }

        let results: [DirectChinaTrack]
        switch provider {
        case "netease":
            results = await searchNetEase(query: trimmed, timeout: timeout)
        case "kuwo":
            results = await searchKuwo(query: trimmed, timeout: timeout)
        case "migu":
            results = await searchMigu(query: trimmed, timeout: timeout)
        case "kugou":
            results = await searchKugou(query: trimmed, timeout: timeout)
        case "qq":
            results = await searchQQ(query: trimmed, timeout: timeout)
        default:
            results = []
        }

        if !results.isEmpty {
            searchCache[cacheKey] = SearchCacheEntry(tracks: results, expiresAtMs: monotonicMillis() + 120_000)
            if searchCache.count > 64 {
                searchCache.removeAll()
            }
        }
        return results
    }

    private func searchNetEase(query: String, timeout: NetworkTimeoutBudget) async -> [DirectChinaTrack] {
        guard let url = URL(string: "https://music.163.com/api/cloudsearch/pc?s=\(urlEncodeQueryComponent(query))&type=1&limit=10"),
              let data = await fetchJSON(url: url, headers: Self.netEaseHeaders, timeout: timeout) else {
            return []
        }
        return parseNetEaseDirectSearchTracks(data: data)
    }

    private func searchKuwo(query: String, timeout: NetworkTimeoutBudget) async -> [DirectChinaTrack] {
        let tokenTimeoutSec: TimeInterval = timeout.totalMillis <= 2_000 ? 0.9 : 3.0
        let token = await getKuwoToken(timeoutSeconds: tokenTimeoutSec) ?? ""
        var headers = Self.kuwoHeaders
        if !token.isEmpty {
            headers["csrf"] = token
            headers["Cookie"] = "kw_token=\(token)"
        }
        guard let url = URL(string: "https://www.kuwo.cn/api/www/search/searchMusicBykeyWord?key=\(urlEncodeQueryComponent(query))&pn=1&rn=15"),
              let data = await fetchJSON(url: url, headers: headers, timeout: timeout) else {
            return []
        }
        return parseKuwoDirectSearchTracks(data: data)
    }

    private func searchMigu(query: String, timeout: NetworkTimeoutBudget) async -> [DirectChinaTrack] {
        let encoded = urlEncodeQueryComponent(query)
        if let pcURL = URL(string: "https://app.u.nf.migu.cn/pc/resource/song/item/search/v1.0?text=\(encoded)&pageNo=1&pageSize=15"),
           let data = await fetchJSON(url: pcURL, headers: Self.miguHeaders, timeout: timeout) {
            let parsed = parseMiguDirectSearchTracks(data: data)
            if !parsed.isEmpty { return parsed }
        }
        // Under tight 2.0s interactive search budget, skip Migu's serial 2nd fallback so total search never exceeds 2.0s.
        if Task.isCancelled || timeout.totalMillis <= 2_000 { return [] }
        if let legacyURL = URL(string: "https://m.music.migu.cn/migu/remoting/scr_search_tag?keyword=\(encoded)&type=2&pgc=1&rows=15"),
           let data = await fetchJSON(url: legacyURL, headers: Self.miguHeaders, timeout: timeout) {
            return parseMiguDirectSearchTracks(data: data)
        }
        return []
    }

    private func searchKugou(query: String, timeout: NetworkTimeoutBudget) async -> [DirectChinaTrack] {
        let encoded = urlEncodeQueryComponent(query)
        if let v2URL = URL(string: "https://songsearch.kugou.com/song_search_v2?keyword=\(encoded)&page=1&pagesize=15&platform=WebFilter"),
           let data = await fetchJSON(url: v2URL, headers: Self.kugouHeaders, timeout: timeout) {
            let parsed = parseKugouDirectSearchTracks(data: data)
            if !parsed.isEmpty { return parsed }
        }
        if Task.isCancelled || timeout.totalMillis <= 2_000 { return [] }
        if let legacyURL = URL(string: "https://m.kugou.com/api/v3/search/song?keyword=\(encoded)&page=1&pagesize=15"),
           let data = await fetchJSON(url: legacyURL, headers: Self.kugouHeaders, timeout: timeout) {
            return parseKugouDirectSearchTracks(data: data)
        }
        return []
    }

    private func searchQQ(query: String, timeout: NetworkTimeoutBudget) async -> [DirectChinaTrack] {
        let encoded = urlEncodeQueryComponent(query)
        // Prefer shc6/shc.y.qq.com (returns full album, duration, media_mid, cover; c.y.qq.com/soso returns HTTP 500).
        for host in ["shc6.y.qq.com", "shc.y.qq.com"] {
            if Task.isCancelled { return [] }
            let searchString = "https://\(host)/soso/fcgi-bin/client_search_cp?ct=24&qqmusic_ver=1298&new_json=1&remoteplace=txt.yqq.song&searchid=1&t=0&aggr=1&cr=1&catZhida=1&lossless=0&flag_qc=0&p=1&n=12&w=\(encoded)&format=json"
            if let url = URL(string: searchString),
               let data = await fetchJSON(url: url, headers: Self.qqHeaders, timeout: timeout) {
                let parsed = parseQQDirectSearchTracks(data: data)
                if !parsed.isEmpty { return parsed }
            }
            if timeout.totalMillis <= 2_000 { break }
        }
        if Task.isCancelled { return [] }
        if let smartURL = URL(string: "https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg?key=\(encoded)&format=json"),
           let data = await fetchJSON(url: smartURL, headers: Self.qqHeaders, timeout: timeout) {
            return parseQQDirectSearchTracks(data: data)
        }
        return []
    }

    // MARK: - Kuwo CSRF Token Acquisition (Headers-Only via URLSession.bytes, Cached 12m)

    private nonisolated static func fetchSetCookieHeader(session: URLSession, request: URLRequest) async -> String? {
        do {
            // Read headers ONLY and drop the non-Sendable AsyncBytes stream inside nonisolated scope (0 body bytes downloaded).
            let (_, rawResponse) = try await session.bytes(for: request)
            guard let http = rawResponse as? HTTPURLResponse,
                  (200...399).contains(http.statusCode) else {
                return nil
            }
            return http.value(forHTTPHeaderField: "Set-Cookie")
        } catch {
            return nil
        }
    }

    private func getKuwoToken(timeoutSeconds: TimeInterval = 3.0) async -> String? {
        let now = monotonicMillis()
        if let existing = kuwoToken, !existing.isEmpty, now - kuwoTokenFetchedAtMs < 12 * 60_000 {
            return existing
        }
        guard let url = URL(string: "https://www.kuwo.cn/") else { return kuwoToken }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = max(0.5, timeoutSeconds)
        request.setValue("https://www.kuwo.cn/", forHTTPHeaderField: "Referer")
        request.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
        if let cookieHeader = await Self.fetchSetCookieHeader(session: headerOnlySession, request: request),
           let extracted = parseKuwoToken(fromSetCookie: cookieHeader) {
            kuwoToken = extracted
            kuwoTokenFetchedAtMs = monotonicMillis()
            return extracted
        }
        return kuwoToken
    }

    private func fetchJSON(url: URL, headers: [String: String], timeout: NetworkTimeoutBudget = .directChinaAPI) async -> Data? {
        if Task.isCancelled { return nil }
        do {
            let response = try await client.get(
                url: url,
                headers: headers,
                timeout: timeout,
                maxBytes: 1_048_576,
                maxRetries: 0
            )
            guard (200...299).contains(response.status) else { return nil }
            return response.data
        } catch {
            return nil
        }
    }

    private func postJSON(url: URL, headers: [String: String], body: Data, timeout: NetworkTimeoutBudget = .directChinaAPI) async -> Data? {
        if Task.isCancelled { return nil }
        do {
            let response = try await client.send(
                method: "POST",
                url: url,
                headers: headers,
                body: body,
                timeout: timeout,
                maxBytes: 1_048_576,
                maxRetries: 0
            )
            guard (200...299).contains(response.status) else { return nil }
            return response.data
        } catch {
            return nil
        }
    }
}
