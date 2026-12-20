import Foundation
import XCTest
#if canImport(ActivityKit)
import ActivityKit
#endif
@testable import PrismFlow

final class Round6CoreTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismFlowRound6Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - KeychainCredentialStore

    func testKeychainCredentialStoreInMemoryCookieAndPersistedProfileLifecycle() throws {
        let store = KeychainCredentialStore(
            service: "io.github.shanbei2033.prismflow.test.\(UUID().uuidString)",
            storageDirectory: tempDir,
            useInMemoryKeychain: true
        )

        XCTAssertFalse(store.hasStoredCookie)
        XCTAssertNil(store.loadCookie())
        XCTAssertNil(store.loadProfile())

        // Save cookie with surrounding whitespace & CR/LF injection characters -> sanitized
        store.saveCookie("  MUSIC_U=abc123;\r\n__csrf=xyz789  \n")
        XCTAssertTrue(store.hasStoredCookie)
        XCTAssertEqual(store.loadCookie(), "MUSIC_U=abc123; __csrf=xyz789")

        // Multi-line pasted cookie without trailing semicolons stays cleanly separated
        XCTAssertEqual(
            KeychainCredentialStore.sanitizeCookieString("MUSIC_U=line1\n__csrf=line2\r\nNMTID=line3"),
            "MUSIC_U=line1; __csrf=line2; NMTID=line3"
        )

        // Update existing cookie
        store.saveCookie("MUSIC_U=updated_token_999")
        XCTAssertEqual(store.loadCookie(), "MUSIC_U=updated_token_999")

        // Save non-sensitive profile and verify persistence across reload
        let profile = NetEaseAccountProfile(
            userId: "12345678",
            nickname: "PrismVIP",
            avatarUrl: "https://p1.music.126.net/avatar/123.jpg",
            vipType: 11
        )
        store.saveProfile(profile)
        XCTAssertEqual(store.loadProfile(), profile)

        let reloaded = KeychainCredentialStore(
            service: "io.github.shanbei2033.prismflow.test.\(UUID().uuidString)",
            storageDirectory: tempDir,
            useInMemoryKeychain: true
        )
        XCTAssertEqual(reloaded.loadProfile(), profile)

        // Saving whitespace-only cookie clears stored cookie
        store.saveCookie("   \r\n  ")
        XCTAssertFalse(store.hasStoredCookie)
        XCTAssertNil(store.loadCookie())

        // clearAll removes both cookie and persisted profile
        store.saveCookie("MUSIC_U=temp")
        store.clearAll()
        XCTAssertNil(store.loadCookie())
        XCTAssertNil(store.loadProfile())
        XCTAssertNil(reloaded.loadProfile())
    }

    func testKeychainCredentialStoreSystemSecurityOrGracefulFallback() {
        let uniqueService = "io.github.shanbei2033.prismflow.sec-test.\(UUID().uuidString)"
        let store = KeychainCredentialStore(
            service: uniqueService,
            storageDirectory: tempDir,
            useInMemoryKeychain: false
        )
        defer { store.clearAll() }

        store.saveCookie("MUSIC_U=first_value")
        XCTAssertEqual(store.loadCookie(), "MUSIC_U=first_value")

        // Updating an already-stored entry must succeed (either Keychain update or fallback)
        store.saveCookie("MUSIC_U=second_value")
        XCTAssertEqual(store.loadCookie(), "MUSIC_U=second_value")

        store.clearCookie()
        XCTAssertNil(store.loadCookie())
    }

    func testKeychainCredentialStoreSanitizeCookieAndEmptyProfileRejection() {
        XCTAssertNil(KeychainCredentialStore.sanitizeCookieString(""))
        XCTAssertNil(KeychainCredentialStore.sanitizeCookieString(" \t\r\n "))
        XCTAssertEqual(
            KeychainCredentialStore.sanitizeCookieString("MUSIC_U=ok\0; os=pc\r\n"),
            "MUSIC_U=ok; os=pc"
        )

        let store = KeychainCredentialStore(storageDirectory: tempDir, useInMemoryKeychain: true)
        store.saveProfile(NetEaseAccountProfile(userId: "", nickname: "Ghost", vipType: 0))
        XCTAssertNil(store.loadProfile())
    }

    // MARK: - NetEaseAccountModels

    func testNetEaseAccountModelsVipFlagsAndDecodeIfPresent() throws {
        let freeProfile = NetEaseAccountProfile(userId: "1", nickname: "Free", vipType: 0)
        XCTAssertFalse(freeProfile.isVip)

        let vipProfile = NetEaseAccountProfile(userId: "2", nickname: "VIP", avatarUrl: "https://example.com/a.jpg", vipType: 11)
        XCTAssertTrue(vipProfile.isVip)

        let encoded = try JSONEncoder().encode(vipProfile)
        let decoded = try JSONDecoder().decode(NetEaseAccountProfile.self, from: encoded)
        XCTAssertEqual(decoded, vipProfile)

        // Backwards-compatible decodeIfPresent on empty JSON
        let minimal = try JSONDecoder().decode(NetEaseAccountProfile.self, from: Data("{}".utf8))
        XCTAssertEqual(minimal.userId, "")
        XCTAssertEqual(minimal.nickname, "")
        XCTAssertNil(minimal.avatarUrl)
        XCTAssertEqual(minimal.vipType, 0)
        XCTAssertFalse(minimal.isVip)

        // Snapshot authentication states
        XCTAssertFalse(NetEaseAccountSnapshot.disconnected.isAuthenticated)
        XCTAssertFalse(NetEaseAccountSnapshot.disconnected.isVipAuthenticated)

        let authNoProfile = NetEaseAccountSnapshot(state: .authenticated, profile: nil)
        XCTAssertFalse(authNoProfile.isAuthenticated)

        let authFree = NetEaseAccountSnapshot(state: .authenticated, profile: freeProfile, lastVerifiedAtMs: 1_700_000_000_000)
        XCTAssertTrue(authFree.isAuthenticated)
        XCTAssertFalse(authFree.isVipAuthenticated)

        let authVip = NetEaseAccountSnapshot(state: .authenticated, profile: vipProfile, lastVerifiedAtMs: 1_700_000_000_000)
        XCTAssertTrue(authVip.isAuthenticated)
        XCTAssertTrue(authVip.isVipAuthenticated)

        let expires = Date(timeIntervalSince1970: 1_800_000_000)
        let challenge = NetEaseQrChallenge(key: "qr-key-1", qrURL: "https://music.163.com/login?codekey=qr-key-1", expiresAt: expires)
        XCTAssertEqual(challenge.key, "qr-key-1")
        XCTAssertEqual(challenge.expiresAt, expires)
    }

    // MARK: - PrismLiveActivityAttributes

    #if canImport(ActivityKit)
    func testLiveActivityContentStateSerializationArtworkCapAnd4KBActivityKitBudget() throws {
        let attributes = PrismLiveActivityAttributes(trackId: "netease:65528")
        XCTAssertEqual(attributes.trackId, "netease:65528")
        XCTAssertEqual(PrismLiveActivityAttributes.ContentState.maxCoverJPEGBytes, 2_400)

        let baseTime = Date(timeIntervalSince1970: 1_750_000_000)
        let maxValidBytes = Data(repeating: 0xFF, count: PrismLiveActivityAttributes.ContentState.maxCoverJPEGBytes)
        let state = PrismLiveActivityAttributes.ContentState(
            trackTitle: "十年",
            artist: "陈奕迅",
            isPlaying: true,
            coverJPEGData: maxValidBytes,
            accentHex: 0x38BDF8,
            lyricLine: "如果那两个字没有颤抖",
            elapsedSeconds: 45,
            durationSeconds: 200,
            updatedAt: baseTime
        )
        XCTAssertEqual(state.coverJPEGData?.count, PrismLiveActivityAttributes.ContentState.maxCoverJPEGBytes)
        XCTAssertEqual(state.lyricLine, "如果那两个字没有颤抖")

        // Codable round-trip (Base64URL eliminates `\/` JSON escaping even for 100% 0xFF bytes)
        let encoded = try JSONEncoder().encode(state)
        XCTAssertLessThanOrEqual(encoded.count, 4_096)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("\\/"))
        let decoded = try JSONDecoder().decode(PrismLiveActivityAttributes.ContentState.self, from: encoded)
        XCTAssertEqual(decoded, state)

        // Base64URL padding round-trip for non-multiple-of-3 byte lengths (remainder 1 and 2)
        for length in [2_398, 2_399] {
            let oddBytes = Data((0..<length).map { UInt8(($0 * 37) & 0xFF) })
            let oddState = PrismLiveActivityAttributes.ContentState(
                trackTitle: "Odd \(length)",
                artist: "Artist",
                isPlaying: true,
                coverJPEGData: oddBytes,
                updatedAt: baseTime
            )
            let oddEncoded = try JSONEncoder().encode(oddState)
            XCTAssertLessThanOrEqual(oddEncoded.count, 4_096)
            let oddDecoded = try JSONDecoder().decode(PrismLiveActivityAttributes.ContentState.self, from: oddEncoded)
            XCTAssertEqual(oddDecoded.coverJPEGData, oddBytes)
        }

        // Worst-case CJK title/artist/lyric + max 2,400B JPEG MUST encode strictly <= 4,096 bytes (ActivityKit ceiling)
        let worstCaseCJK = PrismLiveActivityAttributes.ContentState(
            trackTitle: String(repeating: "繁", count: 120),
            artist: String(repeating: "星", count: 100),
            isPlaying: true,
            coverJPEGData: maxValidBytes,
            accentHex: 0xFFFFFF,
            lyricLine: String(repeating: "韵", count: 160),
            elapsedSeconds: 1234.56,
            durationSeconds: 5678.91,
            updatedAt: baseTime
        )
        XCTAssertEqual(worstCaseCJK.trackTitle.count, PrismLiveActivityAttributes.ContentState.maxTitleCharacters)
        XCTAssertEqual(worstCaseCJK.artist.count, PrismLiveActivityAttributes.ContentState.maxArtistCharacters)
        XCTAssertEqual(worstCaseCJK.lyricLine?.count, PrismLiveActivityAttributes.ContentState.maxLyricCharacters)
        let encodedWorstCaseCJK = try JSONEncoder().encode(worstCaseCJK)
        XCTAssertLessThanOrEqual(encodedWorstCaseCJK.count, 4_096)

        // Worst-case 4-byte emoji strings + max 2,400B JPEG MUST also stay <= 4,096 bytes
        let worstCaseEmoji = PrismLiveActivityAttributes.ContentState(
            trackTitle: String(repeating: "🎵", count: 120),
            artist: String(repeating: "🌟", count: 100),
            isPlaying: true,
            coverJPEGData: maxValidBytes,
            accentHex: 0xFFFFFF,
            lyricLine: String(repeating: "✨", count: 160),
            elapsedSeconds: .nan,
            durationSeconds: .infinity,
            updatedAt: baseTime
        )
        XCTAssertEqual(worstCaseEmoji.elapsedSeconds, 0)
        XCTAssertEqual(worstCaseEmoji.durationSeconds, 0)
        let encodedWorstCaseEmoji = try JSONEncoder().encode(worstCaseEmoji)
        XCTAssertLessThanOrEqual(encodedWorstCaseEmoji.count, 4_096)

        // Oversized cover (> 2,400 bytes) must be dropped in init(...)
        let oversizedBytes = Data(repeating: 0xD8, count: PrismLiveActivityAttributes.ContentState.maxCoverJPEGBytes + 1)
        let oversizedState = PrismLiveActivityAttributes.ContentState(
            trackTitle: "Big Art",
            artist: "Artist",
            isPlaying: false,
            coverJPEGData: oversizedBytes,
            lyricLine: "   ",
            elapsedSeconds: -5,
            durationSeconds: -10
        )
        XCTAssertNil(oversizedState.coverJPEGData)
        XCTAssertNil(oversizedState.lyricLine)
        XCTAssertEqual(oversizedState.elapsedSeconds, 0)
        XCTAssertEqual(oversizedState.durationSeconds, 0)
        XCTAssertEqual(oversizedState.progressFraction(at: baseTime), 0)

        // Empty cover bytes also normalized to nil
        let emptyArtState = PrismLiveActivityAttributes.ContentState(
            trackTitle: "Empty Art",
            artist: "Artist",
            isPlaying: false,
            coverJPEGData: Data()
        )
        XCTAssertNil(emptyArtState.coverJPEGData)

        // Oversized cover & overlong CJK fields injected via raw JSON must also be clamped/dropped by init(from decoder:)
        let oversizedBase64 = oversizedBytes.base64EncodedString()
        let longTitle = String(repeating: "歌", count: 90)
        let longArtist = String(repeating: "唱", count: 90)
        let rawJSON = """
        {
          "trackTitle": "\(longTitle)",
          "artist": "\(longArtist)",
          "isPlaying": true,
          "coverJPEGData": "\(oversizedBase64)",
          "lyricLine": "  \\n  "
        }
        """
        let decodedOversized = try JSONDecoder().decode(
            PrismLiveActivityAttributes.ContentState.self,
            from: Data(rawJSON.utf8)
        )
        XCTAssertEqual(decodedOversized.trackTitle.count, PrismLiveActivityAttributes.ContentState.maxTitleCharacters)
        XCTAssertEqual(decodedOversized.artist.count, PrismLiveActivityAttributes.ContentState.maxArtistCharacters)
        XCTAssertNil(decodedOversized.coverJPEGData)
        XCTAssertNil(decodedOversized.lyricLine)

        // Minimal legacy JSON decodeIfPresent
        let minimalState = try JSONDecoder().decode(
            PrismLiveActivityAttributes.ContentState.self,
            from: Data("{}".utf8)
        )
        XCTAssertEqual(minimalState.trackTitle, "")
        XCTAssertEqual(minimalState.accentHex, 0x7C6FF6)
        XCTAssertFalse(minimalState.isPlaying)

        // Deterministic progressFraction when playing vs paused
        XCTAssertEqual(state.progressFraction(at: baseTime.addingTimeInterval(55)), 0.5, accuracy: 0.0001)
        XCTAssertEqual(state.progressFraction(at: baseTime.addingTimeInterval(500)), 1.0, accuracy: 0.0001)

        let pausedState = PrismLiveActivityAttributes.ContentState(
            trackTitle: "Paused",
            artist: "Artist",
            isPlaying: false,
            elapsedSeconds: 50,
            durationSeconds: 200,
            updatedAt: baseTime
        )
        XCTAssertEqual(pausedState.progressFraction(at: baseTime.addingTimeInterval(100)), 0.25, accuracy: 0.0001)
    }
    #endif

    // MARK: - 8-Group Mainland China MusicSourcesStore

    func testMusicSourcesEightBuiltInMainlandChinaGroupsAndMigration() throws {
        let store = MusicSourcesStore(storageDirectory: tempDir)
        let expectedIds = [
            "builtin-netease-direct",
            "builtin-gdstudio",
            "builtin-gdstudio-intl",
            "builtin-gdstudio-migu",
            "builtin-china-direct",
            "builtin-oiapi-netease",
            "builtin-xunhuisi-qq",
            "builtin-meting-fallback"
        ]
        XCTAssertEqual(store.groups.count, 8)
        XCTAssertEqual(store.groups.map(\.id), expectedIds)
        XCTAssertTrue(store.groups.allSatisfy { $0.builtIn && $0.enabled })

        // GDStudio group helper covers all 3 GDStudio presets and none of the others
        let gdIds = Set(store.groups.filter(\.isGdStudioGroup).map(\.id))
        XCTAssertEqual(gdIds, ["builtin-gdstudio", "builtin-gdstudio-intl", "builtin-gdstudio-migu"])

        // Every built-in source uses public HTTPS with {id} template and allowed provider
        for group in store.groups {
            XCTAssertFalse(group.sources.isEmpty)
            for source in group.sources {
                XCTAssertTrue(MusicSourcesStore.allowedProviders.contains(source.provider))
                XCTAssertTrue(MusicSourcesStore.isPublicHttpsURL(source.url))
                XCTAssertTrue(source.url.contains("{id}"))
            }
            // Built-ins cannot be removed
            XCTAssertFalse(store.removeGroup(id: group.id))
        }

        // Full China provider coverage across built-ins
        for provider in ["netease", "qq", "kuwo", "migu", "kugou", "joox"] {
            XCTAssertFalse(store.enabledGroups(for: provider).isEmpty, "Expected built-in source for \(provider)")
        }

        // Simulate upgrading from Round 5 (5 built-ins, with custom toggles + custom user group)
        let round5Saved: [SourceGroup] = [
            SourceGroup(id: "builtin-gdstudio", name: "GDStudio · 网易云 & 酷我", sources: [MusicSource(name: "N", provider: "netease", url: "https://music-api.gdstudio.xyz/api.php?id={id}")], enabled: true, builtIn: true),
            SourceGroup(id: "builtin-gdstudio-intl", name: "GDStudio · JOOX & QQ", sources: [MusicSource(name: "Q", provider: "qq", url: "https://music-api.gdstudio.xyz/api.php?id={id}")], enabled: false, builtIn: true),
            SourceGroup(id: "builtin-oiapi-netease", name: "溯音 · NetEase (OIAPI)", sources: [MusicSource(name: "O", provider: "netease", url: "https://oiapi.net/api/Music_163?id={id}")], enabled: true, builtIn: true),
            SourceGroup(id: "builtin-xunhuisi-qq", name: "轻量 · QQ Music (Xunhuisi)", sources: [MusicSource(name: "X", provider: "qq", url: "https://api.xunhuisi.store/API/QQMusic/Song.php?mid={id}")], enabled: false, builtIn: true),
            SourceGroup(id: "builtin-meting-fallback", name: "Meting · 网易云 & QQ 备用", sources: [MusicSource(name: "M", provider: "netease", url: "https://api.i-meto.com/meting/api?id={id}")], enabled: false, builtIn: true),
            SourceGroup(id: "custom-user-1", name: "User Custom Source", sources: [MusicSource(name: "Custom", provider: "netease", url: "https://custom.example.com/song?id={id}", urlPath: "url")], enabled: true, builtIn: false)
        ]
        let migrationDir = tempDir.appendingPathComponent("round5-migration", isDirectory: true)
        try FileManager.default.createDirectory(at: migrationDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(round5Saved).write(to: migrationDir.appendingPathComponent("music-sources-v1.json"))

        let migrated = MusicSourcesStore(storageDirectory: migrationDir)
        XCTAssertEqual(migrated.groups.count, 9) // 8 built-ins + 1 custom
        XCTAssertEqual(migrated.groups.first(where: { $0.id == "builtin-netease-direct" })?.enabled, true)
        XCTAssertEqual(migrated.groups.first(where: { $0.id == "builtin-gdstudio" })?.enabled, true)
        XCTAssertEqual(migrated.groups.first(where: { $0.id == "builtin-gdstudio-intl" })?.enabled, false)
        XCTAssertEqual(migrated.groups.first(where: { $0.id == "builtin-gdstudio-migu" })?.enabled, true)
        XCTAssertEqual(migrated.groups.first(where: { $0.id == "builtin-china-direct" })?.enabled, true)
        XCTAssertEqual(migrated.groups.first(where: { $0.id == "builtin-xunhuisi-qq" })?.enabled, false)
        XCTAssertEqual(migrated.groups.first(where: { $0.id == "builtin-meting-fallback" })?.enabled, false)
        XCTAssertTrue(migrated.groups.contains(where: { $0.id == "custom-user-1" && !$0.builtIn && $0.enabled }))
    }

    // MARK: - AppSettings Round 6 Dynamic Island & Live Activity Toggles

    func testAppSettingsLiveActivityAndInAppIslandDefaultsAndPersistence() throws {
        let suiteName = "PrismFlowRound6Settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(legacy.liveActivityEnabled)
        XCTAssertTrue(legacy.inAppIslandBannerEnabled)

        let store = AppSettingsStore(userDefaults: defaults)
        XCTAssertTrue(store.settings.liveActivityEnabled)
        XCTAssertTrue(store.settings.inAppIslandBannerEnabled)

        store.update {
            $0.liveActivityEnabled = false
            $0.inAppIslandBannerEnabled = false
        }

        let reloaded = AppSettingsStore(userDefaults: defaults)
        XCTAssertFalse(reloaded.settings.liveActivityEnabled)
        XCTAssertFalse(reloaded.settings.inAppIslandBannerEnabled)
    }
}
