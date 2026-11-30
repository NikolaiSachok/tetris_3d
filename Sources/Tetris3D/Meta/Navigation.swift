import Foundation
import MetaGame
import TetrisCore

enum MenuPage: Equatable {
    case main, play, leaderboards, achievements, stats, settings
}

enum MainMenuItem: CaseIterable {
    case play, leaderboards, achievements, stats, settings, quit

    var title: String {
        switch self {
        case .play: "PLAY"
        case .leaderboards: "LEADERBOARDS"
        case .achievements: "ACHIEVEMENTS"
        case .stats: "STATS"
        case .settings: "SETTINGS"
        case .quit: "QUIT"
        }
    }

    var page: MenuPage? {
        switch self {
        case .play: .play
        case .leaderboards: .leaderboards
        case .achievements: .achievements
        case .stats: .stats
        case .settings: .settings
        case .quit: nil
        }
    }
}

enum SettingsItem: CaseIterable {
    case ghost, rotation, controls, pitSize, pitDepth, music, effects

    var title: String {
        switch self {
        case .ghost: "GHOST PIECE"
        case .rotation: "ROTATION"
        case .controls: "CONTROLS HINT"
        case .pitSize: "3D PIT SIZE"
        case .pitDepth: "3D PIT DEPTH"
        case .music: "MUSIC VOLUME"
        case .effects: "EFFECTS VOLUME"
        }
    }

    /// Switches and choices, which RETURN and clicks step through; volumes are sliders.
    var isDiscrete: Bool { self != .music && self != .effects }
}

extension RotationDirection {
    var title: String {
        switch self {
        case .counterclockwise: "LEFT"
        case .clockwise: "RIGHT"
        }
    }

    var opposite: RotationDirection { self == .clockwise ? .counterclockwise : .clockwise }
}

extension GhostStyle {
    var title: String {
        switch self {
        case .colored: "COLOR"
        case .gray: "GRAY"
        case .off: "OFF"
        }
    }
}

enum PauseItem: CaseIterable {
    case resume, settings, restart, leave
}

enum ResultsItem: CaseIterable {
    case retry, menu

    var title: String {
        switch self {
        case .retry: "RETRY"
        case .menu: "MENU"
        }
    }
}

/// Keyboard selection on every menu-like screen.
struct MenuState: Equatable {
    var main = 0
    var mode = 0
    var leaderboard = GameMode.marathon
    var leaderboardDimension = GameDimension.two
    /// The 3D leaderboards shown: the pit last played or set.
    var leaderboardPit = PitSize.classic
    var setting = 0
    var pause = 0
    /// The pause menu has its settings page open.
    var pauseSettings = false
    var results = 0
    /// The leaderboard entry the last game set, highlighted until another game is played.
    var highlightedEntry: UUID?
}

extension GameDimension {
    var title: String { self == .two ? "2D" : "3D" }
    var other: GameDimension { self == .two ? .three : .two }
}

extension Ruleset {
    var tagline: String {
        let unit = dimension == .two ? "lines" : "layers"
        switch mode {
        case .marathon: return "Clear \(lineGoal ?? 0) \(unit) as the speed climbs."
        case .sprint: return "Clear \(lineGoal ?? 0) \(unit) as fast as you can."
        case .ultra: return "Score as much as you can in two minutes."
        case .dig:
            let rows = garbageRows
            let what = dimension == .two ? "rows" : "layers"
            return "Dig through \(rows == 10 ? "ten" : "\(rows)") \(what) of garbage."
        case .zen: return "No clock, no pressure, no game over."
        }
    }

    /// "MARATHON" in 2D, "3D MARATHON · 5×5×12" in a pit.
    var title: String {
        guard let pit else { return mode.title }
        return "3D \(mode.title) · \(pit.title)"
    }
}

extension GameMode {
    static let ranked = allCases.filter { $0.ranking != .unranked }

    var title: String { rawValue.uppercased() }

    var symbol: String {
        switch self {
        case .marathon: "figure.run"
        case .sprint: "hare.fill"
        case .ultra: "timer"
        case .dig: "hammer.fill"
        case .zen: "leaf.fill"
        }
    }

    /// The 3-2-1 countdown only matters when the clock is part of the challenge.
    var hasCountdown: Bool { self == .sprint || self == .ultra || self == .dig }
}

enum Format {
    /// `1:02.34`
    static func time(_ seconds: Double) -> String {
        let centis = Int((max(seconds, 0) * 100).rounded(.down))
        return String(format: "%d:%02d.%02d", centis / 6000, centis / 100 % 60, centis % 100)
    }

    /// `12:05`
    static func minutes(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// `2h 05m`, `12m 30s`
    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds)
        if total >= 3600 { return String(format: "%dh %02dm", total / 3600, total / 60 % 60) }
        return String(format: "%dm %02ds", total / 60, total % 60)
    }
}
