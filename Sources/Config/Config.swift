import Foundation

/// Sync configuration persisted in config.json: the pairs to sync and how often to poll.
public struct SyncConfig: Codable, Sendable, Equatable {
    public var pairs: [SyncPair]
    public var pollInterval: Int

    enum CodingKeys: String, CodingKey {
        case pairs
        case pollInterval = "poll_interval"
    }

    /// The keys of a config written before pairs, which held one album and one Skylight frame.
    private enum LegacyKeys: String, CodingKey {
        case albumID = "album_id"
        case albumTitle = "album_title"
        case frameID = "frame_id"
        case frameName = "frame_name"
    }

    public init(pairs: [SyncPair] = [], pollInterval: Int = 300) {
        self.pairs = pairs
        self.pollInterval = pollInterval
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pollInterval = try c.decodeIfPresent(Int.self, forKey: .pollInterval) ?? 300
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        if let albumID = try legacy.decodeIfPresent(String.self, forKey: .albumID) {
            let albumTitle = try legacy.decode(String.self, forKey: .albumTitle)
            pairs = [SyncPair(
                id: SyncPair.migratedID,
                name: slug(albumTitle),
                albumID: albumID,
                albumTitle: albumTitle,
                target: SyncTarget(
                    type: .skylight,
                    frameID: try legacy.decode(String.self, forKey: .frameID),
                    frameName: try legacy.decode(String.self, forKey: .frameName)
                )
            )]
        } else {
            pairs = try c.decodeIfPresent([SyncPair].self, forKey: .pairs) ?? []
        }
    }

    /// The pair that already syncs to `target`, if any. Two pairs on one frame would delete each other's photos.
    public func owner(of target: SyncTarget) -> SyncPair? {
        pairs.first { $0.target.type == target.type && $0.target.frameID == target.frameID }
    }

    /// `base`, or `base-2`, `base-3`, ... if another pair already has that name.
    public func uniqueName(_ base: String) -> String {
        var name = base
        var n = 2
        while pairs.contains(where: { $0.name == name }) {
            name = "\(base)-\(n)"
            n += 1
        }
        return name
    }

    /// Loads config from a file URL. Throws `ConfigError.notFound` if the
    /// file doesn't exist, so callers can point at `photosync config`.
    public static func load(from url: URL) throws -> SyncConfig {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ConfigError.notFound(url.path)
        }
        let data = try Data(contentsOf: url)
        do {
            return try JSONDecoder().decode(SyncConfig.self, from: data)
        } catch {
            throw ConfigError.invalid(url.path, error.localizedDescription)
        }
    }

    /// Saves config to a file URL, creating the parent directory if needed.
    public static func save(_ config: SyncConfig, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try data.write(to: url, options: .atomic)
    }
}

/// One album synced to one target. State is keyed on `id`, so renaming a pair keeps its state.
public struct SyncPair: Codable, Sendable, Equatable {
    /// The ID given to the pair converted from a pre-pairs config. The state store assigns its
    /// existing rows the same ID, so the two conversions don't depend on each other's order.
    public static let migratedID = "default"

    public var id: String
    public var name: String
    public var albumID: String
    public var albumTitle: String
    public var target: SyncTarget

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case albumID = "album_id"
        case albumTitle = "album_title"
        case target
    }

    public init(id: String = UUID().uuidString, name: String, albumID: String, albumTitle: String, target: SyncTarget) {
        self.id = id
        self.name = name
        self.albumID = albumID
        self.albumTitle = albumTitle
        self.target = target
    }

    /// "name: Album -> Frame (Skylight)", for menus and output.
    public var label: String {
        "\(name): \(albumTitle) -> \(target.label)"
    }
}

/// Where a pair's photos go.
public struct SyncTarget: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case skylight
        case aura

        public var displayName: String {
            switch self {
            case .skylight: "Skylight"
            case .aura: "Aura"
            }
        }
    }

    public var type: Kind
    public var frameID: String
    /// Display only, for menus, errors and `status`.
    public var frameName: String

    enum CodingKeys: String, CodingKey {
        case type
        case frameID = "frame_id"
        case frameName = "frame_name"
    }

    public init(type: Kind, frameID: String, frameName: String) {
        self.type = type
        self.frameID = frameID
        self.frameName = frameName
    }

    /// "Frame (Skylight)", since frames on different services can share a name.
    public var label: String {
        "\(frameName) (\(type.displayName))"
    }
}

/// A lowercase, dash-separated name from a title: "Skylight Calendar Photos" -> "skylight-calendar-photos".
public func slug(_ title: String) -> String {
    let words = title.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
    return words.isEmpty ? "pair" : words.joined(separator: "-")
}

/// Errors from loading the config file.
public enum ConfigError: Error, LocalizedError, Equatable {
    case notFound(String)
    case invalid(String, String)

    public var errorDescription: String? {
        switch self {
        case .notFound: "PhotoSync isn't set up yet. Run `photosync config` to pair an album with a frame."
        case .invalid(let path, let reason): "Couldn't read \(path): \(reason). Run `photosync config` to write a new one."
        }
    }
}
