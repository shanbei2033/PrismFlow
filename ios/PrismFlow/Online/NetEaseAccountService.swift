import Combine
import Foundation

// MARK: - NetEase QR / Cookie Login Pure Parsers (Desktop PrismWave Parity)

public struct NetEaseQrPollOutcome: Equatable, Sendable {
    public let state: NetEaseAuthState
    public let cookieHeader: String?
    public let nickname: String?
    public let avatarUrl: String?

    public init(
        state: NetEaseAuthState,
        cookieHeader: String? = nil,
        nickname: String? = nil,
        avatarUrl: String? = nil
    ) {
        self.state = state
        self.cookieHeader = cookieHeader
        self.nickname = nickname
        self.avatarUrl = avatarUrl
    }
}

public enum NetEaseAccountError: Error, LocalizedError, Sendable {
    case networkUnavailable
    case invalidChallengeResponse
    case httpFailure(Int)
    case invalidCookie

    public var errorDescription: String? {
        switch self {
        case .networkUnavailable: return "网络不可用，无法连接网易云音乐"
        case .invalidChallengeResponse: return "未能获取网易云登录二维码，请稍后重试"
        case .httpFailure(let code): return "网易云登录服务返回异常（HTTP \(code)），请稍后重试"
        case .invalidCookie: return "未检测到有效的 MUSIC_U 登录凭证"
        }
    }
}

private let netEaseAllowedCookieKeys: Set<String> = ["music_u", "music_a", "__csrf", "nmtid"]
private let netEaseCookiePairRegex = try! NSRegularExpression(
    pattern: #"(?:^|[,;\s])(MUSIC_U|MUSIC_A|__csrf|NMTID)=([^;,\r\n]+)"#,
    options: .caseInsensitive
)

