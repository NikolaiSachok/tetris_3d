import Foundation

/// The 3D game: polycubes fall into a square pit seen from above, and full horizontal layers clear.
/// Shares modes, scoring events and timing conventions (DAS, lock delay with move reset) with the 2D `Game`.
public struct WellGame: PlayableGame {
    public static let clearDuration = Game.clearDuration

    static let das = 0.17
    static let arr = 0.06
    static let lockDelay = 0.5
    static let maxLockResets = 15
    /// How many pieces the next queue shows.
    static let previewCount = 3

    /// Offsets tried in turn when a rotation collides: in place, then down (never up), then sideways.
    static let kicks: [Cell] = [
        Cell(0, 0, 0), Cell(0, -1, 0),
        Cell(1, 0, 0), Cell(-1, 0, 0), Cell(0, 0, 1), Cell(0, 0, -1),
        Cell(0, -2, 0),
        Cell(1, -1, 0), Cell(-1, -1, 0), Cell(0, -1, 1), Cell(0, -1, -1),
        Cell(2, 0, 0), Cell(-2, 0, 0), Cell(0, 0, 2), Cell(0, 0, -2),
        Cell(1, 0, 1), Cell(1, 0, -1), Cell(-1, 0, 1), Cell(-1, 0, -1),
        Cell(0, -3, 0),
    ]

    public let ruleset: Ruleset
    public let pit: PitSize
    /// Index with `index(of:)`; nil is empty.
    public internal(set) var board: [Block?]
    public internal(set) var active: WellPiece?
    public private(set) var nextQueue: [Polycube] = []
    public private(set) var score = 0
    public internal(set) var lines = 0
    public private(set) var level = 1
    /// Layers playing their clear animation.
    public private(set) var clearingLayers: [Int] = []
    public private(set) var clearTimer = 0.0
    public private(set) var elapsed = 0.0
    public private(set) var outcome: GameOutcome?
    public internal(set) var garbageRemaining = 0
    public private(set) var combo = -1

    private var bag: PolycubeBag
    private var events: [GameEvent] = []
    private var fallTimer = 0.0
    private var lockTimer = 0.0
    private var lockResets = 0
    private var lowestLayer = Int.max
    /// Held movement keys per floor axis, for auto-shift.
    private var held: Set<GameAction> = []
    private var shift = [Axis: (direction: Int, timer: Double, charged: Bool)]()
    private var pendingSpawn: Polycube?

    public init(mode: GameMode = .marathon, pit: PitSize = .classic, seed: UInt64 = .random(in: .min ... .max)) {
        ruleset = Ruleset(mode: mode, pit: pit)
        self.pit = pit
        board = Array(repeating: nil, count: pit.side * pit.side * pit.depth)
        bag = PolycubeBag(pieces: Polycube.set(for: pit), seed: seed)
        nextQueue = (0..<WellGame.previewCount).map { _ in bag.next() }
        fillGarbage(layers: ruleset.garbageRows, seed: seed)
        spawn(takeNext())
    }

    // MARK: - Queries

    public var clearProgress: Double { min(clearTimer / WellGame.clearDuration, 1) }

    public var linesRemaining: Int? { ruleset.lineGoal.map { max($0 - lines, 0) } }

    public var timeRemaining: Double? { mode.timeLimit.map { max($0 - elapsed, 0) } }

    public var ghost: WellPiece? {
        guard var piece = active else { return nil }
        while fits(piece, offset: Cell(0, -1, 0)) { piece.position.y -= 1 }
        return piece
    }

    /// Seconds per layer at the current level. Gentler than 2D: steering in three dimensions takes longer.
    public var gravityInterval: Double {
        pow(0.85, Double(level - 1))
    }

    /// Number of layers holding at least one cube.
    public var stackHeight: Int {
        ((0..<pit.depth).last { y in layer(y).contains { $0 != nil } } ?? -1) + 1
    }

    func index(of cell: Cell) -> Int { (cell.y * pit.side + cell.z) * pit.side + cell.x }

    public subscript(cell: Cell) -> Block? {
        board[index(of: cell)]
    }

    public func isOccupied(_ cell: Cell) -> Bool {
        guard (0..<pit.side).contains(cell.x), (0..<pit.side).contains(cell.z), cell.y >= 0, cell.y < pit.depth else {
            return true
        }
        return board[index(of: cell)] != nil
    }

    public func fits(_ piece: WellPiece, offset: Cell = Cell(0, 0, 0)) -> Bool {
        piece.cells.allSatisfy { !isOccupied($0 + offset) }
    }

