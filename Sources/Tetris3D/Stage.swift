import CoreGraphics
import simd
import TetrisCore

/// The playfield box, camera and light, blended between the 2D board and the 3D pit seen from above.
///
/// Switching dimension plays one continuous move: the board extrudes into a box, takes the pit's proportions and
/// the camera tips over it to look straight down. Everything shown is a function of `blend`, so going back plays exactly
/// the same move in reverse. Changing the pit size morphs the box. Game content is hidden until the stage settles.
struct Stage {
    /// Seconds for a full 2D ↔ 3D move.
    static let transitionDuration: Float = 0.5
    /// Half-width of the visible frame in HUD units, so the side columns fit.
    static let hudHalfWidth2D: Float = 14.4
    static let hudHalfWidth3D: Float = 16.6
    static let hudHalfHeight: Float = 12.9
    /// Screen centre in HUD units (the 2D camera aims slightly below the board centre).
    static let hudCentreY: Float = -0.6
    /// Half-extent of the pit's rim, in HUD units.
    static let rimHalfInHUD: Float = 8.2
    static let fovY: Float = 30 * .pi / 180
    static let floorY: Float = -10
    static let rimInset: Float = 0.22

    /// 0 = 2D board, 1 = 3D pit.
    private(set) var blend: Float = 0
    private(set) var dimension = GameDimension.two
    /// The pit being shown (and animated towards).
    private(set) var pit = PitSize.classic
    /// Animated pit proportions.
    private(set) var side: Float = Float(PitSize.classic.side)
    private(set) var depth: Float = Float(PitSize.classic.depth)

    init() {}

    /// Jumps straight to a stage without animating.
    init(dimension: GameDimension, pit: PitSize) {
        self.dimension = dimension
        self.pit = pit
        blend = dimension == .three ? 1 : 0
        side = Float(pit.side)
        depth = Float(pit.depth)
    }

    /// Starts animating towards a stage. Returns whether anything changes.
    @discardableResult
    mutating func retarget(_ dimension: GameDimension, pit: PitSize) -> Bool {
        let changed = dimension != self.dimension || (dimension == .three && pit != self.pit)
        self.dimension = dimension
        self.pit = pit
        if blend == 0 {
            // Not visible in 2D, so the pit can take its new size at once.
            side = Float(pit.side)
            depth = Float(pit.depth)
        }
        return changed
    }

    var isSettled: Bool {
        blend == (dimension == .three ? 1 : 0) && side == Float(pit.side) && depth == Float(pit.depth)
    }

    mutating func update(dt: Float) {
        let goal: Float = dimension == .three ? 1 : 0
        let step = dt / Stage.transitionDuration
        blend = goal > blend ? min(blend + step, goal) : max(blend - step, goal)
        side = Stage.approach(side, Float(pit.side), dt: dt)
        depth = Stage.approach(depth, Float(pit.depth), dt: dt)
    }

    /// Eased move that lands exactly on its target, in about as long as the 2D ↔ 3D move.
    private static func approach(_ value: Float, _ target: Float, dt: Float) -> Float {
        let next = value + (target - value) * (1 - exp(-dt * 12))
        return abs(target - next) < 0.002 ? target : next
    }

    // MARK: - Phases

    /// The board grows depth.
    var extrude: Float { smootherstep(0, 0.45, blend) }
    /// It takes the pit's width and height.
    var reshape: Float { smootherstep(0.15, 0.8, blend) }
    /// The camera tips over to look down.
    var tip: Float { smootherstep(0.3, 1, blend) }

    // MARK: - Box

    var halfWidth: Float { mix(5.1, side / 2, reshape) }
    var bottom: Float { mix(-10.2, Stage.floorY, reshape) }
    var top: Float { mix(10.9, Stage.floorY + depth, reshape) }
    var back: Float { mix(-0.8, -side / 2, extrude) }
    var front: Float { mix(0.63, side / 2, extrude) }

    /// Rim plane of the settled pit.
    var pitTop: Float { Stage.floorY + depth }

    /// World centre of a pit cell (3D).
    func position(of cell: Cell) -> SIMD3<Float> {
        position(x: Float(cell.x), y: Float(cell.y), z: Float(cell.z))
    }

    func position(x: Float, y: Float, z: Float) -> SIMD3<Float> {
        let offset = (side - 1) / 2
        return SIMD3(x - offset, Stage.floorY + 0.5 + y, z - offset)
    }

