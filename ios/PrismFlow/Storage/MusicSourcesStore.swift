import Combine
import Foundation

/// Persists built-in and user-imported (JSON / LX Music `.js` script) online music source groups.
public final class MusicSourcesStore: MusicSourcesStoreProtocol, @unchecked Sendable {
    public static let allowedProviders: Set<String> = [
        "netease", "qq", "kugou", "kuwo", "migu", "taihe", "audius", "joox", "gdstudio"
    ]
    public static let maxScriptBytes: Int = 1_048_576

    public static let builtInDefaults: [SourceGroup] = [
        SourceGroup(
            id: "builtin-netease-direct",
            name: "网易云 · 原厂直连 (会员优先)",
            sources: [
                MusicSource(
                    name: "NetEase Direct",
                    provider: "netease",
                    url: "https://music.163.com/api/song/enhance/player/url?id={id}&ids=[{id}]&br=320000",
                    urlPath: "data.0.url"
                )
            ],
            enabled: true,
            builtIn: true
        ),
        SourceGroup(
            id: "builtin-gdstudio",
            name: "GDStudio · 网易云 & 酷我",
            sources: [
                MusicSource(name: "GDStudio NetEase", provider: "netease", url: "https://music-api.gdstudio.xyz/api.php?types=url&source=netease&id={id}&br=320", urlPath: "url"),
                MusicSource(name: "GDStudio Kuwo", provider: "kuwo", url: "https://music-api.gdstudio.xyz/api.php?types=url&source=kuwo&id={id}&br=320", urlPath: "url")
            ],
            enabled: true,
            builtIn: true
        ),
        SourceGroup(
            id: "builtin-gdstudio-intl",
            name: "GDStudio · JOOX & QQ",
            sources: [
                MusicSource(name: "GDStudio JOOX", provider: "joox", url: "https://music-api.gdstudio.xyz/api.php?types=url&source=joox&id={id}&br=320", urlPath: "url"),
                MusicSource(name: "GDStudio QQ", provider: "qq", url: "https://music-api.gdstudio.xyz/api.php?types=url&source=qq&id={id}&br=320", urlPath: "url"),
                MusicSource(name: "GDStudio Kugou", provider: "kugou", url: "https://music-api.gdstudio.xyz/api.php?types=url&source=kugou&id={id}&br=320", urlPath: "url")
            ],
            enabled: true,
            builtIn: true
        ),
        SourceGroup(
            id: "builtin-gdstudio-migu",
            name: "GDStudio · 咪咕 & 全网聚合",
            sources: [
                MusicSource(name: "GDStudio Migu", provider: "migu", url: "https://music-api.gdstudio.xyz/api.php?types=url&source=migu&id={id}&br=320", urlPath: "url"),
                MusicSource(name: "GDStudio Kuwo Aggregate", provider: "kuwo", url: "https://music-api.gdstudio.xyz/api.php?types=url&source=kuwo&id={id}&br=320", urlPath: "url"),
                MusicSource(name: "GDStudio NetEase Aggregate", provider: "netease", url: "https://music-api.gdstudio.xyz/api.php?types=url&source=netease&id={id}&br=320", urlPath: "url"),
                MusicSource(name: "GDStudio Kugou Aggregate", provider: "kugou", url: "https://music-api.gdstudio.xyz/api.php?types=url&source=kugou&id={id}&br=320", urlPath: "url")
            ],
            enabled: true,
            builtIn: true
        ),
        SourceGroup(
            id: "builtin-china-direct",
            name: "酷我 & 咪咕 · 原厂直连",
            sources: [
                MusicSource(
                    name: "Kuwo Direct",
                    provider: "kuwo",
                    url: "https://www.kuwo.cn/api/v1/www/music/playUrl?mid={id}&type=music",
                    urlPath: "data.url"
                ),
                MusicSource(
                    name: "Migu Direct",
                    provider: "migu",
                    url: "https://m.music.migu.cn/migu/remoting/cms_audio_play?copyrightId={id}",
                    urlPath: "data.playUrl"
                ),
                MusicSource(
                    name: "Kugou Direct",
                    provider: "kugou",
                    url: "https://m.kugou.com/app/i/getSongInfo.php?cmd=playInfo&hash={id}",
                    urlPath: "url"
                )
            ],
            enabled: true,
            builtIn: true
        ),
        SourceGroup(
            id: "builtin-oiapi-netease",
            name: "溯音 · NetEase (OIAPI)",
            sources: [
                MusicSource(
                    name: "OIAPI",
                    provider: "netease",
                    url: "https://oiapi.net/api/Music_163?id={id}",
                    urlPath: "data.items.0.url",
                    titlePath: "data.items.0.name",
                    idPath: "data.items.0.id"
                )
            ],
            enabled: true,
            builtIn: true
        ),
        SourceGroup(
            id: "builtin-xunhuisi-qq",
            name: "轻量 · QQ Music (Xunhuisi)",
            sources: [
                MusicSource(
                    name: "Xunhuisi QQ",
                    provider: "qq",
                    url: "https://api.xunhuisi.store/API/QQMusic/Song.php?mid={id}&type=json",
                    urlPath: "music_url",
                    titlePath: "title"
                )
            ],
            enabled: true,
            builtIn: true
        ),
        SourceGroup(
            id: "builtin-meting-fallback",
            name: "Meting · 网易云 & QQ 备用",
            sources: [
                MusicSource(
                    name: "Meting NetEase",
                    provider: "netease",
                    url: "https://api.i-meto.com/meting/api?server=netease&type=url&id={id}",
                    urlPath: "url"
                ),
                MusicSource(
                    name: "Meting QQ",
                    provider: "qq",
                    url: "https://api.i-meto.com/meting/api?server=tencent&type=url&id={id}",
                    urlPath: "url"
                )
            ],
            enabled: true,
            builtIn: true
        )
    ]

