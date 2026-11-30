import MetaGame
import simd
import TetrisCore

/// Presentation layer: turns game state and events into animated instances, particles and camera effects.
struct GameScene {
    private(set) var time: Float = 0
    private(set) var shake: Float = 0
    private(set) var flash: Float = 0
    private(set) var accent = SIMD3<Float>(0.15, 0.6, 1.0)
    private(set) var danger: Float = 0
    private(set) var particles = ParticleSystem()
    private(set) var stage = Stage()

    /// 2D: one smoothed position per cell of the falling piece.
    private var activeVisual: [SIMD3<Float>] = []
    /// 3D: smoothed pivot position and orientation of the falling piece, so turns read as turns.
    private var pivotVisual = SIMD3<Float>.zero
    private var turnVisual = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    private var snapActive = true
    /// 3D: bottom, top and strength of the wall band at the falling piece's depth.
    private(set) var depthBand = SIMD3<Float>.zero
    private var lockGlow: [Cell: Float] = [:]
    /// Per row (2D) or layer (3D): how far it still has to fall after a clear.
    private var rowDrop = [Float](repeating: 0, count: Game.height)
    private var rowDropVelocity = [Float](repeating: 0, count: Game.height)

    static func color(_ block: Block) -> SIMD3<Float> {
        switch block {
        case let .piece(kind): color(kind)
        case let .polycube(kind): color(kind)
        case .garbage: [0.13, 0.14, 0.17]
        }
    }

    static func color(_ kind: PieceKind) -> SIMD3<Float> {
        switch kind {
        case .i: [0.02, 0.72, 0.95]
        case .o: [1.0, 0.72, 0.04]
        case .t: [0.58, 0.14, 0.95]
        case .s: [0.12, 0.85, 0.22]
        case .z: [0.95, 0.08, 0.16]
        case .j: [0.10, 0.26, 1.0]
        case .l: [1.0, 0.38, 0.02]
        }
    }

    static let magenta: SIMD3<Float> = [0.95, 0.20, 0.62]

    /// Falling 3D pieces keep the candy colours; landed cubes take their layer's tint instead.
    static func color(_ kind: Polycube) -> SIMD3<Float> {
        let palette: [SIMD3<Float>] = [color(.i), color(.s), color(.o), color(.l), color(.t), color(.z), magenta,
                                       color(.j)]
        return palette[kind.rawValue % palette.count]
    }

    /// Landed cubes are tinted by layer, bottom up, so depth reads at a glance from above.
    static func layerColor(_ y: Int) -> SIMD3<Float> {
        let palette: [SIMD3<Float>] = [color(.j), color(.i), color(.s), color(.o), color(.l), color(.z), magenta,
                                       color(.t)]
        return palette[y % palette.count]
    }

    /// Neutral landing hint for players who find the colored one distracting.
    static let ghostGray: SIMD3<Float> = [0.26, 0.28, 0.32]

    static func accent(level: Int) -> SIMD3<Float> {
        let palette: [SIMD3<Float>] = [
            [0.15, 0.60, 1.00], [0.95, 0.20, 0.75], [0.20, 0.95, 0.55], [1.00, 0.55, 0.10],
            [0.60, 0.30, 1.00], [1.00, 0.20, 0.25], [0.10, 0.90, 0.95], [0.95, 0.90, 0.20],
        ]
        return palette[(level - 1) % palette.count]
    }

    /// Starts afresh for a new game, on the same stage.
    mutating func reset() {
        self = GameScene(stage: stage)
    }

    private init(stage: Stage) {
        self.stage = stage
    }

    init() {}

    /// Puts the scene on a stage at once, without the transition.
    mutating func jump(to dimension: GameDimension, pit: PitSize) {
        stage = Stage(dimension: dimension, pit: pit)
    }

