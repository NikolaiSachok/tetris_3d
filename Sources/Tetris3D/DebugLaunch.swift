#if DEBUG
import AppKit
import MetaGame
import TetrisCore

/// Debug-build launch hooks for checking screens without a keyboard:
/// - `TETRIS_DATA_DIR=<dir>` keeps a separate profile.
/// - `TETRIS_DIMENSION=2d|3d` and `TETRIS_PIT=<side>x<depth>` pick the game type and pit (with `TETRIS_DATA_DIR`).
/// - `TETRIS_SCREEN=<page|mode|pause|pause-settings>` opens a screen.
/// - `TETRIS_AUTOPLAY=1` lets the autopilot play the started game.
/// - `TETRIS_SCRIPT=<seconds>:<command>;…` runs commands later: `2d`, `3d`, `play:<mode>`, `menu:<page>`, `pause`.
/// - `TETRIS_TIMESCALE=<factor>` slows (or speeds) the simulation, for inspecting animations.
/// - `TETRIS_QUIT_AFTER=<seconds>` quits on its own.
/// The window number is printed as `TETRIS_WINDOW <number>` so tools can capture just this window.
enum DebugLaunch {
    private static let environment = ProcessInfo.processInfo.environment

    static var profileStore: ProfileStore? {
        environment["TETRIS_DATA_DIR"].map { ProfileStore(url: URL(filePath: $0).appending(path: "profile.json")) }
    }

    static var autoplay: Bool { environment["TETRIS_AUTOPLAY"] == "1" }

    static let timeScale = environment["TETRIS_TIMESCALE"].flatMap(Float.init) ?? 1

    /// Applies the game type and pit overrides to the profile before the controller reads it.
    @MainActor
    static func prepare(_ profile: ProfileModel) -> ProfileModel {
        // Overrides are saved, so they only apply to a separate debug profile.
        guard profileStore != nil else { return profile }
        var settings = profile.settings
        if let dimension = environment["TETRIS_DIMENSION"].flatMap(GameDimension.init) { settings.dimension = dimension }
        if let pit = environment["TETRIS_PIT"].flatMap(pitSize) { settings.pit = pit }
        profile.settings = settings
        return profile
    }

    @MainActor
    static func apply(to controller: GameController) {
        if let name = environment["TETRIS_SCREEN"] { run(name, on: controller) }
        for step in (environment["TETRIS_SCRIPT"] ?? "").split(separator: ";") {
            let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let delay = Double(parts[0]) else { continue }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated { run(parts[1], on: controller) }
            }
        }
        if let seconds = environment["TETRIS_QUIT_AFTER"].flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                MainActor.assumeIsolated { controller.quit() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            MainActor.assumeIsolated {
                if let window = NSApplication.shared.windows.first(where: \.isVisible) {
                    print("TETRIS_WINDOW \(window.windowNumber)")
                    fflush(stdout)
                }
            }
        }
    }

    @MainActor
    private static func run(_ command: String, on controller: GameController) {
        let pages: [String: MenuPage] = [
            "main": .main, "play": .play, "leaderboards": .leaderboards, "achievements": .achievements,
            "stats": .stats, "settings": .settings,
        ]
        let argument = command.split(separator: ":").dropFirst().first.map(String.init) ?? command
        if let dimension = GameDimension(rawValue: command) {
            controller.choose(dimension)
        } else if command.hasPrefix("menu:"), let page = pages[argument] {
            controller.showMenu(page)
        } else if command.hasPrefix("play:"), let mode = GameMode(rawValue: argument) {
            controller.play(mode)
        } else if let page = pages[command] {
            controller.showMenu(page)
        } else if let mode = GameMode(rawValue: command) {
            controller.play(mode)
        } else if command == "pause" || command == "pause-settings" {
            if controller.screen != .playing && controller.screen != .countdown { controller.play(.marathon) }
            controller.pause()
            if command == "pause-settings" { controller.activate(PauseItem.settings) }
        }
    }

    private static func pitSize(_ text: String) -> PitSize? {
        let numbers = text.split(separator: "x").compactMap { Int($0) }
        guard numbers.count == 2 else { return nil }
        return PitSize(side: numbers[0], depth: numbers[1])
    }
}
#endif