    private let fileURL: URL
    private let lock = NSLock()
    private var _groups: [SourceGroup]
    private let subject: CurrentValueSubject<[SourceGroup], Never>

    public var groups: [SourceGroup] {
        lock.lock()
        defer { lock.unlock() }
        return _groups
    }

    public var groupsPublisher: AnyPublisher<[SourceGroup], Never> {
        subject.eraseToAnyPublisher()
    }

    public init(storageDirectory: URL? = nil) {
        let dir = storageDirectory ?? Self.defaultDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("music-sources-v1.json")
        let merged = Self.loadAndMergeDefaults(url: self.fileURL)
        self._groups = merged
        self.subject = CurrentValueSubject(merged)
    }

    // MARK: - MusicSourcesStoreProtocol

    public func toggleGroup(id: String) {
        var updated: [SourceGroup]?
        lock.lock()
        if let idx = _groups.firstIndex(where: { $0.id == id }) {
            _groups[idx].enabled.toggle()
            saveLocked(_groups)
            updated = _groups
        }
        lock.unlock()

        if let updated {
            subject.send(updated)
        }
    }

    public func setGroupEnabled(id: String, enabled: Bool) {
        var updated: [SourceGroup]?
        lock.lock()
        if let idx = _groups.firstIndex(where: { $0.id == id }), _groups[idx].enabled != enabled {
            _groups[idx].enabled = enabled
            saveLocked(_groups)
            updated = _groups
        }
        lock.unlock()

        if let updated {
            subject.send(updated)
        }
    }

