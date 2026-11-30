/// The two game types: the classic 2D board and the 3D pit seen from above.
public enum GameDimension: String, Codable, CaseIterable, Sendable {
    case two = "2d"
    case three = "3d"
}

/// Size of the 3D pit: a square opening `side` cubes wide, `depth` layers deep.
public struct PitSize: Hashable, Codable, Sendable {
    public static let sides = 3...7
    public static let depths = 6...18
    /// The traditional pit of the genre.
    public static let classic = PitSize(side: 5, depth: 12)

    public var side: Int
    public var depth: Int

    public init(side: Int, depth: Int) {
        self.side = min(max(side, PitSize.sides.lowerBound), PitSize.sides.upperBound)
        self.depth = min(max(depth, PitSize.depths.lowerBound), PitSize.depths.upperBound)
    }

    /// `5×5×12`
    public var title: String { "\(side)×\(side)×\(depth)" }
}

/// Everything that decides how a game is played and ranked: the mode, plus the pit for 3D games.
/// Leaderboards are kept per ruleset, so 3D results only compete within the same pit size.
public struct Ruleset: Hashable, Sendable {
    public var mode: GameMode
    /// Nil for the 2D board.
    public var pit: PitSize?

    public init(mode: GameMode, pit: PitSize? = nil) {
        self.mode = mode
        self.pit = pit
    }

    public var dimension: GameDimension { pit == nil ? .two : .three }

    /// Lines (2D) or layers (3D) that finish the game.
    public var lineGoal: Int? {
        guard pit != nil else { return mode.lineGoal }
        switch mode {
        case .marathon: return 50
        case .sprint: return 10
        default: return nil
        }
    }

    /// Lines or layers per level in modes that speed up.
    public var linesPerLevel: Int { pit == nil ? 10 : 5 }

    /// Pre-filled garbage rows or layers in Dig.
    public var garbageRows: Int {
        guard mode == .dig else { return 0 }
        guard let pit else { return mode.garbageRows }
        return max(2, pit.depth / 3)
    }

    /// `marathon` for 2D, `3d-marathon-5x5x12` for 3D: the leaderboard key, stable on disk.
    public var key: String {
        guard let pit else { return mode.rawValue }
        return "3d-\(mode.rawValue)-\(pit.side)x\(pit.side)x\(pit.depth)"
    }

    public init?(key: String) {
        if let mode = GameMode(rawValue: key) {
            self.init(mode: mode)
            return
        }
        let parts = key.split(separator: "-")
        guard parts.count == 3, parts[0] == "3d", let mode = GameMode(rawValue: String(parts[1])) else { return nil }
        let size = parts[2].split(separator: "x").compactMap { Int($0) }
        guard size.count == 3, size[0] == size[1] else { return nil }
        self.init(mode: mode, pit: PitSize(side: size[0], depth: size[2]))
    }
}

extension Ruleset: Codable, CodingKeyRepresentable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let key = try container.decode(String.self)
        guard let ruleset = Ruleset(key: key) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown ruleset \(key)")
        }
        self = ruleset
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(key)
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public var codingKey: CodingKey { Key(stringValue: key) }

    public init?<T: CodingKey>(codingKey: T) {
        self.init(key: codingKey.stringValue)
    }
}

/// What the app and the meta-game need from a running game of either dimension.
public protocol PlayableGame: Sendable {
    var ruleset: Ruleset { get }
    var score: Int { get }
    /// Lines cleared (2D) or layers cleared (3D).
    var lines: Int { get }
    var level: Int { get }
    var elapsed: Double { get }
    var outcome: GameOutcome? { get }
    var garbageRemaining: Int { get }
    var linesRemaining: Int? { get }
    var timeRemaining: Double? { get }

    mutating func press(_ action: GameAction)
    mutating func release(_ action: GameAction)
    mutating func update(dt: Double)
    mutating func drainEvents() -> [GameEvent]
}

extension PlayableGame {
    public var mode: GameMode { ruleset.mode }
    public var isFinished: Bool { outcome != nil }
}