    /// Back, side and front walls plus the bottom of the box. Each faces inwards, so walls between the camera and
    /// the box are culled.
    func walls(band: SIMD3<Float> = .zero) -> [Surface] {
        let w = halfWidth, height = top - bottom, midY = (top + bottom) / 2
        // The flat board is only its back panel; the sides and bottom grow out of it as it extrudes.
        let deep = (front - back) * extrude
        let midZ = back + deep / 2
        // Cell borders: half-integers across an odd pit, integers across an even one; integers up the walls.
        let across: Float = mix(0.5, Int(side.rounded()) % 2 == 1 ? 0.5 : 0, reshape)
        let grid = SIMD4<Float>(across, mix(0.5, 0, reshape), across, 0)
        let params = SIMD4<Float>(0, Stage.floorY, mix(20, depth, reshape), 0)
        func wall(_ centre: SIMD3<Float>, u: SIMD3<Float>, v: SIMD3<Float>, width: Float, height: Float) -> Surface {
            let normal = cross(u, v)
            let model = float4x4(columns: (SIMD4(u * width, 0), SIMD4(v * height, 0), SIMD4(normal, 0), SIMD4(centre, 1)))
            return Surface(model: model, grid: grid, params: params, band: SIMD4(band, 0))
        }
        let backWall = wall([0, midY, back], u: [1, 0, 0], v: [0, 1, 0], width: 2 * w, height: height)
        guard deep > 0.01 else { return [backWall] }
        return [
            backWall,
            wall([-w, midY, midZ], u: [0, 0, -1], v: [0, 1, 0], width: deep, height: height),
            wall([w, midY, midZ], u: [0, 0, 1], v: [0, 1, 0], width: deep, height: height),
            wall([0, midY, back + deep], u: [-1, 0, 0], v: [0, 1, 0], width: 2 * w, height: height),
            wall([0, bottom, midZ], u: [1, 0, 0], v: [0, 0, -1], width: 2 * w, height: deep),
        ]
    }

    /// The grid floor the board stands on. Looking down into the pit it would fill the screen, so it fades out.
    var floor: Surface {
        Surface(model: matrix_identity_float4x4, grid: .zero, params: [1, 0, 1, 1 - smootherstep(0, 0.7, tip)])
    }

    /// The steel edges of the box. In 2D they are the board's side rails and bottom bar; in 3D the rim, the corner
    /// posts and the floor edges.
    func frame() -> [Instance] {
        let steel = SIMD3<Float>(0.05, 0.05, 0.06)
        let k: Float = 1 / 0.94
        let w = halfWidth
        let bar = mix(0.5, 0.36, reshape)
        let corner = w + mix(0.26, Stage.rimInset, reshape)
        let flatDepth: Float = 1.5
        let thick = mix(flatDepth, bar, extrude)
        let zMid: Float = -0.12 * (1 - extrude)
        let zFront = mix(zMid, front + Stage.rimInset, extrude), zBack = mix(zMid, back - Stage.rimInset, extrude)
        let postBottom = mix(-10.9, bottom - bar, reshape), postTop = mix(10.8, top + bar / 2, reshape)
        let tilt = simd_quatf(angle: -.pi / 2 * tip, axis: [1, 0, 0])
        let alongZ = simd_quatf(angle: .pi / 2, axis: [0, 1, 0]) * tilt

        var bars: [Instance] = []
        for side: Float in [-1, 1] {
            for z in [zFront, zBack] {
                bars.append(Instance(center: [side * corner, (postTop + postBottom) / 2, z],
                                     scale: [bar, postTop - postBottom, thick] * k, color: steel, style: .frameVertical))
            }
        }
        let floorBarY = mix(-10.28, bottom - bar / 2, reshape)
        let span = 2 * corner + bar
        for z in [zFront, zBack] {
            bars.append(Instance(center: [0, floorBarY, z], scale: [span, bar, thick] * k, rotation: tilt,
                                 color: steel, style: .frameHorizontal))
        }
        let sideSpan = max(zFront - zBack, flatDepth * (1 - extrude))
        for side: Float in [-1, 1] {
            bars.append(Instance(center: [side * corner, floorBarY, (zFront + zBack) / 2], scale: [sideSpan, bar, bar] * k,
                                 rotation: alongZ, color: steel, style: .frameHorizontal))
        }
        // The rim only exists once there is a top to look into.
        let rim = bar * tip
        if rim > 0.01 {
            let rimY = top + bar / 2
            for z in [zFront, zBack] {
                bars.append(Instance(center: [0, rimY, z], scale: [span, rim, rim] * k, rotation: tilt,
                                     color: steel, style: .frameHorizontal))
            }
            for side: Float in [-1, 1] {
                bars.append(Instance(center: [side * corner, rimY, (zFront + zBack) / 2],
                                     scale: [zFront - zBack - bar, rim, rim] * k, rotation: alongZ,
                                     color: steel, style: .frameHorizontal))
            }
        }
        return bars
    }

