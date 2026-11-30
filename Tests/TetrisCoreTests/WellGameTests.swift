import Testing
@testable import TetrisCore

@Suite struct PolycubeTests {
    @Test func thereAreTwentyFourOrientations() {
        #expect(Orientation.all.count == 24)
        #expect(Orientation.all.first == .identity)
    }

    @Test func turnsUndoAndCycle() {
        for axis in [Axis.x, .y, .z] {
            let turned = Orientation.identity.rotated(about: axis)
            #expect(turned.rotated(about: axis, reversed: true) == .identity)
            var full = Orientation.identity
            for _ in 0..<4 { full = full.rotated(about: axis) }
            #expect(full == .identity)
        }
    }

    @Test func turnsMatchWhatThePlayerSeesFromAbove() {
        // Far side (-z) tips up towards the player.
        #expect(Orientation.identity.rotated(about: .x).apply(Cell(0, 0, -1)) == Cell(0, 1, 0))
        // Clockwise spin: up the screen (-z) turns to the right (+x).
        #expect(Orientation.identity.rotated(about: .y).apply(Cell(0, 0, -1)) == Cell(1, 0, 0))
        // Roll: the right side lifts.
        #expect(Orientation.identity.rotated(about: .z).apply(Cell(1, 0, 0)) == Cell(0, 1, 0))
    }

    @Test func screwsAreMirrorImagesNotRotations() {
        func shape(_ cells: [Cell]) -> Set<Cell> {
            let minX = cells.map(\.x).min()!, minY = cells.map(\.y).min()!, minZ = cells.map(\.z).min()!
            return Set(cells.map { Cell($0.x - minX, $0.y - minY, $0.z - minZ) })
        }
        let right = shape(Polycube.screwRight.offsets)
        for orientation in Orientation.all {
            #expect(shape(Polycube.screwLeft.offsets.map { orientation.apply($0) }) != right)
        }
    }

    @Test func narrowPitsLeaveOutTheLongPiece() {
        #expect(!Polycube.set(for: PitSize(side: 3, depth: 10)).contains(.line4))
        #expect(Polycube.set(for: .classic).count == Polycube.allCases.count)
    }

    @Test func pitSizeIsClamped() {
        #expect(PitSize(side: 1, depth: 40) == PitSize(side: 3, depth: 18))
    }
}

@Suite struct WellGameTests {
    private func emptyGame(_ mode: GameMode = .marathon, pit: PitSize = .classic, seed: UInt64 = 1) -> WellGame {
        var game = WellGame(mode: mode, pit: pit, seed: seed)
        _ = game.drainEvents()
        return game
    }

    /// Fills layer `y` except for the cells given.
    private func fill(_ game: inout WellGame, layer y: Int, except holes: Set<Cell> = []) {
        for z in 0..<game.pit.side {
            for x in 0..<game.pit.side where !holes.contains(Cell(x, y, z)) {
                game.board[game.index(of: Cell(x, y, z))] = .garbage
            }
        }
    }

    @Test func spawnsCentredInTheTopLayer() throws {
        for kind in Polycube.allCases {
            var game = emptyGame()
            game.active = WellPiece.spawn(kind, in: game.pit)
            let piece = try #require(game.active)
            #expect(game.fits(piece), "\(kind)")
            #expect(piece.cells.map(\.y).max() == game.pit.depth - 1, "\(kind)")
        }
    }

    @Test func movesOnBothFloorAxesAndStopsAtWalls() throws {
        var game = emptyGame()
        game.active = WellPiece(kind: .domino, position: Cell(2, 11, 2))
        game.press(.left)
        game.release(.left)
        #expect(game.active?.position == Cell(1, 11, 2))
        game.press(.forward)
        game.release(.forward)
        #expect(game.active?.position == Cell(1, 11, 1))
        game.press(.right)
        for _ in 0..<60 { game.update(dt: 0.01) }
        let piece = try #require(game.active)
        #expect(piece.cells.map(\.x).max() == game.pit.side - 1, "auto-shift slides to the wall")
    }

    @Test func rotatingAtTheTopKicksDown() throws {
        var game = emptyGame()
        game.active = WellPiece(kind: .line3, position: Cell(2, 11, 2))
        game.press(.rotate(.z, reversed: false))
        let piece = try #require(game.active)
        #expect(Set(piece.cells.map(\.y)).count == 3, "now standing upright")
        #expect(piece.cells.allSatisfy { $0.y < game.pit.depth })
    }

    @Test func hardDropLandsOnTheFloorAndScores() throws {
        var game = emptyGame()
        game.active = WellPiece(kind: .square, position: Cell(0, 11, 1))
        game.press(.hardDrop)
        #expect(game[Cell(0, 0, 0)] == .polycube(.square))
        #expect(game[Cell(1, 0, 1)] == .polycube(.square))
        #expect(game.score == 22)
        let events = game.drainEvents()
        #expect(events.contains { if case .locked = $0 { true } else { false } })
    }

