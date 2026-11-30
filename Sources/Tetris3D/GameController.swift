import AppKit
import MetaGame
import Observation
import simd
import TetrisCore

/// Owns the session: screens, keyboard input, attract-mode autopilot, the running game and the values the HUD shows.
@MainActor
@Observable
final class GameController {
    enum Screen: Equatable {
        case menu(MenuPage)
        /// 3-2-1-GO before a timed game starts.
        case countdown
        case playing
        case paused
        case results
    }

    /// A finished game, as the result screen shows it.
    struct Result {
        let session: SessionRecord
        let report: GameReport
        /// The mode's best before this game.
        let previousBest: LeaderboardEntry?
    }

    static let countdownLength = 3.0
    /// How long "GO" stays up once play has started.
    static let goDuration = 0.7
    /// How long the board stays on screen after the last move before the result screen appears.
    static let resultsDelay = 1.4

    private(set) var screen = Screen.menu(.main)
    var menu = MenuState()
    private(set) var hud = HUDStats()
    private(set) var result: Result?
    private(set) var layout = HUDLayout()
    /// 3, 2, 1, then 0 for "GO"; nil when no countdown is showing.
    private(set) var countdownStep: Int?
    /// The box is transforming between 2D and 3D (or between pit sizes); menus fade back to let it show.
    private(set) var isStaging = false
    let profile: ProfileModel
    let feedback = Feedback()
    @ObservationIgnored let audio = AudioEngine()

    @ObservationIgnored private(set) var game: AnyGame
    @ObservationIgnored private(set) var scene = GameScene()
    @ObservationIgnored private var session: SessionRecord?
    /// Seconds until play starts, running on to `-goDuration` while "GO" shows.
    @ObservationIgnored private var countdownClock = -GameController.goDuration
    @ObservationIgnored private var resultsTimer: Double?
    @ObservationIgnored private var pilotTarget: (rotation: Int, x: Int)?
    @ObservationIgnored private var wellPilotTarget: WellAutoPilot.Target?
    @ObservationIgnored private var pilotTimer = 0.0
    @ObservationIgnored private var shiftDown = false
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var resignObserver: NSObjectProtocol?

    init(profile: ProfileModel) {
        self.profile = profile
        game = AnyGame(GameController.attractRuleset(profile.settings))
        scene.jump(to: profile.settings.dimension, pit: profile.settings.pit)
        menu.leaderboardDimension = profile.settings.dimension
        menu.leaderboardPit = profile.settings.pit
        applyVolumes()
        audio.playMusic(.menu)
    }

    var ghostStyle: GhostStyle { session != nil && !game.isFinished ? profile.settings.ghost : .off }

    /// The game type and pit chosen in the menu and settings.
    static func ruleset(_ mode: GameMode, _ settings: Settings) -> Ruleset {
        Ruleset(mode: mode, pit: settings.dimension == .three ? settings.pit : nil)
    }

    /// The silent game the autopilot plays behind the menu.
    private static func attractRuleset(_ settings: Settings) -> Ruleset { ruleset(.zen, settings) }

    // MARK: - Lifecycle