/// Extracts and canonicalizes NetEase authentication cookies (`MUSIC_U`, `MUSIC_A`, `__csrf`, `NMTID`) from:
/// - HTTP `Set-Cookie` headers (handling multi-cookie comma-joins & `Expires=Wed, ...` commas safely)
/// - JSON `cookie` string returned by NetEase QR poll `803`
/// - User-pasted full cookie header (`MUSIC_U=...; __csrf=...`)
/// - Bare `MUSIC_U` token value pasted directly without key prefix
public func extractNetEaseCookies(from rawSources: [String]) -> String? {
    var collected: [String: (name: String, value: String)] = [:]

    for raw in rawSources {
        guard let sanitized = KeychainCredentialStore.sanitizeCookieString(raw) else { continue }

        // Support pasting a bare MUSIC_U hex/alphanumeric token directly (no '=' or ';').
        if !sanitized.contains("=") && !sanitized.contains(";") && sanitized.count >= 20 &&
            !sanitized.contains(where: \.isWhitespace) {
            if collected["music_u"] == nil {
                collected["music_u"] = ("MUSIC_U", sanitized)
            }
            continue
        }

        let range = NSRange(sanitized.startIndex..<sanitized.endIndex, in: sanitized)
        for match in netEaseCookiePairRegex.matches(in: sanitized, range: range) {
            guard let keyRange = Range(match.range(at: 1), in: sanitized),
                  let valRange = Range(match.range(at: 2), in: sanitized) else { continue }
            let rawKey = String(sanitized[keyRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            let rawVal = String(sanitized[valRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            let lowerKey = rawKey.lowercased()
            let lowerVal = rawVal.lowercased()
            guard netEaseAllowedCookieKeys.contains(lowerKey),
                  !rawVal.isEmpty,
                  lowerVal != "deleted",
                  lowerVal != "null" else { continue }

            let canonicalName: String
            switch lowerKey {
            case "music_u": canonicalName = "MUSIC_U"
            case "music_a": canonicalName = "MUSIC_A"
            case "__csrf": canonicalName = "__csrf"
            case "nmtid": canonicalName = "NMTID"
            default: canonicalName = rawKey
            }
            collected[lowerKey] = (canonicalName, rawVal)
        }
    }

    // Require MUSIC_U for an authenticated user session (MUSIC_A alone is an anonymous visitor token).
    guard let musicU = collected["music_u"], !musicU.value.isEmpty else {
        return nil
    }

    var ordered: [String] = ["\(musicU.name)=\(musicU.value)"]
    if let musicA = collected["music_a"] {
        ordered.append("\(musicA.name)=\(musicA.value)")
    }
    if let csrf = collected["__csrf"] {
        ordered.append("\(csrf.name)=\(csrf.value)")
    }
    if let nmtid = collected["nmtid"] {
        ordered.append("\(nmtid.name)=\(nmtid.value)")
    }
    return ordered.joined(separator: "; ")
}

/// Merges newly refreshed `Set-Cookie` headers over an existing cookie header (old first, refreshed last).
/// Returns `nil` when `setCookies` did not contain a valid refreshed `MUSIC_U` token.
public func mergeRefreshedNetEaseCookies(existing: String, setCookies: [String]) -> String? {
    guard extractNetEaseCookies(from: setCookies) != nil else { return nil }
    return extractNetEaseCookies(from: [existing] + setCookies)
}

public func parseNetEaseQrKeyResponse(data: Data) -> String? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return nil
    }
    let direct = jsonString(root["unikey"])
    if !direct.isEmpty { return direct }
    if let dataObj = root["data"] as? [String: Any] {
        let nested = jsonString(dataObj["unikey"])
        if !nested.isEmpty { return nested }
    }
    return nil
}

public func parseNetEaseQrPollResponse(data: Data, setCookieHeaders: [String] = []) -> NetEaseQrPollOutcome {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return NetEaseQrPollOutcome(state: .failed("登录响应解析失败"))
    }
    let code = jsonInt(root["code"], default: -1)
    let container = (root["data"] as? [String: Any]) ?? root
    let profileObj = container["profile"] as? [String: Any]
    let nickname = usefulTag(jsonString(profileObj?["nickname"]))
        ?? usefulTag(jsonString(container["nickname"]))
    let avatarUrl = normalizeOnlineMediaURL(jsonString(profileObj?["avatarUrl"]))
        ?? normalizeOnlineMediaURL(jsonString(container["avatarUrl"]))

    switch code {
    case 800:
        return NetEaseQrPollOutcome(state: .expired)
    case 801:
        return NetEaseQrPollOutcome(state: .waitingForScan)
    case 802:
        return NetEaseQrPollOutcome(state: .scanned, nickname: nickname, avatarUrl: avatarUrl)
    case 803:
        var cookieSources = setCookieHeaders
        let bodyCookie = jsonString(root["cookie"])
        if !bodyCookie.isEmpty { cookieSources.insert(bodyCookie, at: 0) }
        if let nestedCookie = (root["data"] as? [String: Any]).map({ jsonString($0["cookie"]) }), !nestedCookie.isEmpty {
            cookieSources.insert(nestedCookie, at: 0)
        }
        guard let canonicalCookie = extractNetEaseCookies(from: cookieSources) else {
            return NetEaseQrPollOutcome(state: .failed("未获取到有效登录凭证，请重试"))
        }
        return NetEaseQrPollOutcome(
            state: .authenticated,
            cookieHeader: canonicalCookie,
            nickname: nickname,
            avatarUrl: avatarUrl
        )
    default:
        let msg = usefulTag(jsonString(root["message"])) ?? "登录服务暂时不可用"
        return NetEaseQrPollOutcome(state: .failed(msg))
    }
}

public func parseNetEaseAccountProfile(data: Data) -> NetEaseAccountProfile? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          jsonInt(root["code"], default: -1) == 200 else {
        return nil
    }
    let container = (root["data"] as? [String: Any]) ?? root
    let account = container["account"] as? [String: Any]
    let profile = container["profile"] as? [String: Any]
    guard account != nil || profile != nil else { return nil }

    let accountId = jsonStringOrNumber(account?["id"])
    let profileId = jsonStringOrNumber(profile?["userId"])
    let userId = !accountId.isEmpty ? accountId : profileId
    guard !userId.isEmpty, userId != "0" else { return nil }

    let nicknameRaw = jsonString(profile?["nickname"])
    let accountUser = jsonString(account?["userName"])
    let nickname = !nicknameRaw.isEmpty ? nicknameRaw : (!accountUser.isEmpty ? accountUser : "网易云用户")
    let avatarUrl = normalizeOnlineMediaURL(jsonString(profile?["avatarUrl"]))
    let vipType = max(jsonInt(account?["vipType"]), jsonInt(profile?["vipType"]))

    return NetEaseAccountProfile(
        userId: userId,
        nickname: nickname,
        avatarUrl: avatarUrl,
        vipType: vipType
    )
}

// MARK: - NetEaseAccountService

public final class NetEaseAccountService: NetEaseAccountServiceProtocol, @unchecked Sendable {
    public static let shared = NetEaseAccountService()

    public static let qrUnikeyEndpoint = "https://interface.music.163.com/api/login/qrcode/unikey"
    public static let qrPollEndpoint = "https://interface.music.163.com/api/login/qrcode/client/login"
    public static let qrChallengeFormBody = "type=3"
    private static let accountGetEndpoint = "https://interface.music.163.com/api/nuser/account/get"
    private static let tokenRefreshEndpoint = "https://interface.music.163.com/api/login/token/refresh"

