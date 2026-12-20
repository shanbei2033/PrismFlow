import Foundation
import XCTest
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

    // MARK: - AppSettings Backwards Compatibility with Removed Legacy Keys

    func testAppSettingsIgnoresRemovedLegacyLiveActivityKeysCleanly() throws {
        let legacyJSON = """
        {
          "themeMode": "light",
          "lyricFontSizePt": 34,
          "liveActivityEnabled": true,
          "inAppIslandBannerEnabled": false
        }
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.themeMode, .light)
        XCTAssertEqual(decoded.lyricFontSizePt, 34)
        XCTAssertTrue(decoded.liquidGlassEnabled)
    }
}