    /// Moves to another stage: the current game's blocks burst into sparks and the box transforms.
    mutating func transform(to dimension: GameDimension, pit: PitSize, dissolving game: AnyGame) {
        guard stage.retarget(dimension, pit: pit) else { return }
        let blocks = game.blocks
        for block in blocks {
            particles.emitBurst(at: position(of: block.cell, in: game), color: color(of: block, in: game), strength: 0.5)
        }
        lockGlow = [:]
        rowDrop = rowDrop.map { _ in 0 }
        rowDropVelocity = rowDropVelocity.map { _ in 0 }
        snapActive = true
        if !blocks.isEmpty { shake = max(shake, 0.25) }
    }

    /// Settles straight onto a (possibly new) stage for the game about to start, animating if it changes.
    mutating func prepare(for dimension: GameDimension, pit: PitSize) {
        stage.retarget(dimension, pit: pit)
    }

    var shakeOffset: SIMD3<Float> {
        let s = shake * shake
        // Shake in the screen plane: x and up, which is -z when looking down into the pit.
        let wobble = SIMD2(sin(time * 31) + sin(time * 19) * 0.5, cos(time * 27) + sin(time * 13) * 0.5) * s * 0.12
        let screenUp = SIMD3<Float>(0, cos(stage.tip * .pi / 2), -sin(stage.tip * .pi / 2))
        return SIMD3(wobble.x, 0, 0) + screenUp * wobble.y * (stage.dimension == .three ? stage.pitScale : 1)
    }

    // MARK: - Positions

    private func position(of cell: Cell, in game: AnyGame) -> SIMD3<Float> {
        switch game {
        case .flat: Layout.position(x: Float(cell.x), y: Float(cell.y))
        case .well: stage.position(of: cell)
        }
    }

    private func color(of block: ClearedBlock, in game: AnyGame) -> SIMD3<Float> {
        if case .well = game, case .polycube = block.block { return GameScene.layerColor(block.cell.y) }
        return GameScene.color(block.block)
    }

    // MARK: - Update

    mutating func update(dt: Float, game: AnyGame, events: [GameEvent]) {
        time += dt
        stage.update(dt: dt)
        for event in events { handle(event, game: game) }

        shake *= exp(-dt * 5.5)
        flash *= exp(-dt * 3.0)
        accent = .mix(accent, GameScene.accent(level: game.level), 1 - exp(-dt * 2))

        let targetDanger: Float
        switch game {
        case let .flat(flat):
            let stackHeight = (0..<Game.visibleHeight).last { y in flat.board[y].contains { $0 != nil } }.map { $0 + 1 } ?? 0
            targetDanger = max(0, Float(stackHeight) - 13) / 7
        case let .well(well):
            targetDanger = max(0, Float(well.stackHeight - (well.pit.depth - 4))) / 4
        }
        danger += (targetDanger - danger) * (1 - exp(-dt * 3))

        for (cell, glow) in lockGlow {
            let next = glow - dt * 3.5
            lockGlow[cell] = next > 0 ? next : nil
        }

        for y in rowDrop.indices where rowDrop[y] > 0 {
            rowDropVelocity[y] += 55 * dt
            rowDrop[y] -= rowDropVelocity[y] * dt
            if rowDrop[y] <= 0 {
                rowDrop[y] = 0
                rowDropVelocity[y] = 0
            }
        }

        particles.floorY = mix(Layout.floorY, Stage.floorY, stage.tip)
        updateActiveVisual(dt: dt, game: game)
        if case let .well(well) = game, well.active != nil, stage.isSettled {} else { fadeDepthBand(dt: dt) }
        particles.update(dt: dt)
    }

    private mutating func updateActiveVisual(dt: Float, game: AnyGame) {
        switch game {
        case let .flat(flat):
            guard let piece = flat.active else { return unsetActive() }
            let targets = piece.cells.map { Layout.position(x: Float($0.x), y: Float($0.y)) }
            if snapActive || activeVisual.count != targets.count {
                activeVisual = targets
                snapActive = false
                return
            }
            let k = 1 - exp(-dt * 30)
            for i in activeVisual.indices {
                activeVisual[i] += (targets[i] - activeVisual[i]) * k
            }
        case let .well(well):
            guard let piece = well.active else { return unsetActive() }
            let target = stage.position(of: piece.position)
            let turn = GameScene.quaternion(piece.orientation)
            if snapActive {
                pivotVisual = target
                turnVisual = turn
                snapActive = false
                return
            }
            pivotVisual += (target - pivotVisual) * (1 - exp(-dt * 26))
            turnVisual = simd_slerp(turnVisual, turn, 1 - exp(-dt * 20))
            if stage.isSettled { updateDepthBand(piece, dt: dt) }
        }
    }