    public static func qrPollFormBody(key: String) -> String {
        "key=\(urlEncodeQueryComponent(key))&type=3"
    }

    private enum AccountProfileFetchOutcome: Sendable {
        case valid(NetEaseAccountProfile)
        case invalidSession
        case networkError
    }

    private let credentialStore: KeychainCredentialStore
    private let session: URLSession
    private let lock = NSLock()
    private var _snapshot: NetEaseAccountSnapshot
    private let subject: CurrentValueSubject<NetEaseAccountSnapshot, Never>

    public var snapshot: NetEaseAccountSnapshot {
        lock.withLock { _snapshot }
    }

    public var snapshotPublisher: AnyPublisher<NetEaseAccountSnapshot, Never> {
        subject.eraseToAnyPublisher()
    }

    public var isVipAuthenticated: Bool {
        snapshot.isVipAuthenticated
    }

    public init(credentialStore: KeychainCredentialStore = .shared) {
        self.credentialStore = credentialStore

        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 8.0
        config.timeoutIntervalForResource = 12.0
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        self.session = URLSession(configuration: config)

        let storedCookie = credentialStore.loadCookie()
        let storedProfile = credentialStore.loadProfile()
        let initial: NetEaseAccountSnapshot
        if storedCookie != nil, let storedProfile {
            initial = NetEaseAccountSnapshot(
                state: .authenticated,
                profile: storedProfile,
                lastVerifiedAtMs: nil
            )
        } else {
            initial = .disconnected
        }
        self._snapshot = initial
        self.subject = CurrentValueSubject(initial)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func currentCookieHeader() -> String? {
        credentialStore.loadCookie()
    }

    // MARK: - QR Login Challenge & Polling

    public func createQrChallenge() async throws -> NetEaseQrChallenge {
        guard let url = URL(string: Self.qrUnikeyEndpoint) else {
            throw NetEaseAccountError.invalidChallengeResponse
        }
        // Match Desktop OnlineAccountService.cs: type=3 form parameter strictly in POST body (never duplicated in URL query string).
        var request = Self.baseRequest(url: url, method: "POST")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.qrChallengeFormBody.utf8)

        let (data, http) = try await send(request)
        guard (200...299).contains(http.statusCode) else {
            let err = NetEaseAccountError.httpFailure(http.statusCode)
            publish(NetEaseAccountSnapshot(state: .failed(err.localizedDescription), profile: snapshot.profile, lastVerifiedAtMs: snapshot.lastVerifiedAtMs))
            throw err
        }
        guard let key = parseNetEaseQrKeyResponse(data: data) else {
            let err = NetEaseAccountError.invalidChallengeResponse
            publish(NetEaseAccountSnapshot(state: .failed(err.localizedDescription), profile: snapshot.profile, lastVerifiedAtMs: snapshot.lastVerifiedAtMs))
            throw err
        }

        let qrURL = "https://music.163.com/login?codekey=\(urlEncodeQueryComponent(key))"
        let challenge = NetEaseQrChallenge(
            key: key,
            qrURL: qrURL,
            expiresAt: Date().addingTimeInterval(300)
        )
        publish(NetEaseAccountSnapshot(state: .waitingForScan, profile: snapshot.profile, lastVerifiedAtMs: snapshot.lastVerifiedAtMs))
        return challenge
    }

    public func pollQrChallenge(key: String) async -> NetEaseAccountSnapshot {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty,
              let url = URL(string: Self.qrPollEndpoint) else {
            return publish(NetEaseAccountSnapshot(state: .failed("二维码参数无效，请点击刷新")))
        }

        var request = Self.baseRequest(url: url, method: "POST")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.qrPollFormBody(key: trimmedKey).utf8)