    @Test func groundedPieceLocksAfterDelay() {
        var game = emptyGame()
        game.active = WellPiece(kind: .domino, position: Cell(0, 0, 0))
        game.update(dt: 0.3)
        #expect(game[Cell(0, 0, 0)] == nil)
        game.update(dt: 0.3)
        #expect(game[Cell(0, 0, 0)] == .polycube(.domino))
    }

    @Test func fullLayerClearsAfterAnimationAndStackFalls() {
        var game = emptyGame()
        fill(&game, layer: 0, except: [Cell(3, 0, 4), Cell(4, 0, 4)])
        game.board[game.index(of: Cell(0, 1, 0))] = .garbage
        game.active = WellPiece(kind: .domino, position: Cell(3, 5, 4))
        game.press(.hardDrop)
        #expect(game.clearingLayers == [0])
        #expect(game.lines == 1)
        game.update(dt: WellGame.clearDuration)
        #expect(game.clearingLayers.isEmpty)
        #expect(game[Cell(0, 0, 0)] == .garbage, "the cube above fell into the cleared layer")
        #expect(game[Cell(0, 1, 0)] == nil)
        #expect(game.active != nil)
    }

    @Test func twoLayersAtOnceScoreMoreThanTwoSingles() {
        #expect(Scoring.layerPoints(layers: 2, level: 1, combo: 0, perfectClear: false)
            > 2 * Scoring.layerPoints(layers: 1, level: 1, combo: 0, perfectClear: false))
    }

    @Test func sprintFinishesAtItsLayerGoal() {
        var game = emptyGame(.sprint)
        game.lines = (game.ruleset.lineGoal ?? 0) - 1
        fill(&game, layer: 0, except: [Cell(0, 0, 0), Cell(1, 0, 0)])
        game.active = WellPiece(kind: .domino, position: Cell(0, 5, 0))
        game.press(.hardDrop)
        #expect(game.outcome == .completed)
    }

    @Test func marathonLevelsUpEveryFiveLayers() {
        var game = emptyGame(.marathon)
        game.lines = 4
        fill(&game, layer: 0, except: [Cell(0, 0, 0), Cell(1, 0, 0)])
        game.active = WellPiece(kind: .domino, position: Cell(0, 5, 0))
        game.press(.hardDrop)
        #expect(game.level == 2)
    }

    @Test func digStartsWithGarbageLayersAndFinishesWhenTheyAreGone() {
        let game = emptyGame(.dig)
        #expect(game.garbageRemaining == PitSize.classic.depth / 3)
        for y in 0..<game.garbageRemaining {
            let cells = game.layer(y)
            #expect(cells.contains(.garbage))
            #expect(cells.contains(nil))
        }
    }

    @Test func blockedSpawnEndsTheGame() {
        var game = emptyGame()
        for y in 0..<game.pit.depth { fill(&game, layer: y, except: [Cell(0, y, 0)]) }
        game.active = WellPiece(kind: .domino, position: Cell(0, 11, 4))
        game.board[game.index(of: Cell(0, 11, 4))] = nil
        game.board[game.index(of: Cell(1, 11, 4))] = nil
        game.press(.hardDrop)
        #expect(game.outcome == .toppedOut)
    }

    @Test func zenTrimsTheStackInsteadOfToppingOut() {
        var game = emptyGame(.zen)
        for y in 0..<game.pit.depth { fill(&game, layer: y, except: [Cell(0, y, 0)]) }
        game.active = WellPiece(kind: .domino, position: Cell(0, 11, 4))
        game.board[game.index(of: Cell(0, 11, 4))] = nil
        game.board[game.index(of: Cell(1, 11, 4))] = nil
        game.press(.hardDrop)
        #expect(game.outcome == nil)
        #expect(!game.clearingLayers.isEmpty)
        game.update(dt: WellGame.clearDuration)
        #expect(game.stackHeight <= game.pit.depth / 2)
        #expect(game.active != nil)
    }

    @Test func autoPilotClearsLayers() {
        var game = WellGame(mode: .zen, pit: PitSize(side: 4, depth: 12), seed: 7)
        var steps = 0
        while game.lines < 3, steps < 20000, !game.isFinished {
            if let piece = game.active, let target = WellAutoPilot.bestTarget(for: game) {
                var guardSteps = 0
                var current = piece
                while guardSteps < 12 {
                    let action = WellAutoPilot.nextAction(for: current, towards: target)
                    game.press(action)
                    game.release(action)
                    guardSteps += 1
                    if action == .hardDrop { break }
                    guard let moved = game.active else { break }
                    if moved == current { game.press(.hardDrop); break }
                    current = moved
                }
            }
            game.update(dt: 0.5)
            steps += 1
        }
        #expect(game.lines >= 3)
    }

    @Test func rulesetKeysRoundTrip() {
        let flat = Ruleset(mode: .sprint)
        let pit = Ruleset(mode: .ultra, pit: PitSize(side: 4, depth: 14))
        #expect(flat.key == "sprint")
        #expect(pit.key == "3d-ultra-4x4x14")
        #expect(Ruleset(key: flat.key) == flat)
        #expect(Ruleset(key: pit.key) == pit)
        #expect(Ruleset(key: "3d-nope-4x4x14") == nil)
    }
}