    func start() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            let input = KeyInput(event)
            return MainActor.assumeIsolated { self.handle(input) } ? nil : event
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            #if DEBUG
            // Unattended debug runs keep playing in the background.
            if DebugLaunch.autoplay { return }
            #endif
            MainActor.assumeIsolated { self?.pause() }
        }
    }

    func tick(dt: Float) {
        guard screen != .paused else { return }
        let seconds = Double(dt)
        feedback.update(dt: seconds)
        // Nothing runs until the box has finished transforming.
        let settled = scene.stage.isSettled
        if settled { advanceCountdown(seconds) }

        switch screen {
        case .menu where settled:
            runAutopilot(dt: seconds)
            game.update(dt: seconds)
        case .playing where settled, .results where settled:
            #if DEBUG
            if DebugLaunch.autoplay, screen == .playing { runAutopilot(dt: seconds) }
            #endif
            game.update(dt: seconds)
        default:
            break
        }

        let events = game.drainEvents()
        scene.update(dt: dt, game: game, events: events)
        if session != nil {
            playSounds(for: events)
            record(events)
        }
        audio.setDanger(session != nil ? scene.danger : 0)
        let stats = HUDStats(game.state)
        if stats != hud { hud = stats }
        let staging = !scene.stage.isSettled
        if staging != isStaging { isStaging = staging }

        if let timer = resultsTimer {
            resultsTimer = timer - seconds
            if timer - seconds <= 0 { showResults() }
        }
    }

    /// Re-projects the HUD anchors, given in HUD units, which in 2D are world units on the board plane.
    func updateLayout(project: (SIMD2<Float>) -> CGPoint) {
        let column = scene.stage.columnX
        let unit = abs(project([1, 0]).x - project([0, 0]).x)
        let updated = HUDLayout(
            hold: project([-column, Layout.previewTopY + 2.2]),
            next: project([column, Layout.previewTopY + 2.2]),
            stats: project([-column, Layout.previewTopY - 4.2]),
            controls: project([-column, -10.2]),
            callout: project([column, -6.6]),
            boardCenter: project([0, 1.5]),
            toast: project([0, -12]),
            unit: unit
        )
        if updated != layout { layout = updated }
    }

    // MARK: - Game flow

    func play(_ mode: GameMode) {
        play(GameController.ruleset(mode, profile.settings))
    }

    func play(_ ruleset: Ruleset) {
        let mode = ruleset.mode
        closeSession()
        game = AnyGame(ruleset)
        scene.reset()
        // A pit size changed from the pause menu takes effect here, with the box morphing first.
        scene.prepare(for: ruleset.dimension, pit: ruleset.pit ?? profile.settings.pit)
        feedback.clearCallouts()
        session = SessionRecord(ruleset: ruleset)
        result = nil
        resultsTimer = nil
        resetPilot()
        menu.pause = 0
        menu.results = 0
        menu.highlightedEntry = nil
        countdownClock = mode.hasCountdown ? GameController.countdownLength : -GameController.goDuration
        countdownStep = nil
        screen = mode.hasCountdown ? .countdown : .playing
        hud = HUDStats(game.state)
        audio.setPaused(false)
        audio.setIntensity(level: game.level)
        // Timed modes start their music on "GO".
        if mode.hasCountdown { audio.stopMusic() } else { audio.playMusic(.game) }
    }

    func pause() {
        guard screen == .playing || screen == .countdown, resultsTimer == nil else { return }
        menu.pause = 0
        menu.pauseSettings = false
        // Keys let go while paused never reach the game, so nothing may stay held.
        for action in [GameAction.left, .right, .forward, .backward, .softDrop] { game.release(action) }
        screen = .paused
        audio.setPaused(true)
        audio.play(.pause)
    }

    func resume() {
        guard screen == .paused else { return }
        screen = countdownClock > 0 ? .countdown : .playing
        audio.setPaused(false)
        audio.play(.pause)
    }

    /// Plays the same mode again, picking up any game type or pit change made in the pause settings.
    func restart() {
        play(game.mode)
    }

    /// Leaves the game from the pause menu. Zen has no ending of its own, so leaving it is how a session finishes.
    func leaveGame() {
        if game.mode == .zen {
            showResults()
        } else {
            showMenu()
        }
    }

    func showMenu(_ page: MenuPage = .main) {
        if case .menu = screen {} else {
            closeSession()
            game = AnyGame(GameController.attractRuleset(profile.settings))
            scene.reset()
            scene.prepare(for: profile.settings.dimension, pit: profile.settings.pit)
            resetPilot()
            feedback.clearCallouts()
        }
        result = nil
        resultsTimer = nil
        countdownClock = -GameController.goDuration
        countdownStep = nil
        screen = .menu(page)
        audio.setPaused(false)
        audio.playMusic(.menu)
    }

    /// Applies a game type or pit change from the menu: the attract game bursts apart, the box transforms and a fresh
    /// game of the new kind starts in it. During a game the change waits for the next one.
    func applyStage() {
        guard case .menu = screen else { return }
        let settings = profile.settings
        let ruleset = GameController.attractRuleset(settings)
        guard ruleset != game.ruleset else { return }
        scene.transform(to: settings.dimension, pit: settings.pit, dissolving: game)
        game = AnyGame(ruleset)
        _ = game.drainEvents()
        resetPilot()
        audio.play(.stageShift(rising: settings.dimension == .three))
    }

    func quit() {
        closeSession()
        NSApplication.shared.terminate(nil)
    }

    /// Records a game that is left before its result screen, so its lines, playtime and any finish still count.
    private func closeSession() {
        if let session, session.piecesPlaced > 0 { _ = profile.record(session) }
        session = nil
    }

    private func showResults() {
        resultsTimer = nil
        guard let session else { return }
        let previousBest = profile.profile.leaderboard(session.ruleset).best
        let report = profile.record(session)
        result = Result(session: session, report: report, previousBest: previousBest)
        self.session = nil
        menu.results = 0
        if session.mode.ranking != .unranked {
            menu.leaderboard = session.mode
            menu.leaderboardDimension = session.dimension
            if let pit = session.ruleset.pit { menu.leaderboardPit = pit }
        }
        menu.highlightedEntry = report.entryID
        feedback.clearCallouts()
        screen = .results
        audio.setPaused(false)
        audio.playMusic(.menu)
    }

    private func record(_ events: [GameEvent]) {
        guard var session else { return }
        session.record(events, from: game.state)
        self.session = session

        for event in events {
            switch event {
            case let .scored(action): feedback.post(action, in: game.ruleset.dimension)
            case let .levelUp(level): feedback.postLevel(level)
            case let .finished(outcome):
                feedback.postFinish(game.mode, outcome)
                resultsTimer = GameController.resultsDelay
            default: break
            }
        }
        // Only locks change what has been earned. The result screen lists a finished game's unlocks instead.
        if !game.isFinished, events.contains(where: { if case .locked = $0 { true } else { false } }) {
            for achievement in profile.unlockAchievements(during: session) {
                feedback.post(achievement)
                audio.play(.achievement)
            }
        }
    }

    private func advanceCountdown(_ seconds: Double) {
        guard countdownClock > -GameController.goDuration, screen == .countdown || screen == .playing else { return }
        countdownClock -= seconds
        if screen == .countdown, countdownClock <= 0 { screen = .playing }
        let step: Int? = if countdownClock > 0 {
            Int(countdownClock.rounded(.up))
        } else {
            countdownClock > -GameController.goDuration ? 0 : nil
        }
        guard step != countdownStep else { return }
        countdownStep = step
        switch step {
        case 0:
            audio.play(.go)
            audio.playMusic(.game)
        case .some:
            audio.play(.countdown)
        case nil:
            break
        }
    }

    // MARK: - Attract mode

    private func resetPilot() {
        pilotTarget = nil
        wellPilotTarget = nil
        pilotTimer = 0
    }

    private func runAutopilot(dt: Double) {
        pilotTimer += dt
        switch game {
        case let .flat(flat): runAutopilot(flat)
        case let .well(well): runAutopilot(well)
        }
    }

    private func runAutopilot(_ flat: Game) {
        guard let piece = flat.active else {
            pilotTarget = nil
            return
        }
        if pilotTarget == nil { pilotTarget = AutoPilot.bestTarget(for: flat) }
        guard pilotTimer >= 0.09, let target = pilotTarget else { return }
        pilotTimer = 0

        if piece.rotation != target.rotation {
            game.press(.rotateCW)
        } else if piece.origin.x < target.x {
            tap(.right)
        } else if piece.origin.x > target.x {
            tap(.left)
        } else {
            game.press(.hardDrop)
            pilotTarget = nil
        }
    }

    private func runAutopilot(_ well: WellGame) {
        guard let piece = well.active else {
            wellPilotTarget = nil
            return
        }
        if wellPilotTarget == nil { wellPilotTarget = WellAutoPilot.bestTarget(for: well) }
        // A little slower than in 2D so each turn of the piece reads.
        guard pilotTimer >= 0.13, let target = wellPilotTarget else { return }
        pilotTimer = 0

        let action = WellAutoPilot.nextAction(for: piece, towards: target)
        tap(action)
        // Blocked by a wall or the stack: drop where it is rather than pushing forever.
        if action == .hardDrop || game.isFinished {
            wellPilotTarget = nil
        } else if case let .well(moved) = game, moved.active == piece {
            game.press(.hardDrop)
            wellPilotTarget = nil
        }
    }

    private func tap(_ action: GameAction) {
        game.press(action)
        game.release(action)
    }

    // MARK: - Keyboard

    enum Key: UInt16 {
        case returnKey = 36, space = 49, escape = 53
        case left = 123, right = 124, down = 125, up = 126
        case z = 6, x = 7, c = 8, p = 35, r = 15
        case q = 12, w = 13, e = 14
    }

    /// Returns true when the event was consumed.
    private func handle(_ event: KeyInput) -> Bool {
        if event.type == .flagsChanged {
            let down = event.modifierFlags.contains(.shift)
            // In 3D shift reverses the turn keys instead of holding.
            if down, !shiftDown, screen == .playing, game.ruleset.dimension == .two { game.press(.hold) }
            shiftDown = down
            return false
        }
        if event.modifierFlags.contains(.command) { return false }
        guard let key = Key(rawValue: event.keyCode) else { return false }
        let isDown = event.type == .keyDown

        switch screen {
        case .playing, .countdown:
            handleGameplay(key, isDown: isDown, isRepeat: event.isARepeat)
        default:
            if isDown { handleMenu(key) }
        }
        return true
    }

    private func handleGameplay(_ key: Key, isDown: Bool, isRepeat: Bool) {
        if isDown, key == .p || key == .escape {
            pause()
            return
        }
        if isDown, key == .r {
            restart()
            return
        }
        // The game waits, unseen, while the box transforms.
        guard screen == .playing, scene.stage.isSettled, let action = action(for: key) else { return }
        if isDown {
            // Movement keys run their own DAS; ignore the OS key repeat.
            guard !isRepeat else { return }
            game.press(action)
            if action == .softDrop, !game.isFinished { audio.play(.softDrop) }
        } else {
            game.release(action)
        }
    }

    private static func action(rotating direction: RotationDirection) -> GameAction {
        direction == .clockwise ? .rotateCW : .rotateCCW
    }

    private func action(for key: Key) -> GameAction? {
        if game.ruleset.dimension == .three {
            return switch key {
            case .left: .left
            case .right: .right
            case .up: .forward
            case .down: .backward
            case .space: .hardDrop
            case .q: .rotate(.x, reversed: shiftDown)
            case .w: .rotate(.z, reversed: shiftDown)
            case .e: .rotate(.y, reversed: shiftDown)
            default: nil
            }
        }
        return switch key {
        case .left: .left
        case .right: .right
        case .down: .softDrop
        case .space: .hardDrop
        case .up, .x: GameController.action(rotating: profile.settings.rotation)
        case .z: GameController.action(rotating: profile.settings.rotation.opposite)
        case .c: .hold
        default: nil
        }
    }
}