    /// Follows the animated piece, so the band glides with it as it falls and turns.
    private mutating func updateDepthBand(_ piece: WellPiece, dt: Float) {
        let heights = piece.kind.offsets.map { pivotVisual.y + turnVisual.act(SIMD3(Float($0.x), Float($0.y), Float($0.z))).y }
        let low = (heights.min() ?? 0) - 0.5, high = (heights.max() ?? 0) + 0.5
        let strength = depthBand.z + (1 - depthBand.z) * (1 - exp(-dt * 8))
        depthBand = SIMD3(low, high, strength)
    }

    private mutating func unsetActive() {
        activeVisual = []
        snapActive = true
    }

    private mutating func fadeDepthBand(dt: Float) {
        depthBand.z *= exp(-dt * 10)
        if depthBand.z < 0.005 { depthBand.z = 0 }
    }

    static func quaternion(_ orientation: Orientation) -> simd_quatf {
        func column(_ c: Cell) -> SIMD3<Float> { SIMD3(Float(c.x), Float(c.y), Float(c.z)) }
        return simd_quatf(simd_float3x3(column(orientation.x), column(orientation.y), column(orientation.z)))
    }

    private mutating func handle(_ event: GameEvent, game: AnyGame) {
        switch event {
        case .moved, .rotated:
            break
        case let .hardDropped(block, from, to):
            let color = GameScene.color(block)
            let distance = Float((from.first?.y ?? 0) - (to.first?.y ?? 0))
            for (start, end) in zip(from, to) {
                particles.emitTrail(from: position(of: start, in: game), to: position(of: end, in: game), color: color)
            }
            let bottom = to.map(\.y).min() ?? 0
            for cell in to where cell.y == bottom {
                particles.emitDust(at: position(of: cell, in: game) - [0, 0.5, 0], color: color)
            }
            shake = max(shake, min(0.15 + distance * 0.01, 0.3))
            snapActive = true
        case let .locked(_, cells):
            for cell in cells { lockGlow[cell] = 1 }
            snapActive = true
        case let .linesCleared(rows, blocks):
            burst(blocks, strength: Float(rows.count), game: game)
            shake = max(shake, rows.count >= 4 ? 1.0 : 0.35 + Float(rows.count) * 0.1)
            if rows.count >= 4 || (rows.count >= 3 && game.ruleset.dimension == .three) { flash = 1 }
        case let .stackTrimmed(_, blocks):
            burst(blocks, strength: 1, game: game)
            shake = max(shake, 0.5)
        case let .rowsCollapsed(rows):
            let removed = Set(rows)
            var newRow = 0
            var removedBelow = 0
            for oldRow in rowDrop.indices {
                if removed.contains(oldRow) {
                    removedBelow += 1
                } else {
                    rowDrop[newRow] = Float(removedBelow)
                    rowDropVelocity[newRow] = 0
                    newRow += 1
                }
            }
        case .held:
            snapActive = true
        case let .scored(action):
            if action.perfectClear {
                flash = 1.4
                shake = 1
            } else if action.tSpin != .none, action.lines > 0 {
                flash = max(flash, 0.6)
            }
        case .levelUp:
            flash = max(flash, 0.7)
        case .finished(.toppedOut):
            shake = 1
        case .finished(.completed):
            flash = max(flash, 0.9)
        }
    }

    private mutating func burst(_ blocks: [ClearedBlock], strength: Float, game: AnyGame) {
        for block in blocks {
            particles.emitBurst(at: position(of: block.cell, in: game), color: color(of: block, in: game),
                                strength: strength)
        }
    }

    // MARK: - Instances

