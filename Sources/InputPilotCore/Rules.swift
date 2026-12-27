import Foundation

public enum AppPolicy: String, Codable {
    case automatic, fixed, remember, globalDefault
}

public struct AppRule: Codable, Equatable, Identifiable {
    public let id: String
    public var name: String
    public var path: String?
    public var policy: AppPolicy
    public var inputSourceID: String?

    public init(id: String, name: String, path: String? = nil,
                policy: AppPolicy = .remember, inputSourceID: String? = nil) {
        self.id = id
        self.name = name
        self.path = path
        self.policy = policy
        self.inputSourceID = inputSourceID
    }
}

public struct Configuration: Codable, Equatable {
    public static let currentVersion = 2
    public private(set) var schemaVersion = currentVersion
    public var paused = false
    public var rememberUnconfigured = true
    public var defaultSourceID: String?
    public var rules: [AppRule] = []
    public var remembered: [String: String] = [:]
    public init() {}

    public func target(for bundleID: String, available: Set<String>? = nil) -> String? {
        target(for: bundleID, rule: rules.first { $0.id == bundleID }, available: available)
    }

    public func target(for rule: AppRule, available: Set<String>? = nil) -> String? {
        target(for: rule.id, rule: rule, available: available)
    }

    private func target(for bundleID: String, rule: AppRule?, available: Set<String>?) -> String? {
        if rule?.policy == .fixed { return rule?.inputSourceID }
        if remembers(rule), let id = remembered[bundleID], available?.contains(id) != false {
            return id
        }
        return defaultSourceID
    }

    public func remembers(_ rule: AppRule?) -> Bool {
        switch rule?.policy ?? .automatic {
        case .remember: return true
        case .automatic: return rememberUnconfigured
        case .globalDefault, .fixed: return false
        }
    }

    public mutating func remember(_ sourceID: String, for app: AppRule) {
        let rule = rules.first { $0.id == app.id }
        guard !paused, remembers(rule), remembered[app.id] != sourceID else { return }
        remembered[app.id] = sourceID
        if rule == nil {
            rules.append(AppRule(id: app.id, name: app.name, path: app.path, policy: .automatic))
        }
    }

    public mutating func removeRule(for id: String) {
        rules.removeAll { $0.id == id }
        forget(for: id)
    }

    public mutating func forget(for id: String) {
        remembered.removeValue(forKey: id)
    }

    fileprivate mutating func validateAndMigrate() throws {
        guard (1...Self.currentVersion).contains(schemaVersion) else {
            throw ConfigurationError.unsupportedVersion(schemaVersion)
        }
        var ids = Set<String>()
        for rule in rules {
            guard !rule.id.isEmpty, ids.insert(rule.id).inserted,
                  rule.policy != .fixed || rule.inputSourceID?.isEmpty == false else {
                throw ConfigurationError.invalidRule(rule.id)
            }
        }
        // v1 did not distinguish explicit and learned .remember entries. Keep existing choices.
        schemaVersion = Self.currentVersion
    }
}

public enum ConfigurationError: LocalizedError {
    case unsupportedVersion(Int)
    case invalidRule(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version): return "不支持配置版本 \(version)。"
        case .invalidRule(let id): return "应用规则重复或缺少必要字段（\(id)）。"
        }
    }
}

public enum ConfigurationFile {
    public static func load(_ url: URL) throws -> Configuration {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return Configuration()
        }
        var config = try JSONDecoder().decode(Configuration.self, from: data)
        try config.validateAndMigrate()
        return config
    }

    public static func save(_ configuration: Configuration, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(configuration).write(to: url, options: .atomic)
    }
}