/// The parts of an `NSEvent` the controller needs, captured so they can cross into main-actor code.
private struct KeyInput: Sendable {
    let type: NSEvent.EventType
    let keyCode: UInt16
    let modifierFlags: NSEvent.ModifierFlags
    let isARepeat: Bool

    init(_ event: NSEvent) {
        type = event.type
        modifierFlags = event.modifierFlags
        keyCode = event.type == .flagsChanged ? 0 : event.keyCode
        isARepeat = event.type == .keyDown ? event.isARepeat : false
    }
}

/// What the in-game HUD shows, refreshed every frame but only published when it changes.
struct HUDStats: Equatable {
    var ruleset = Ruleset(mode: .zen)
    var mode = GameMode.zen
    var score = 0
    var lines = 0
    var level = 1
    /// Hundredths of a second, so the clock redraws at most 100 times a second.
    var centiseconds = 0
    var linesRemaining: Int?
    var remainingCentiseconds: Int?
    var garbageRemaining = 0

    init() {}

    init(_ game: any PlayableGame) {
        ruleset = game.ruleset
        mode = game.mode
        score = game.score
        lines = game.lines
        level = game.level
        centiseconds = Int(game.elapsed * 100)
        linesRemaining = game.linesRemaining
        remainingCentiseconds = game.timeRemaining.map { Int(($0 * 100).rounded(.up)) }
        garbageRemaining = game.garbageRemaining
    }
}

/// Screen positions (in points) of HUD anchors, projected from the 3D layout.
struct HUDLayout: Equatable {
    var hold = CGPoint.zero
    var next = CGPoint.zero
    var stats = CGPoint.zero
    var controls = CGPoint.zero
    /// Scoring callouts: the free space under the next queue.
    var callout = CGPoint.zero
    /// Banners and the countdown: the middle of the well, slightly above centre.
    var boardCenter = CGPoint.zero
    /// Achievement toasts: under the well.
    var toast = CGPoint.zero
    /// Points per world unit at the board's depth.
    var unit: CGFloat = 20
}
