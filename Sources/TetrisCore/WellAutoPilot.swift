/// Placement AI for the 3D attract mode: the same idea as `AutoPilot`, over every orientation and floor position.
public enum WellAutoPilot {
    public struct Target: Equatable, Sendable {
        public var orientation: Orientation
        public var x: Int
        public var z: Int
    }

    public static func bestTarget(for game: WellGame) -> Target? {
        guard let piece = game.active else { return nil }
        var best: (score: Double, target: Target)?
        var seen = Set<[Cell]>()
        for orientation in Orientation.all {
            // Symmetric pieces repeat shapes across orientations; evaluate each shape once.
            let shape = piece.kind.offsets.map { orientation.apply($0) }.sorted { ($0.x, $0.y, $0.z) < ($1.x, $1.y, $1.z) }
            guard seen.insert(shape).inserted else { continue }
            for x in -3..<(game.pit.side + 3) {
                for z in -3..<(game.pit.side + 3) {
                    var candidate = WellPiece(kind: piece.kind, orientation: orientation,
                                              position: Cell(x, piece.position.y, z))
                    // Rotations kick down from the top layer, so look a little lower for room too.
                    while !game.fits(candidate), candidate.position.y > piece.position.y - 3 {
                        candidate.position.y -= 1
                    }
                    guard game.fits(candidate) else { continue }
                    while game.fits(candidate, offset: Cell(0, -1, 0)) { candidate.position.y -= 1 }
                    let score = evaluate(game, placing: candidate.cells)
                    if best == nil || score > best!.score {
                        best = (score, Target(orientation: orientation, x: x, z: z))
                    }
                }
            }
        }
        return best?.target
    }

    /// The next key towards the target: rotate first, then slide, then drop.
    public static func nextAction(for piece: WellPiece, towards target: Target) -> GameAction {
        if piece.orientation != target.orientation, let turn = firstTurn(from: piece.orientation, to: target.orientation) {
            return turn
        }
        if piece.position.x != target.x { return piece.position.x < target.x ? .right : .left }
        if piece.position.z != target.z { return piece.position.z < target.z ? .backward : .forward }
        return .hardDrop
    }

    /// First quarter turn of a shortest sequence between two orientations.
    static func firstTurn(from start: Orientation, to goal: Orientation) -> GameAction? {
        let turns: [(Axis, Bool)] = [(.x, false), (.x, true), (.y, false), (.y, true), (.z, false), (.z, true)]
        var first: [Orientation: GameAction] = [:]
        var queue = [start]
        var visited: Set<Orientation> = [start]
        var index = 0
        while index < queue.count {
            let current = queue[index]
            index += 1
            if current == goal { return first[current] }
            for (axis, reversed) in turns {
                let next = current.rotated(about: axis, reversed: reversed)
                guard visited.insert(next).inserted else { continue }
                first[next] = first[current] ?? .rotate(axis, reversed: reversed)
                queue.append(next)
            }
        }
        return nil
    }

    static func evaluate(_ game: WellGame, placing cells: [Cell]) -> Double {
        let side = game.pit.side, depth = game.pit.depth
        var filled = (0..<depth).map { y in
            (0..<side).map { z in (0..<side).map { x in game[Cell(x, y, z)] != nil } }
        }
        for cell in cells { filled[cell.y][cell.z][cell.x] = true }
        let fullLayers = filled.indices.filter { y in filled[y].allSatisfy { $0.allSatisfy { $0 } } }
        for y in fullLayers.sorted(by: >) {
            filled.remove(at: y)
            filled.append(Array(repeating: Array(repeating: false, count: side), count: side))
        }

        var heights = Array(repeating: Array(repeating: 0, count: side), count: side)
        var holes = 0
        for z in 0..<side {
            for x in 0..<side {
                var seenBlock = false
                for y in stride(from: depth - 1, through: 0, by: -1) {
                    if filled[y][z][x] {
                        if !seenBlock { heights[z][x] = y + 1 }
                        seenBlock = true
                    } else if seenBlock {
                        holes += 1
                    }
                }
            }
        }
        var bumpiness = 0
        for z in 0..<side {
            for x in 0..<side {
                if x + 1 < side { bumpiness += abs(heights[z][x] - heights[z][x + 1]) }
                if z + 1 < side { bumpiness += abs(heights[z][x] - heights[z + 1][x]) }
            }
        }
        let aggregate = heights.joined().reduce(0, +)
        let peak = heights.joined().max() ?? 0
        return -0.51 * Double(aggregate) + 3.0 * Double(fullLayers.count) - 0.9 * Double(holes)
            - 0.18 * Double(bumpiness) - 0.4 * Double(peak)
    }
}
