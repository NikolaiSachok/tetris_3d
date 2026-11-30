/// An axis of the 3D pit: x to the right, y up out of the pit, z towards the player in the top-down view.
public enum Axis: Hashable, Sendable {
    case x, y, z
}

/// The 3D pieces: flat polyominoes plus the three genuinely three-dimensional tetracubes.
/// Mirror images of flat pieces are omitted, because in 3D a flip is just a rotation.
public enum Polycube: Int, CaseIterable, Sendable {
    case domino, line3, corner3, line4, square, ell, tee, skew, tripod, screwLeft, screwRight

    /// Cube offsets from the pivot cube the piece turns about, lying flat in the x–z plane where the shape allows.
    public var offsets: [Cell] {
        switch self {
        case .domino: [Cell(0, 0, 0), Cell(1, 0, 0)]
        case .line3: [Cell(-1, 0, 0), Cell(0, 0, 0), Cell(1, 0, 0)]
        case .corner3: [Cell(0, 0, 0), Cell(1, 0, 0), Cell(0, 0, -1)]
        case .line4: [Cell(-1, 0, 0), Cell(0, 0, 0), Cell(1, 0, 0), Cell(2, 0, 0)]
        case .square: [Cell(0, 0, 0), Cell(1, 0, 0), Cell(0, 0, -1), Cell(1, 0, -1)]
        case .ell: [Cell(-1, 0, 0), Cell(0, 0, 0), Cell(1, 0, 0), Cell(1, 0, -1)]
        case .tee: [Cell(-1, 0, 0), Cell(0, 0, 0), Cell(1, 0, 0), Cell(0, 0, -1)]
        case .skew: [Cell(-1, 0, 0), Cell(0, 0, 0), Cell(0, 0, -1), Cell(1, 0, -1)]
        case .tripod: [Cell(0, 0, 0), Cell(1, 0, 0), Cell(0, 0, -1), Cell(0, 1, 0)]
        case .screwLeft: [Cell(0, 0, 0), Cell(1, 0, 0), Cell(0, 0, -1), Cell(0, 1, -1)]
        case .screwRight: [Cell(0, 0, 0), Cell(1, 0, 0), Cell(0, 0, -1), Cell(1, 1, 0)]
        }
    }

    /// Widest extent across the floor plan, so pits too narrow for a piece never deal it.
    var span: Int {
        let cells = offsets
        let x = cells.map(\.x).max()! - cells.map(\.x).min()! + 1
        let z = cells.map(\.z).max()! - cells.map(\.z).min()! + 1
        return max(x, z)
    }

    /// The pieces a pit can hold.
    public static func set(for pit: PitSize) -> [Polycube] {
        allCases.filter { $0.span <= pit.side }
    }
}

/// A rotation of the pit lattice, stored as the images of the three unit axes. There are 24 of them.
public struct Orientation: Hashable, Sendable {
    public var x: Cell
    public var y: Cell
    public var z: Cell

    public static let identity = Orientation(x: Cell(1, 0, 0), y: Cell(0, 1, 0), z: Cell(0, 0, 1))

    public func apply(_ c: Cell) -> Cell {
        Cell(x.x * c.x + y.x * c.y + z.x * c.z,
             x.y * c.x + y.y * c.y + z.y * c.z,
             x.z * c.x + y.z * c.y + z.z * c.z)
    }

    /// This orientation followed by a quarter turn about a pit axis.
    /// Turns are as the player sees them from above: x tips the far side up, z lifts the right side, y spins
    /// clockwise. `reversed` turns the other way.
    public func rotated(about axis: Axis, reversed: Bool = false) -> Orientation {
        func turn(_ v: Cell) -> Cell {
            switch (axis, reversed) {
            case (.x, false): Cell(v.x, -v.z, v.y)
            case (.x, true): Cell(v.x, v.z, -v.y)
            case (.y, false): Cell(-v.z, v.y, v.x)
            case (.y, true): Cell(v.z, v.y, -v.x)
            case (.z, false): Cell(-v.y, v.x, v.z)
            case (.z, true): Cell(v.y, -v.x, v.z)
            }
        }
        return Orientation(x: turn(x), y: turn(y), z: turn(z))
    }

    /// All 24 orientations, identity first.
    public static let all: [Orientation] = {
        var found = [identity]
        var index = 0
        while index < found.count {
            for axis in [Axis.x, .y, .z] {
                let next = found[index].rotated(about: axis)
                if !found.contains(next) { found.append(next) }
            }
            index += 1
        }
        return found
    }()
}

/// The falling 3D piece.
public struct WellPiece: Sendable, Equatable {
    public var kind: Polycube
    public var orientation: Orientation
    /// Pit cell of the pivot cube.
    public var position: Cell

    public init(kind: Polycube, orientation: Orientation = .identity, position: Cell) {
        self.kind = kind
        self.orientation = orientation
        self.position = position
    }

    public var cells: [Cell] { kind.offsets.map { position + orientation.apply($0) } }

    /// Centred on the floor plan, with its top in the top layer.
    static func spawn(_ kind: Polycube, in pit: PitSize) -> WellPiece {
        let cells = kind.offsets
        func centre(_ values: [Int]) -> Int {
            let low = values.min()!, high = values.max()!
            return (pit.side - (high - low + 1)) / 2 - low
        }
        let top = cells.map(\.y).max()!
        return WellPiece(kind: kind, position: Cell(centre(cells.map(\.x)), pit.depth - 1 - top, centre(cells.map(\.z))))
    }
}

/// Deals every piece that fits the pit once per shuffled round, like the 7-bag.
struct PolycubeBag: Sendable {
    private let pieces: [Polycube]
    private var generator: SplitMix64
    private var bag: [Polycube] = []

    init(pieces: [Polycube], seed: UInt64) {
        self.pieces = pieces
        generator = SplitMix64(seed: seed)
    }

    mutating func next() -> Polycube {
        if bag.isEmpty { bag = pieces.shuffled(using: &generator) }
        return bag.removeLast()
    }
}