    /// Opaque instances, of which the first `casters` cast shadows, then the translucent ghost instances.
    func buildInstances(game: AnyGame, ghostStyle: GhostStyle) -> (opaque: [Instance], casters: Int, ghost: [Instance]) {
        var opaque: [Instance] = []
        var ghost: [Instance] = []
        // Content waits until the box has finished transforming.
        if stage.isSettled {
            switch game {
            case let .flat(flat): appendBoard(flat, ghostStyle: ghostStyle, opaque: &opaque, ghost: &ghost)
            case let .well(well): appendPit(well, ghostStyle: ghostStyle, opaque: &opaque, ghost: &ghost)
            }
        }
        let frame = stage.frame()
        let casters = opaque.count + (stage.frameCastsShadows ? frame.count : 0)
        return (opaque + frame, casters, ghost)
    }

    /// Clear animation: sweep outwards from the middle, flash white, then implode.
    private static func clearing(distance: Float, progress: Float) -> (scale: Float, flash: Float, t: Float) {
        let t = max(0, min(1, (progress - distance * 0.35) / (1 - 0.35)))
        return (1 - smoothstep(0.35, 1, t), min(1, t * 3), t)
    }

    private func glow(_ cell: Cell, scale: inout Float, emissive: inout Float) {
        guard let glow = lockGlow[cell] else { return }
        emissive += glow * 0.9
        scale *= 1 + glow * 0.04
    }

    private func appendBoard(_ game: Game, ghostStyle: GhostStyle, opaque: inout [Instance], ghost: inout [Instance]) {
        let clearing = Set(game.clearingRows)
        let progress = Float(game.clearProgress)
        for y in 0..<Game.height {
            for x in 0..<Game.width {
                guard let block = game.board[y][x] else { continue }
                var center = Layout.position(x: Float(x), y: Float(y) + rowDrop[y])
                var scale: Float = 1
                var flash: Float = 0
                var emissive: Float = 0.05
                if clearing.contains(y) {
                    let sweep = GameScene.clearing(distance: abs(Float(x) - 4.5) / 4.5, progress: progress)
                    scale = sweep.scale
                    flash = sweep.flash
                    center.z += sweep.t * 0.6
                }
                glow(Cell(x, y), scale: &scale, emissive: &emissive)
                guard scale > 0.01 else { continue }
                opaque.append(Instance(center: center, scale: .init(repeating: scale), color: GameScene.color(block),
                                       emissive: emissive, edgeGlow: block == .garbage ? 0.04 : 0.12, flash: flash))
            }
        }

        if let piece = game.active {
            let color = GameScene.color(piece.kind)
            let pulse = 0.55 + 0.04 * sin(time * 2.5)
            for position in activeVisual {
                opaque.append(Instance(center: position, color: color, emissive: pulse, edgeGlow: 0.6))
            }
            if ghostStyle != .off, let shadowPiece = game.ghost, shadowPiece.origin != piece.origin {
                let ghostColor = ghostStyle == .gray ? GameScene.ghostGray : color
                for cell in shadowPiece.cells {
                    ghost.append(Instance(center: Layout.position(x: Float(cell.x), y: Float(cell.y)),
                                          color: ghostColor, opacity: 0.9, style: .ghost))
                }
            }
        }

        let yaw: Float = 0.25
        for (index, kind) in game.nextQueue.enumerated() {
            let scale: Float = index == 0 ? 0.78 : 0.6
            let y = Layout.previewTopY - (index == 0 ? 0 : 1.1 + Float(index) * 2.7)
            appendPreview(kind.cells(rotation: 0).map { SIMD3(Float($0.x), Float($0.y), 0) }, color: GameScene.color(kind),
                          at: [Layout.nextX, y, 0], scale: scale, rotation: simd_quatf(angle: yaw, axis: [0, 1, 0]),
                          dimmed: false, to: &opaque)
        }
        if let held = game.held {
            appendPreview(held.cells(rotation: 0).map { SIMD3(Float($0.x), Float($0.y), 0) }, color: GameScene.color(held),
                          at: [Layout.holdX, Layout.previewTopY, 0], scale: 0.78,
                          rotation: simd_quatf(angle: -yaw, axis: [0, 1, 0]), dimmed: !game.canHold, to: &opaque)
        }
    }