    func layer(_ y: Int) -> ArraySlice<Block?> {
        let size = pit.side * pit.side
        return board[(y * size)..<((y + 1) * size)]
    }

    public mutating func drainEvents() -> [GameEvent] {
        defer { events.removeAll() }
        return events
    }

    // MARK: - Input

    public mutating func press(_ action: GameAction) {
        guard !isFinished else { return }
        switch action {
        case .left, .right, .forward, .backward:
            held.insert(action)
            beginShift(action)
        case .hardDrop:
            hardDrop()
        case let .rotate(axis, reversed):
            rotate(about: axis, reversed: reversed)
        case .softDrop, .rotateCW, .rotateCCW, .hold:
            break
        }
    }

    public mutating func release(_ action: GameAction) {
        guard held.remove(action) != nil else { return }
        let axis = WellGame.axis(of: action)
        // Fall back to the opposite key on the same axis if it is still down.
        if let other = held.first(where: { WellGame.axis(of: $0) == axis }) {
            shift[axis] = (WellGame.direction(of: other), 0, false)
        } else {
            shift[axis] = nil
        }
    }

    // MARK: - Simulation

    public mutating func update(dt: Double) {
        if !isFinished {
            elapsed += dt
            if let limit = mode.timeLimit, elapsed >= limit {
                elapsed = limit
                finish(.completed)
            }
        }

        if !clearingLayers.isEmpty {
            clearTimer += dt
            if clearTimer >= WellGame.clearDuration {
                collapseClearedLayers()
                if !isFinished { spawn(pendingSpawn.take() ?? takeNext()) }
            }
            return
        }
        guard !isFinished, active != nil else { return }

        for axis in [Axis.x, .z] { autoShift(axis, dt: dt) }

        fallTimer += dt
        while fallTimer >= gravityInterval {
            fallTimer -= gravityInterval
            guard step(Cell(0, -1, 0)) else {
                fallTimer = 0
                break
            }
        }

        guard let piece = active else { return }
        if fits(piece, offset: Cell(0, -1, 0)) {
            lockTimer = 0
        } else {
            lockTimer += dt
            if lockTimer >= WellGame.lockDelay { lock() }
        }
    }

    // MARK: - Private

    private static func axis(of action: GameAction) -> Axis {
        action == .left || action == .right ? .x : .z
    }

    private static func direction(of action: GameAction) -> Int {
        action == .right || action == .backward ? 1 : -1
    }

    private static func offset(_ axis: Axis, _ direction: Int) -> Cell {
        axis == .x ? Cell(direction, 0, 0) : Cell(0, 0, direction)
    }

    private mutating func takeNext() -> Polycube {
        nextQueue.append(bag.next())
        return nextQueue.removeFirst()
    }

    private mutating func spawn(_ kind: Polycube) {
        let piece = WellPiece.spawn(kind, in: pit)
        fallTimer = 0
        lockTimer = 0
        lockResets = 0
        lowestLayer = piece.position.y
        guard fits(piece) else {
            active = nil
            topOut(pending: kind)
            return
        }
        active = piece
    }

    private mutating func finish(_ result: GameOutcome) {
        outcome = result
        events.append(.finished(result))
    }

    /// Ends the game, or in Zen clears the bottom of the stack and carries on.
    private mutating func topOut(pending kind: Polycube?) {
        guard mode.forgivesTopOut else {
            finish(.toppedOut)
            return
        }
        let layers = Array(0..<max(stackHeight - pit.depth / 2, 1))
        pendingSpawn = kind
        clearingLayers = layers
        clearTimer = 0
        events.append(.stackTrimmed(rows: layers, blocks: blocks(in: layers)))
    }

    private func blocks(in layers: [Int]) -> [ClearedBlock] {
        layers.flatMap { y in
            (0..<pit.side).flatMap { z in
                (0..<pit.side).compactMap { x in
                    let cell = Cell(x, y, z)
                    return self[cell].map { ClearedBlock(cell: cell, block: $0) }
                }
            }
        }
    }

    /// Dig: garbage layers at the bottom, each with a few random holes.
    private mutating func fillGarbage(layers: Int, seed: UInt64) {
        var generator = SplitMix64(seed: ~seed)
        let area = pit.side * pit.side
        let holes = max(1, area / 8)
        for y in 0..<layers {
            let open = Set((0..<area).shuffled(using: &generator).prefix(holes))
            for i in 0..<area where !open.contains(i) { board[y * area + i] = .garbage }
        }
        garbageRemaining = layers
    }