    @discardableResult
    public func upsertCustomGroup(_ group: SourceGroup) -> Bool {
        guard Self.isValidCustomGroup(group) else { return false }
        let builtInIds = Set(Self.builtInDefaults.map(\.id))
        let safeId = (group.id.isEmpty || builtInIds.contains(group.id)) ? UUID().uuidString : group.id

        var updated: [SourceGroup]?
        lock.lock()
        var current = _groups
        var clean = SourceGroup(
            id: safeId,
            name: group.name.trimmingCharacters(in: .whitespacesAndNewlines),
            sources: group.sources,
            enabled: group.enabled,
            subscription: group.subscription,
            builtIn: false,
            script: group.script
        )

        var accepted = true
        if let sub = clean.subscription,
           let existingSubIdx = current.firstIndex(where: { !$0.builtIn && $0.subscription == sub }) {
            clean.enabled = current[existingSubIdx].enabled
            current[existingSubIdx] = clean
        } else if let existingIdIdx = current.firstIndex(where: { !$0.builtIn && $0.id == clean.id }) {
            current[existingIdIdx] = clean
        } else if current.contains(where: { $0.name.caseInsensitiveCompare(clean.name) == .orderedSame }) {
            accepted = false
        } else {
            current.append(clean)
        }

        if accepted {
            _groups = current
            saveLocked(current)
            updated = current
        }
        lock.unlock()

        if let updated {
            subject.send(updated)
            return true
        }
        return false
    }

    @discardableResult
    public func removeGroup(id: String) -> Bool {
        var updated: [SourceGroup]?
        lock.lock()
        if let idx = _groups.firstIndex(where: { $0.id == id && !$0.builtIn }) {
            _groups.remove(at: idx)
            saveLocked(_groups)
            updated = _groups
        }
        lock.unlock()

        if let updated {
            subject.send(updated)
            return true
        }
        return false
    }

    public func enabledGroups(for provider: String) -> [SourceGroup] {
        let normalized = provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        lock.lock()
        let snapshot = _groups
        lock.unlock()
        return snapshot.filter { group in
            group.enabled && group.sources.contains(where: { $0.provider == normalized })
        }
    }

    // MARK: - Validation

    public static func isPublicHttpsURL(_ value: String?) -> Bool {
        guard let value, let url = URL(string: value),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host.contains("."),
              !host.hasSuffix(".local"),
              host != "localhost",
              url.user == nil, url.password == nil else {
            return false
        }
        if let port = url.port, port != 443 { return false }
        // Reject raw IPv4/IPv6 loopback or numeric hosts
        let digitsAndDots = CharacterSet(charactersIn: "0123456789.")
        if host.unicodeScalars.allSatisfy({ digitsAndDots.contains($0) }) || host.contains(":") {
            return false
        }
        return true
    }

    public static func isValidCustomGroup(_ group: SourceGroup) -> Bool {
        let trimmedName = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, trimmedName.count <= 64 else { return false }
        guard !group.sources.isEmpty, group.sources.count <= 12 else { return false }
        if let sub = group.subscription, !isPublicHttpsURL(sub) { return false }

        if let script = group.script {
            guard !script.isEmpty, script.utf8.count <= maxScriptBytes else { return false }
            return group.sources.allSatisfy { allowedProviders.contains($0.provider) }
        }

        return group.sources.allSatisfy { src in
            allowedProviders.contains(src.provider) &&
                !src.urlPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                isPublicHttpsURL(src.url) &&
                src.url.contains("{id}")
        }
    }

    // MARK: - Persistence

    private static func loadAndMergeDefaults(url: URL) -> [SourceGroup] {
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([SourceGroup].self, from: data) else {
            return builtInDefaults
        }

        let mergedBuiltIns = builtInDefaults.map { def -> SourceGroup in
            var copy = def
            if let matched = saved.first(where: { $0.builtIn && ($0.id == def.id || $0.name == def.name) }) {
                copy.enabled = matched.enabled
            } else if (def.id == "builtin-gdstudio-intl" || def.id == "builtin-gdstudio-migu"),
                      let legacyGd = saved.first(where: { $0.builtIn && $0.id == "builtin-gdstudio" }) {
                copy.enabled = legacyGd.enabled
            }
            return copy
        }
        let customs = saved.filter { !$0.builtIn && isValidCustomGroup($0) }
        return mergedBuiltIns + customs
    }

    private func saveLocked(_ items: [SourceGroup]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("PrismFlow", isDirectory: true)
    }
}
