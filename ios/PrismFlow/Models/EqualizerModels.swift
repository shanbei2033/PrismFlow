import Foundation

// MARK: - 10-Band Equalizer Models (100% Windows PrismWave Equalizer.cs Parity)

public enum EqualizerError: Error, LocalizedError, Equatable, Sendable {
    case invalidPresetName
    case duplicatePresetName
    case invalidGains
    case invalidShareCode

    public var errorDescription: String? {
        switch self {
        case .invalidPresetName:
            return "请填写有效的预设名称（1–24 个字符，不含控制字符）。"
        case .duplicatePresetName:
            return "名称已存在，请换一个名称。"
        case .invalidGains:
            return "均衡器频段参数无效（需为 10 个 -12 到 +12 dB 的整数）。"
        case .invalidShareCode:
            return "无效的均衡器分享码（需以 PW-EQ1: 开头）。"
        }
    }
}

public struct EqualizerPreset: Codable, Equatable, Hashable, Identifiable, Sendable {
    public static let sharePrefix: String = "PW-EQ1:"
    public static let maxNameLength: Int = 24
    public static let maxCodeLength: Int = 512
    public static let gainLimit: Int = 12
    public static let bandCount: Int = 10

    /// Exact 10 ISO octave-band center frequencies matching Desktop PrismWave `Equalizer.cs`.
    public static let frequencies: [Int] = [31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    public static let frequencyLabels: [String] = ["31", "63", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
    public static let flatGains: [Int] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]

    public static let builtIns: [EqualizerPreset] = [
        EqualizerPreset(name: "平直", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        EqualizerPreset(name: "低音增强", gains: [6, 5, 3, 1, 0, 0, 0, 0, 0, 0]),
        EqualizerPreset(name: "清晰人声", gains: [-3, -2, -1, 0, 2, 3, 4, 2, 0, -1]),
        EqualizerPreset(name: "流行", gains: [-1, 1, 2, 2, 1, 0, 2, 3, 2, 1]),
        EqualizerPreset(name: "摇滚", gains: [4, 3, 2, 0, -2, -1, 1, 3, 4, 3]),
        EqualizerPreset(name: "古典", gains: [3, 2, 1, 0, -1, -1, 0, 1, 2, 3])
    ]

    public var id: String { name }
    public let name: String
    public let gains: [Int]

    public init(name: String, gains: [Int]) {
        self.name = name
        self.gains = gains
    }

    public static func isValidGains(_ gains: [Int]) -> Bool {
        gains.count == bandCount && gains.allSatisfy { (-gainLimit...gainLimit).contains($0) }
    }

    public static func clampedGains(_ gains: [Int]) -> [Int] {
        var out = [Int](repeating: 0, count: bandCount)
        for i in 0..<min(gains.count, bandCount) {
            out[i] = min(max(gains[i], -gainLimit), gainLimit)
        }
        return out
    }

    /// Headroom pre-attenuation (`-max(0, maxGain)` dB) preventing digital clipping on boosted bands.
    public static func headroomDb(for gains: [Int]) -> Double {
        let peak = gains.max() ?? 0
        return peak > 0 ? -Double(peak) : 0
    }

    public var isValid: Bool {
        guard !name.isEmpty, name.count <= Self.maxNameLength else { return false }
        guard name.trimmingCharacters(in: .whitespacesAndNewlines) == name else { return false }
        guard !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return false
        }
        return Self.isValidGains(gains)
    }

    /// Encodes a Desktop-compatible `PW-EQ1:{"Name":"...","Gains":[...]}` share code.
    public func share() -> String {
        let payload = DesktopSharePayload(Name: name, Gains: gains)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(payload),
              let json = String(data: data, encoding: .utf8) else {
            return Self.sharePrefix + "{\"Name\":\"\",\"Gains\":[0,0,0,0,0,0,0,0,0,0]}"
        }
        return Self.sharePrefix + json
    }

    /// Parses a `PW-EQ1:` share code (accepts Desktop PascalCase `Name`/`Gains` as well as camelCase/case-insensitive keys).
    public static func parse(_ code: String?) -> EqualizerPreset? {
        guard let raw = code, raw.count <= maxCodeLength else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(sharePrefix) else { return nil }
        let jsonPart = String(trimmed.dropFirst(sharePrefix.count))
        guard let data = jsonPart.data(using: .utf8) else { return nil }
        guard let decoded = try? JSONDecoder().decode(EqualizerPreset.self, from: data),
              decoded.isValid else {
            return nil
        }
        return decoded
    }

    private struct DesktopSharePayload: Encodable {
        let Name: String
        let Gains: [Int]
    }

    private struct DynamicCodingKey: CodingKey {
        var stringValue: String
        var intValue: Int?

        init?(stringValue: String) {
            self.stringValue = stringValue
            self.intValue = nil
        }

        init?(intValue: Int) {
            self.stringValue = "\(intValue)"
            self.intValue = intValue
        }
    }

    private enum CodingKeys: String, CodingKey {
        case name, gains
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicCodingKey.self)
        var decodedName: String?
        var decodedGains: [Int]?
        for key in container.allKeys {
            switch key.stringValue.lowercased() {
            case "name":
                decodedName = try container.decode(String.self, forKey: key)
            case "gains":
                decodedGains = try container.decode([Int].self, forKey: key)
            default:
                break
            }
        }
        guard let decodedName, let decodedGains else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Missing required equalizer preset fields Name/Gains."
                )
            )
        }
        self.name = decodedName
        self.gains = decodedGains
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(gains, forKey: .gains)
    }
}

public struct EqualizerState: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var gains: [Int]
    public var savedPresets: [EqualizerPreset]

    public static let `default` = EqualizerState(
        enabled: false,
        gains: EqualizerPreset.flatGains,
        savedPresets: []
    )

    public var isActive: Bool {
        enabled && gains.contains(where: { $0 != 0 })
    }

    public var headroomDb: Double {
        enabled ? EqualizerPreset.headroomDb(for: gains) : 0
    }

    public var allPresets: [EqualizerPreset] {
        EqualizerPreset.builtIns + savedPresets
    }

    public var activePresetName: String? {
        allPresets.first(where: { $0.gains == gains })?.name
    }

    public init(
        enabled: Bool = false,
        gains: [Int] = EqualizerPreset.flatGains,
        savedPresets: [EqualizerPreset] = []
    ) {
        self.enabled = enabled
        self.gains = EqualizerPreset.clampedGains(gains)
        self.savedPresets = savedPresets
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, gains, savedPresets
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        let rawGains = try c.decodeIfPresent([Int].self, forKey: .gains) ?? EqualizerPreset.flatGains
        self.gains = EqualizerPreset.clampedGains(rawGains)
        self.savedPresets = try c.decodeIfPresent([EqualizerPreset].self, forKey: .savedPresets) ?? []
    }
}
