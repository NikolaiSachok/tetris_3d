import TetrisCore

/// The running game of either dimension.
enum AnyGame {
    case flat(Game)
    case well(WellGame)

    init(_ ruleset: Ruleset) {
        if let pit = ruleset.pit {
            self = .well(WellGame(mode: ruleset.mode, pit: pit))
        } else {
            self = .flat(Game(mode: ruleset.mode))
        }
    }

    var state: any PlayableGame {
        switch self {
        case let .flat(game): game
        case let .well(game): game
        }
    }

    var ruleset: Ruleset { state.ruleset }
    var mode: GameMode { state.mode }
    var isFinished: Bool { state.isFinished }
    var level: Int { state.level }

    mutating func press(_ action: GameAction) {
        switch self {
        case var .flat(game):
            game.press(action)
            self = .flat(game)
        case var .well(game):
            game.press(action)
            self = .well(game)
        }
    }

    mutating func release(_ action: GameAction) {
        switch self {
        case var .flat(game):
            game.release(action)
            self = .flat(game)
        case var .well(game):
            game.release(action)
            self = .well(game)
        }
    }

    mutating func update(dt: Double) {
        switch self {
        case var .flat(game):
            game.update(dt: dt)
            self = .flat(game)
        case var .well(game):
            game.update(dt: dt)
            self = .well(game)
        }
    }

    mutating func drainEvents() -> [GameEvent] {
        switch self {
        case var .flat(game):
            let events = game.drainEvents()
            self = .flat(game)
            return events
        case var .well(game):
            let events = game.drainEvents()
            self = .well(game)
            return events
        }
    }

    /// Every block on the board, for dissolving it into particles.
    var blocks: [ClearedBlock] {
        switch self {
        case let .flat(game):
            (0..<Game.height).flatMap { y in
                (0..<Game.width).compactMap { x in game.board[y][x].map { ClearedBlock(cell: Cell(x, y), block: $0) } }
            }
        case let .well(game):
            (0..<game.pit.depth).flatMap { y in
                (0..<game.pit.side).flatMap { z in
                    (0..<game.pit.side).compactMap { x in
                        game[Cell(x, y, z)].map { ClearedBlock(cell: Cell(x, y, z), block: $0) }
                    }
                }
            }
        }
    }
}