    // MARK: - Camera

    struct Camera {
        var eye: SIMD3<Float>
        var view: float4x4
        var projection: float4x4
        var viewProj: float4x4 { projection * view }
        var right: SIMD3<Float> { SIMD3(view.columns.0.x, view.columns.1.x, view.columns.2.x) }
        var up: SIMD3<Float> { SIMD3(view.columns.0.y, view.columns.1.y, view.columns.2.y) }
    }

    /// Camera distance that frames the HUD layout (in HUD units, which equal world units in 2D).
    private static func hudDistance(aspect: Float, halfWidth: Float) -> Float {
        let halfTan = tan(fovY / 2)
        return max(hudHalfHeight / halfTan, halfWidth / (halfTan * aspect))
    }

    /// World units per HUD unit on the 3D rim plane.
    var pitScale: Float { (side / 2 + Stage.rimInset + 0.36) / Stage.rimHalfInHUD }

    func camera(aspect: Float, shake: SIMD3<Float> = .zero) -> Camera {
        let flatDistance = Stage.hudDistance(aspect: aspect, halfWidth: Stage.hudHalfWidth2D)
        let pitDistance = Stage.hudDistance(aspect: aspect, halfWidth: Stage.hudHalfWidth3D) * pitScale
        let pitch = mix(atan2(0.17, 1), .pi / 2, tip)
        // Pull back a little mid-move so the box stays in frame while it turns.
        let distance = exp(mix(log(flatDistance), log(pitDistance), tip)) * (1 + 0.22 * sin(.pi * tip))
        let target = SIMD3<Float>.mix([0, Stage.hudCentreY, 0], [0, pitTop, 0], tip) + shake
        let direction = SIMD3<Float>(0, sin(pitch), cos(pitch))
        let up = SIMD3<Float>(0, cos(pitch), -sin(pitch))
        let eye = target + direction * distance
        return Camera(eye: eye, view: .lookAt(eye: eye, target: target, up: up),
                      projection: .perspective(fovY: Stage.fovY, aspect: aspect, near: 1, far: distance + 80))
    }

    // MARK: - Light

    private static let flatLight = normalize(SIMD3<Float>(-0.5, 0.72, 0.62))
    private static let pitLight = normalize(SIMD3<Float>(-0.55, 1, -0.4))

    /// Direction towards the key light. It swings over with the camera so the pit floor is lit from above.
    var lightDirection: SIMD3<Float> { normalize(SIMD3.mix(Stage.flatLight, Stage.pitLight, tip)) }

    /// Top faces turn to the light in the pit, so it is turned down a little to keep colours saturated. The pit light
    /// stays well off vertical: straight overhead, every top face would mirror it into the camera.
    var lightIntensity: Float { mix(3.2, 2.4, tip) }

    /// The frame's shadows fall across the pit from above, so only the board casts them in 2D.
    var frameCastsShadows: Bool { tip < 0.5 }

    var lightViewProj: float4x4 {
        let centre = SIMD3<Float>(0, mix(0, Stage.floorY + depth / 2, tip), 0)
        let up: SIMD3<Float> = tip < 0.5 ? [0, 1, 0] : [0, 0, -1]
        let view = float4x4.lookAt(eye: centre + lightDirection * 40, target: centre, up: up)
        return float4x4.orthographic(left: -17, right: 17, bottom: -17, top: 17, near: 15, far: 70) * view
    }

    // MARK: - HUD

    /// World point for a position in HUD units: on the 2D board plane, or on the 3D rim plane, which the top-down
    /// camera sees face on, so HUD units map to it by a plain scale. Mid-move it glides between the two with the camera.
    func world(hud point: SIMD2<Float>) -> SIMD3<Float> {
        let flat = SIMD3(point, 0)
        let pit = SIMD3(point.x * pitScale, pitTop, -(point.y - Stage.hudCentreY) * pitScale)
        return .mix(flat, pit, tip)
    }

    /// Where the side columns sit, in HUD units.
    var columnX: Float { mix(9.6, 12.6, tip) }

    /// World units per HUD unit, on the plane the HUD maps to.
    var hudScale: Float { mix(1, pitScale, tip) }
}

func smootherstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = max(0, min(1, (x - a) / (b - a)))
    return t * t * t * (t * (t * 6 - 15) + 10)
}

func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
