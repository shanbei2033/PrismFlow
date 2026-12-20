import Foundation
import Security

/// Thread-safe credential store for NetEase Cloud Music session cookies (iOS Keychain)
/// and non-sensitive profile metadata (Application Support JSON).
///
/// Uses `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` so background audio playback can
/// refresh VIP streams without syncing sensitive session tokens to iCloud Keychain.
/// Falls back cleanly to an in-memory store when running in unsigned Simulator/XCTest
/// environments where Security framework returns `errSecMissingEntitlement` (-34018).
public final class KeychainCredentialStore: @unchecked Sendable {
    public static let defaultService = "io.github.shanbei2033.prismflow.credentials"
    public static let defaultCookieAccount = "netease.cookie"
    public static let shared = KeychainCredentialStore()

    private let service: String
    private let cookieAccount: String
    private let profileFileURL: URL

    private let lock = NSLock()
    private var inMemoryCookie: String?
    private var keychainFallbackActive: Bool

    public init(
        service: String = KeychainCredentialStore.defaultService,
        cookieAccount: String = KeychainCredentialStore.defaultCookieAccount,
        storageDirectory: URL? = nil,
        useInMemoryKeychain: Bool = false
    ) {
        self.service = service
        self.cookieAccount = cookieAccount
        let dir = storageDirectory ?? Self.defaultDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.profileFileURL = dir.appendingPathComponent("netease-profile-v1.json")
        self.keychainFallbackActive = useInMemoryKeychain
    }

    // MARK: - Cookie Sanitization

    /// Neutralizes CR/LF line breaks into cookie separators (`; `) and strips remaining control
    /// characters (NUL, etc.) to prevent HTTP header injection while preserving multi-line pasted cookies.
    public static func sanitizeCookieString(_ raw: String) -> String? {
        var buffer = String.UnicodeScalarView()
        buffer.reserveCapacity(raw.unicodeScalars.count)
        for scalar in raw.unicodeScalars {
            if scalar == "\r" || scalar == "\n" {
                buffer.append(";")
            } else if scalar.value >= 0x20 && scalar.value != 0x7F {
                buffer.append(scalar)
            }
        }
        let segments = String(buffer)
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !segments.isEmpty else { return nil }
        return segments.joined(separator: "; ")
    }

    // MARK: - Cookie Storage (Keychain)

    public var hasStoredCookie: Bool {
        loadCookie() != nil
    }

    /// Saves a sanitized cookie string to iOS Keychain (or clears it if empty/whitespace).
    public func saveCookie(_ rawCookie: String) {
        guard let sanitized = Self.sanitizeCookieString(rawCookie) else {
            clearCookie()
            return
        }

        lock.lock()
        defer { lock.unlock() }

        inMemoryCookie = sanitized
        guard !keychainFallbackActive else { return }

        let data = Data(sanitized.utf8)
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: cookieAccount
        ]

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return
        }

        if addStatus == errSecDuplicateItem {
            let updateAttributes: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
            let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttributes as CFDictionary)
            if updateStatus == errSecSuccess {
                return
            }
            if updateStatus == errSecMissingEntitlement {
                keychainFallbackActive = true
                return
            }
            // Recover from stale/mismatched Keychain attributes (e.g. re-sign or accessibility migration)
            // by deleting the old entry and re-inserting cleanly.
            _ = SecItemDelete(baseQuery as CFDictionary)
            let retryAddStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if retryAddStatus == errSecMissingEntitlement {
                keychainFallbackActive = true
            }
            return
        }

        if addStatus == errSecMissingEntitlement {
            keychainFallbackActive = true
        }
    }

    /// Loads the stored cookie string from iOS Keychain (falling back to in-memory cache when unsigned).
    public func loadCookie() -> String? {
        lock.lock()
        defer { lock.unlock() }

        if keychainFallbackActive {
            return inMemoryCookie
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: cookieAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        switch status {
        case errSecSuccess:
            if let data = result as? Data,
               let raw = String(data: data, encoding: .utf8),
               let sanitized = Self.sanitizeCookieString(raw) {
                inMemoryCookie = sanitized
                return sanitized
            }
            inMemoryCookie = nil
            return nil
        case errSecItemNotFound:
            inMemoryCookie = nil
            return nil
        case errSecMissingEntitlement:
            keychainFallbackActive = true
            return inMemoryCookie
        default:
            return inMemoryCookie
        }
    }

    /// Removes the stored cookie from iOS Keychain and memory.
    public func clearCookie() {
        lock.lock()
        defer { lock.unlock() }

        inMemoryCookie = nil
        guard !keychainFallbackActive else { return }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: cookieAccount
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecMissingEntitlement {
            keychainFallbackActive = true
        }
    }

    // MARK: - Profile Persistence (Non-Sensitive JSON)

    public func saveProfile(_ profile: NetEaseAccountProfile) {
        lock.lock()
        defer { lock.unlock() }

        let dir = profileFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(profile) else { return }
        try? data.write(to: profileFileURL, options: [.atomic])
    }

    public func loadProfile() -> NetEaseAccountProfile? {
        lock.lock()
        defer { lock.unlock() }

        guard let data = try? Data(contentsOf: profileFileURL),
              let profile = try? JSONDecoder().decode(NetEaseAccountProfile.self, from: data),
              !profile.userId.isEmpty else {
            return nil
        }
        return profile
    }

    public func clearProfile() {
        lock.lock()
        defer { lock.unlock() }

        try? FileManager.default.removeItem(at: profileFileURL)
    }

    // MARK: - Combined Lifecycle

    public func clearAll() {
        clearCookie()
        clearProfile()
    }

    private static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("PrismFlow", isDirectory: true)
    }
}