    private func appendPit(_ game: WellGame, ghostStyle: GhostStyle, opaque: inout [Instance], ghost: inout [Instance]) {
        let side = game.pit.side
        let clearing = Set(game.clearingLayers)
        let progress = Float(game.clearProgress)
        let middle = Float(side - 1) / 2
        for y in 0..<game.pit.depth {
            for z in 0..<side {
                for x in 0..<side {
                    let cell = Cell(x, y, z)
                    guard let block = game[cell] else { continue }
                    var center = stage.position(x: Float(x), y: Float(y) + rowDrop[y], z: Float(z))
                    var scale: Float = 1
                    var flash: Float = 0
                    var emissive: Float = 0.08
                    if clearing.contains(y) {
                        let distance = max(abs(Float(x) - middle), abs(Float(z) - middle)) / max(middle, 1)
                        let sweep = GameScene.clearing(distance: distance, progress: progress)
                        scale = sweep.scale
                        flash = sweep.flash
                        center.y += sweep.t * 0.6
                    }
                    glow(cell, scale: &scale, emissive: &emissive)
                    guard scale > 0.01 else { continue }
                    let color = block == .garbage ? GameScene.color(block) : GameScene.layerColor(y)
                    opaque.append(Instance(center: center, scale: .init(repeating: scale), color: color,
                                           emissive: emissive, edgeGlow: block == .garbage ? 0.04 : 0.14, flash: flash))
                }
            }
        }

        if let piece = game.active {
            let color = GameScene.color(piece.kind)
            let pulse = 0.55 + 0.04 * sin(time * 2.5)
            for offset in piece.kind.offsets {
                let local = SIMD3<Float>(Float(offset.x), Float(offset.y), Float(offset.z))
                opaque.append(Instance(center: pivotVisual + turnVisual.act(local), rotation: turnVisual, color: color,
                                       emissive: pulse, edgeGlow: 0.6))
            }
            if ghostStyle != .off, let landing = game.ghost, landing.position != piece.position {
                let ghostColor = ghostStyle == .gray ? GameScene.ghostGray : color
                for cell in landing.cells {
                    ghost.append(Instance(center: stage.position(of: cell), color: ghostColor, opacity: 0.9,
                                          style: .ghost))
                }
            }
        }

        // The next pieces tumble slowly beside the pit so their 3D shape reads.
        for (index, kind) in game.nextQueue.enumerated() {
            let size: Float = index == 0 ? 0.95 : 0.7
            let hudY = Layout.previewTopY - (index == 0 ? 0 : 1.6 + Float(index) * 3.2)
            let spin = simd_quatf(angle: time * 0.6 + Float(index), axis: [0, 1, 0])
            let tilt = simd_quatf(angle: 0.55, axis: normalize(SIMD3<Float>(1, 0, 1)))
            appendPreview(kind.offsets.map { SIMD3(Float($0.x), Float($0.y), Float($0.z)) }, color: GameScene.color(kind),
                          at: stage.world(hud: [stage.columnX, hudY]), scale: size * stage.pitScale,
                          rotation: tilt * spin, dimmed: false, to: &opaque)
        }
    }

    private func appendPreview(_ cells: [SIMD3<Float>], color: SIMD3<Float>, at center: SIMD3<Float>, scale: Float,
                               rotation: simd_quatf, dimmed: Bool, to instances: inout [Instance]) {
        let low = cells.reduce(SIMD3<Float>(repeating: .infinity)) { simd_min($0, $1) }
        let high = cells.reduce(SIMD3<Float>(repeating: -.infinity)) { simd_max($0, $1) }
        let middle = (low + high) / 2
        let tint = dimmed ? color * 0.25 : color
        for cell in cells {
            instances.append(Instance(center: center + rotation.act((cell - middle) * scale), scale: .init(repeating: scale),
                                      rotation: rotation, color: tint, emissive: dimmed ? 0 : 0.25, edgeGlow: 0.3))
        }
    }
}

private func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = max(0, min(1, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)
}
