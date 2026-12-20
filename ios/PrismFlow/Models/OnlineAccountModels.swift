import Foundation

// MARK: - NetEase Account Auth & VIP Profile Models

public enum NetEaseAuthState: Equatable, Hashable, Sendable {
    case disconnected
    case waitingForScan
    case scanned
    case authenticated
    case expired
    case failed(String)
}

public struct NetEaseAccountProfile: Codable, Equatable, Hashable, Sendable {
    public let userId: String
    public let nickname: String
    public let avatarUrl: String?
    public let vipType: Int

    public var isVip: Bool {
        vipType > 0
    }

    public init(
        userId: String,
        nickname: String,
        avatarUrl: String? = nil,
        vipType: Int = 0
    ) {
        self.userId = userId
        self.nickname = nickname
        self.avatarUrl = avatarUrl
        self.vipType = vipType
    }

    private enum CodingKeys: String, CodingKey {
        case userId, nickname, avatarUrl, vipType
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.userId = try c.decodeIfPresent(String.self, forKey: .userId) ?? ""
        self.nickname = try c.decodeIfPresent(String.self, forKey: .nickname) ?? ""
        self.avatarUrl = try c.decodeIfPresent(String.self, forKey: .avatarUrl)
        self.vipType = try c.decodeIfPresent(Int.self, forKey: .vipType) ?? 0
    }
}

public struct NetEaseAccountSnapshot: Equatable, Hashable, Sendable {
    public let state: NetEaseAuthState
    public let profile: NetEaseAccountProfile?
    public let lastVerifiedAtMs: Int64?

    public var isAuthenticated: Bool {
        state == .authenticated && profile != nil
    }

    public var isVipAuthenticated: Bool {
        isAuthenticated && (profile?.isVip == true)
    }

    public static let disconnected = NetEaseAccountSnapshot(
        state: .disconnected,
        profile: nil,
        lastVerifiedAtMs: nil
    )

    public init(
        state: NetEaseAuthState = .disconnected,
        profile: NetEaseAccountProfile? = nil,
        lastVerifiedAtMs: Int64? = nil
    ) {
        self.state = state
        self.profile = profile
        self.lastVerifiedAtMs = lastVerifiedAtMs
    }
}

public struct NetEaseQrChallenge: Equatable, Hashable, Sendable {
    public let key: String
    public let qrURL: String
    public let expiresAt: Date

    public init(key: String, qrURL: String, expiresAt: Date) {
        self.key = key
        self.qrURL = qrURL
        self.expiresAt = expiresAt
    }
}