    private mutating func beginShift(_ action: GameAction) {
        let axis = WellGame.axis(of: action), direction = WellGame.direction(of: action)
        shift[axis] = (direction, 0, false)
        if step(WellGame.offset(axis, direction)) { events.append(.moved) }
    }

    private mutating func autoShift(_ axis: Axis, dt: Double) {
        guard var state = shift[axis] else { return }
        defer { if shift[axis] != nil { shift[axis] = state } }
        state.timer += dt
        if !state.charged {
            guard state.timer >= WellGame.das else { return }
            state.charged = true
            state.timer -= WellGame.das
            if step(WellGame.offset(axis, state.direction)) { events.append(.moved) }
        }
        while state.timer >= WellGame.arr {
            state.timer -= WellGame.arr
            guard step(WellGame.offset(axis, state.direction)) else {
                state.timer = 0
                return
            }
            events.append(.moved)
        }
    }

    @discardableResult
    private mutating func step(_ offset: Cell) -> Bool {
        guard var piece = active, fits(piece, offset: offset) else { return false }
        piece.position = piece.position + offset
        commitMove(piece)
        return true
    }

    private mutating func commitMove(_ piece: WellPiece) {
        active = piece
        if piece.position.y < lowestLayer {
            lowestLayer = piece.position.y
            lockResets = 0
            lockTimer = 0
        } else if lockTimer > 0, lockResets < WellGame.maxLockResets {
            lockResets += 1
            lockTimer = 0
        }
    }

    private mutating func rotate(about axis: Axis, reversed: Bool) {
        guard let piece = active else { return }
        var turned = piece
        turned.orientation = piece.orientation.rotated(about: axis, reversed: reversed)
        for kick in WellGame.kicks {
            var candidate = turned
            candidate.position = turned.position + kick
            if fits(candidate) {
                commitMove(candidate)
                events.append(.rotated)
                return
            }
        }
    }

    private mutating func hardDrop() {
        guard var piece = active else { return }
        let start = piece.cells
        var distance = 0
        while fits(piece, offset: Cell(0, -1, 0)) {
            piece.position.y -= 1
            distance += 1
        }
        active = piece
        score += distance * 2
        events.append(.hardDropped(block: .polycube(piece.kind), from: start, to: piece.cells))
        lock()
    }

    private mutating func lock() {
        guard let piece = active else { return }
        let cells = piece.cells
        for cell in cells { board[index(of: cell)] = .polycube(piece.kind) }
        active = nil
        events.append(.locked(block: .polycube(piece.kind), cells: cells))

        let full = (0..<pit.depth).filter { y in layer(y).allSatisfy { $0 != nil } }
        award(layers: full)
        guard !full.isEmpty else {
            spawn(takeNext())
            return
        }

        clearingLayers = full
        clearTimer = 0
        events.append(.linesCleared(rows: full, blocks: blocks(in: full)))
        lines += full.count
        garbageRemaining -= full.filter { y in layer(y).contains(.garbage) }.count

        if let goal = ruleset.lineGoal, lines >= goal {
            finish(.completed)
        } else if ruleset.garbageRows > 0, garbageRemaining == 0 {
            finish(.completed)
        } else if mode.levelsUp, lines / ruleset.linesPerLevel + 1 > level {
            level = lines / ruleset.linesPerLevel + 1
            events.append(.levelUp(level))
        }
    }

    private mutating func award(layers full: [Int]) {
        let count = full.count
        combo = count > 0 ? combo + 1 : -1
        guard count > 0 else { return }
        let cleared = Set(full)
        let perfectClear = (0..<pit.depth).allSatisfy { y in
            cleared.contains(y) || layer(y).allSatisfy { $0 == nil }
        }
        let points = Scoring.layerPoints(layers: count, level: level, combo: combo, perfectClear: perfectClear)
        score += points
        events.append(.scored(ScoreAction(lines: count, combo: combo, perfectClear: perfectClear, points: points)))
    }

    private mutating func collapseClearedLayers() {
        let size = pit.side * pit.side
        for y in clearingLayers.sorted(by: >) {
            board.removeSubrange((y * size)..<((y + 1) * size))
            board.append(contentsOf: repeatElement(nil, count: size))
        }
        events.append(.rowsCollapsed(rows: clearingLayers))
        clearingLayers = []
        clearTimer = 0
    }
}
