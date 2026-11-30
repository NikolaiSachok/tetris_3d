# Tetris 3D

A native macOS Tetris with a Metal renderer: shadow-mapped PBR candy-glass blocks, HDR bloom, ACES tone mapping,
a procedural starfield/nebula backdrop, particles, synthesized music and sound effects, five game modes in 2D and 3D,
achievements with 3D badges, stats and local leaderboards.

## Build & run

```sh
./scripts/build_app.sh      # builds build/Tetris3D.app (Apple silicon release)
open build/Tetris3D.app
swift test                  # rules, scoring, modes, meta-game
```

Requires an Apple silicon Mac with macOS 14+ and Xcode (Swift 6). Shaders are compiled at runtime, so the offline Metal toolchain is not needed.

## Versioning & release

- **Version** (`CFBundleShortVersionString`) lives in `VERSION` and follows semantic versioning; every fix or
  feature bumps it via `scripts/bump_version.sh` (rules in [AGENTS.md](AGENTS.md)).
- **Build number** (`CFBundleVersion`) is the git commit count, stamped automatically; commit before building
  a release so the build maps to an exact commit.
- The main menu shows both (`V1.0.0 · BUILD 3`).

```sh
./scripts/build_app.sh   # Apple silicon app, Developer ID signed when available
./scripts/make_dmg.sh    # build/Tetris3D-<version>-<build>.dmg, notarized and stapled
```

Notarization needs a one-time keychain profile:
`xcrun notarytool store-credentials tetris3d --apple-id <Apple ID> --team-id <Team ID>`.

## Game types

Marathon, Sprint, Ultra, Dig and Zen each come in two game types, picked with ← → on the mode select screen
(the choice is saved). Switching animates the board extruding into a box while the camera tips over to look down.

- **2D** — the classic 10×20 board.
- **3D** — a Blockout-style pit seen from straight above: polycubes fall in and you fill whole layers instead of
  lines. The pit is 5×5×12 by default; Settings sets **3D PIT SIZE** (3–7) and **3D PIT DEPTH** (6–18).
  Marathon is 50 layers with a level every 5, Sprint is 10 layers, and Dig starts with max(2, depth/3) garbage
  layers. There is no hold or soft drop, the next queue shows 3 pieces, landed cubes are tinted by layer and the
  pit wall highlights the falling piece's depth.

Leaderboards are kept per ruleset (mode + pit size); ↑ ↓ switches between 2D and 3D on the leaderboards page.
3D has its own achievements (New Dimension, Ground Floor, Double Decker, Triple Decker, Deep Dive, Bottomless,
Layer Cake).

## Controls

| Key | 2D | 3D |
| --- | --- | --- |
| ← → | Move | Move |
| ↑ ↓ | ↑ rotates, ↓ soft drops | Move away / towards |
| Space | Hard drop | Drop |
| X, Z | Rotate / rotate the other way (direction set in Settings) | — |
| Q, W, E | — | Tip forward (x), roll sideways (z), spin (y) |
| Shift | Hold | With Q / W / E: turn the other way |
| C | Hold | — |
| P / Esc | Pause | Pause |
| R | Restart | Restart |

## Layout

- `Sources/TetrisCore` — pure game rules (SRS, 7-bag, lock delay, scoring, T-spins, modes, autopilot);
  `Ruleset.swift` (game dimension, pit size, the `PlayableGame` protocol both games implement), and the 3D game in
  `Polycube.swift`, `WellGame.swift`, `WellAutoPilot.swift`
- `Sources/MetaGame` — profile, stats, leaderboards, achievements (persisted to `~/Library/Application Support/Tetris3D/profile.json`)
- `Sources/Tetris3D` — app: Metal renderer, scene/animation, SwiftUI HUD & menus, `Audio/` synth engine, `Badges/` 3D badge renderer;
  `Stage.swift` blends box, camera and light between 2D and 3D, `AnyGame.swift` wraps whichever game is playing
- `scripts/make_icon.swift` — builds `Resources/AppIcon.icns` from the square artwork in `Resources/IconArtwork.png`