        do {
            let (data, http) = try await send(request)
            guard (200...299).contains(http.statusCode) else {
                return publish(NetEaseAccountSnapshot(state: .failed("登录服务返回 HTTP \(http.statusCode)，请稍后重试")))
            }
            let cookieHeaders = Self.extractSetCookieStrings(from: http, url: url)
            let outcome = parseNetEaseQrPollResponse(data: data, setCookieHeaders: cookieHeaders)

            switch outcome.state {
            case .authenticated:
                guard let cookieHeader = outcome.cookieHeader else {
                    return publish(NetEaseAccountSnapshot(state: .failed("未获取到有效登录凭证，请重新扫码")))
                }
                credentialStore.saveCookie(cookieHeader)
                var fetchedProfile: NetEaseAccountProfile?
                let firstProfileFetch = await fetchAccountProfile(cookieHeader: cookieHeader)
                switch firstProfileFetch {
                case .valid(let p):
                    fetchedProfile = p
                case .networkError:
                    // Retry profile fetch once after 350ms so a newly signed-in VIP user doesn't land with vipType: 0 on a brief blip.
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    if case let .valid(p) = await fetchAccountProfile(cookieHeader: cookieHeader) {
                        fetchedProfile = p
                    }
                case .invalidSession:
                    fetchedProfile = nil
                }
                let effectiveProfile = fetchedProfile ?? NetEaseAccountProfile(
                    userId: "netease",
                    nickname: outcome.nickname ?? "网易云用户",
                    avatarUrl: outcome.avatarUrl,
                    vipType: 0
                )
                credentialStore.saveProfile(effectiveProfile)
                OnlinePlaybackResolver.shared.invalidateCache()
                OnlineLookupDiagnostics.shared.record(OnlineLookupDiagnostic(
                    provider: "netease-auth", status: 200, parse: "valid", failure: .none
                ))
                return publish(NetEaseAccountSnapshot(
                    state: .authenticated,
                    profile: effectiveProfile,
                    lastVerifiedAtMs: wallMillis()
                ))

            case .waitingForScan, .scanned, .expired:
                return publish(NetEaseAccountSnapshot(
                    state: outcome.state,
                    profile: outcome.nickname != nil
                        ? NetEaseAccountProfile(userId: "", nickname: outcome.nickname!, avatarUrl: outcome.avatarUrl, vipType: 0)
                        : snapshot.profile,
                    lastVerifiedAtMs: snapshot.lastVerifiedAtMs
                ))

            case .failed(let message):
                return publish(NetEaseAccountSnapshot(state: .failed(message)))

            case .disconnected:
                return publish(.disconnected)
            }
        } catch is CancellationError {
            return snapshot
        } catch let urlError as URLError where urlError.code == .cancelled || urlError.code == .networkConnectionLost || urlError.code == .timedOut {
            // Switching to NetEase App on the same iPhone briefly suspends background sockets; keep waiting/scanned state cleanly.
            let current = snapshot
            if current.state == .waitingForScan || current.state == .scanned {
                return current
            }
            return publish(NetEaseAccountSnapshot(state: .failed("网络连接中断，请返回重试")))
        } catch {
            return publish(NetEaseAccountSnapshot(state: .failed("网络请求失败，请检查网络后重试")))
        }
    }

    // MARK: - Cookie Login, Profile Refresh & Sign Out

    public func loginWithCookie(_ rawCookie: String) async -> NetEaseAccountSnapshot {
        guard let canonicalCookie = extractNetEaseCookies(from: [rawCookie]) else {
            return publish(NetEaseAccountSnapshot(
                state: .failed("未找到有效的 MUSIC_U Cookie"),
                profile: snapshot.profile,
                lastVerifiedAtMs: snapshot.lastVerifiedAtMs
            ))
        }
        switch await fetchAccountProfile(cookieHeader: canonicalCookie) {
        case .valid(let profile):
            credentialStore.saveCookie(canonicalCookie)
            credentialStore.saveProfile(profile)
            OnlinePlaybackResolver.shared.invalidateCache()
            return publish(NetEaseAccountSnapshot(
                state: .authenticated,
                profile: profile,
                lastVerifiedAtMs: wallMillis()
            ))
        case .networkError:
            return publish(NetEaseAccountSnapshot(
                state: .failed("网络不可用，无法验证 Cookie，请稍后重试"),
                profile: snapshot.profile,
                lastVerifiedAtMs: snapshot.lastVerifiedAtMs
            ))
        case .invalidSession:
            return publish(NetEaseAccountSnapshot(
                state: .failed("Cookie 无效或已过期，请重新获取"),
                profile: snapshot.profile,
                lastVerifiedAtMs: snapshot.lastVerifiedAtMs
            ))
        }
    }

    public func refreshProfile() async -> NetEaseAccountSnapshot {
        guard let cookie = credentialStore.loadCookie() else {
            return publish(.disconnected)
        }
        switch await fetchAccountProfile(cookieHeader: cookie) {
        case .valid(let profile):
            credentialStore.saveProfile(profile)
            return publish(NetEaseAccountSnapshot(
                state: .authenticated,
                profile: profile,
                lastVerifiedAtMs: wallMillis()
            ))

        case .networkError:
            // Preserve valid cached VIP session across offline launches & transient cellular blips.
            if let cachedProfile = snapshot.profile ?? credentialStore.loadProfile() {
                return publish(NetEaseAccountSnapshot(
                    state: .authenticated,
                    profile: cachedProfile,
                    lastVerifiedAtMs: snapshot.lastVerifiedAtMs
                ))
            }
            return snapshot

        case .invalidSession:
            // Attempt token refresh once before marking expired (matching Desktop RecoverSessionAsync).
            if let refreshed = await recoverSessionCookie(cookieHeader: cookie) {
                credentialStore.saveCookie(refreshed)
                switch await fetchAccountProfile(cookieHeader: refreshed) {
                case .valid(let profile):
                    credentialStore.saveProfile(profile)
                    OnlinePlaybackResolver.shared.invalidateCache()
                    return publish(NetEaseAccountSnapshot(
                        state: .authenticated,
                        profile: profile,
                        lastVerifiedAtMs: wallMillis()
                    ))
                case .networkError:
                    if let cachedProfile = snapshot.profile ?? credentialStore.loadProfile() {
                        return publish(NetEaseAccountSnapshot(
                            state: .authenticated,
                            profile: cachedProfile,
                            lastVerifiedAtMs: snapshot.lastVerifiedAtMs
                        ))
                    }
                    return snapshot
                case .invalidSession:
                    break
                }
            }

            return publish(NetEaseAccountSnapshot(
                state: .expired,
                profile: credentialStore.loadProfile(),
                lastVerifiedAtMs: snapshot.lastVerifiedAtMs
            ))
        }
    }

    public func signOut() async {
        credentialStore.clearAll()
        OnlinePlaybackResolver.shared.invalidateCache()
        _ = publish(.disconnected)
    }

    // MARK: - Private HTTP Helpers

    private func fetchAccountProfile(cookieHeader: String) async -> AccountProfileFetchOutcome {
        guard let url = URL(string: Self.accountGetEndpoint) else { return .networkError }
        var request = Self.baseRequest(url: url, method: "GET")
        request.setValue("\(cookieHeader); os=pc; appver=8.9.70", forHTTPHeaderField: "Cookie")
        do {
            let (data, http) = try await send(request)
            if http.statusCode == 401 || http.statusCode == 403 {
                return .invalidSession
            }
            guard (200...299).contains(http.statusCode) else {
                return .networkError
            }
            if let profile = parseNetEaseAccountProfile(data: data) {
                return .valid(profile)
            }
            return .invalidSession
        } catch {
            return .networkError
        }
    }

    private func recoverSessionCookie(cookieHeader: String) async -> String? {
        guard let url = URL(string: Self.tokenRefreshEndpoint) else { return nil }
        var request = Self.baseRequest(url: url, method: "POST")
        request.setValue("\(cookieHeader); os=pc; appver=8.9.70", forHTTPHeaderField: "Cookie")
        do {
            let (_, http) = try await send(request)
            guard (200...299).contains(http.statusCode) else { return nil }
            let setCookies = Self.extractSetCookieStrings(from: http, url: url)
            return mergeRefreshedNetEaseCookies(existing: cookieHeader, setCookies: setCookies)
        } catch {
            return nil
        }
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NetEaseAccountError.networkUnavailable
        }
        return (data, http)
    }

    private static func baseRequest(url: URL, method: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 8.0
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        req.setValue("https://music.163.com", forHTTPHeaderField: "Origin")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(DirectChinaProviders.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        return req
    }

    private static func extractSetCookieStrings(from http: HTTPURLResponse, url: URL) -> [String] {
        var out: [String] = []
        if let stringHeaders = http.allHeaderFields as? [String: String] {
            let parsed = HTTPCookie.cookies(withResponseHeaderFields: stringHeaders, for: url)
            if !parsed.isEmpty {
                let now = Date()
                for cookie in parsed {
                    if let expires = cookie.expiresDate, expires <= now { continue }
                    if cookie.value.isEmpty || cookie.value.lowercased() == "deleted" { continue }
                    out.append("\(cookie.name)=\(cookie.value)")
                }
                return out
            }
        }
        // Only fall back to raw Set-Cookie header when HTTPCookie parsing yielded no entries.
        if let raw = http.value(forHTTPHeaderField: "Set-Cookie"), !raw.isEmpty {
            out.append(raw)
        }
        return out
    }

    @discardableResult
    private func publish(_ next: NetEaseAccountSnapshot) -> NetEaseAccountSnapshot {
        // Always unlock NSLock BEFORE calling subject.send to prevent re-entrant deadlocks.
        lock.withLock {
            _snapshot = next
        }
        subject.send(next)
        return next
    }
}
