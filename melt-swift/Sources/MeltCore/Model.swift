// The scene: groups of shapes that are added to or carved out of each other with a soft blend.
// Port of apps/meltcad/src/model.rs (records, defaults). Loading and saving is in SceneFile.swift.
import Foundation

public enum Kind: String, CaseIterable, Sendable {
    case Sphere, Box, Cylinder, Torus, Cone, Extrude, Prism3, PrismN, Octa, Tetra, Pyramid, Capsule, Hemi, Tube, Wedge, Star
    case Revolve, Loft, Curve, Sweep
    /// An imported mesh (a baked distance volume). Kept in the file, not drawn by this port yet.
    case Mesh

    /// Everything a person can add by hand.
    public static let addable: [Kind] = allCases.filter { $0 != .Mesh }
    public var canRound: Bool { ![.Sphere, .Capsule, .Torus, .Curve, .Mesh].contains(self) }
    public var usesOutline: Bool { [.Extrude, .Revolve, .Loft, .Sweep].contains(self) }
    public var usesOutline2: Bool { self == .Loft }
    public var usesPath: Bool { self == .Curve || self == .Sweep }

    public var label: String {
        switch self {
        case .Extrude: return "Extrude"
        case .Prism3: return "Prism"
        case .PrismN: return "Polygon Prism"
        case .Octa: return "Octahedron"
        case .Tetra: return "Tetrahedron"
        case .Hemi: return "Hemisphere"
        case .Tube: return "Pipe"
        case .Star: return "Star Prism"
        default: return rawValue
        }
    }
    /// What the size numbers mean; empty = unused.
    public var sizeLabels: [String] {
        switch self {
        case .Sphere, .Octa, .Tetra, .Hemi: return ["Radius", "", ""]
        case .Box, .Wedge: return ["Width", "Depth", "Height"]
        case .Cylinder, .Cone: return ["Radius", "Height", ""]
        case .Torus: return ["Major radius", "Minor radius", ""]
        case .Extrude, .Loft: return ["Height", "", ""]
        case .Prism3, .PrismN, .Star: return ["Outer radius", "Height", ""]
        case .Pyramid: return ["Base radius", "Height", ""]
        case .Capsule: return ["Radius", "Length", ""]
        case .Tube: return ["Outer radius", "Wall", "Height"]
        case .Revolve, .Curve, .Sweep, .Mesh: return ["", "", ""]
        }
    }
    /// Labels of the four extra numbers (`Shape.params`); empty = unused.
    public var paramLabels: [String] {
        switch self {
        case .PrismN, .Pyramid: return ["Sides", "", "", ""]
        case .Star: return ["Points", "Inner ratio", "", ""]
        case .Revolve: return ["Angle", "", "", ""]
        case .Curve: return ["Closed", "Smoothness", "Flat ends", "Thickness"]
        default: return ["", "", "", ""]
        }
    }
    public var defaultSize: V3 {
        switch self {
        case .Sphere: return V3(20, 1, 1)
        case .Box, .Wedge: return V3(30, 30, 30)
        case .Cylinder: return V3(15, 40, 1)
        case .Torus: return V3(20, 7, 1)
        case .Cone: return V3(18, 40, 1)
        case .Extrude: return V3(20, 1, 1)
        case .Prism3: return V3(22, 40, 1)
        case .PrismN: return V3(20, 40, 1)
        case .Octa, .Tetra: return V3(25, 1, 1)
        case .Pyramid: return V3(22, 40, 1)
        case .Capsule: return V3(10, 30, 1)
        case .Hemi: return V3(22, 1, 1)
        case .Tube: return V3(18, 4, 40)
        case .Star: return V3(24, 14, 1)
        case .Loft: return V3(40, 1, 1)
        case .Revolve, .Curve, .Sweep, .Mesh: return V3(1, 1, 1)
        }
    }
    public var defaultParams: V4 {
        switch self {
        case .PrismN: return V4(6, 0, 0, 0)
        case .Pyramid: return V4(4, 0, 0, 0)
        case .Star: return V4(5, 0.45, 0, 0)
        case .Revolve: return V4(360, 0, 0, 0)
        case .Curve: return V4(0, 0.7, 0, 1)
        default: return V4(repeating: 0)
        }
    }
    public var defaultOutline: [V2] {
        switch self {
        case .Revolve: return [V2(0, -20), V2(16, -20), V2(20, -6), V2(12, 8), V2(9, 20), V2(0, 20)]
        case .Sweep: return [V2(-5, -5), V2(5, -5), V2(5, 5), V2(-5, 5)]
        default: return [V2(-15, -15), V2(15, -15), V2(15, 15), V2(-15, 15)]
        }
    }
    public var defaultOutline2: [V2] { self == .Loft ? [V2(-10, -8), V2(10, -8), V2(0, 12)] : [] }
    public var defaultPath: [V4] {
        switch self {
        case .Curve: return [V4(-30, 0, 0, 6), V4(0, 0, 22, 6), V4(30, 0, 0, 6)]
        case .Sweep: return [V4(-30, 0, 0, 1), V4(0, 0, 25, 1), V4(30, 0, 0, 1)]
        default: return []
        }
    }
}

/// Added to the group, carved out of it, only painted on it (colour, no shape), or keep the overlap.
public enum Op: String, CaseIterable, Sendable { case Add, Subtract, Paint, Intersect }

/// The curve a blend follows where two shapes meet.
public enum BlendMode: String, CaseIterable, Sendable { case Smooth, Round, Gooey }

/// What `Shape.round` makes of the edges: a fillet or a flat 45-degree bevel.
public enum Corner: String, CaseIterable, Sendable { case Round, Chamfer }

public struct Material: Equatable, Sendable {
    public var color = V3(0.92, 0.55, 0.42)
    public var roughness: Float = 0.45
    public var metallic: Float = 0
    public var glow: Float = 0
    public var glass: Float = 0
    public var iridescence: Float = 0
    public var coat: Float = 0
    public var translucency: Float = 0
    public var color2 = V3(0.36, 0.52, 0.98)
    public var gradient: Float = 0
    /// 0 = X, 1 = Y, 2 = Z.
    public var gradAxis = 2
    public var gradFlip = false
    public var gradLocal = false
    public var gradSoft: Float = 0.7
    public var gradFrom: Float = 0
    public var gradTo: Float = 1
    public init() {}
    public init(color: V3, roughness: Float = 0.45, metallic: Float = 0) {
        self.color = color; self.roughness = roughness; self.metallic = metallic
    }

    public var hasGradient: Bool { gradient > 0.001 }
    /// How much of `color2` shows at `t` (0 = start .. 1 = end of the shape along the gradient).
    public func gradientWeight(_ t: Float) -> Float {
        let span = fmax2(gradTo - gradFrom, 0.02)
        let u = maxmin((t - gradFrom) / span, 0, 1)
        let w = fmax2(gradSoft * 0.5, 0.001)
        let k = maxmin((u - (0.5 - w)) / (2 * w), 0, 1)
        return k * k * (3 - 2 * k) * gradient
    }
}

/// A melt that touches just one face of a shape. `face`: 0 = none, 1...6 = +x -x +y -y +z -z.
public struct FaceMelt: Equatable, Sendable {
    public var face = 0
    public var amount: Float = 0
    public var reach: Float = 0
    public init() {}
    public var isOff: Bool { face < 1 || face > 6 || !amount.isFinite || amount == 0 }
    /// (axis, +1/-1, amount, reach); nothing if the melt is off.
    public var parts: (axis: Int, sign: Float, amount: Float, reach: Float)? {
        if isOff || !reach.isFinite { return nil }
        let i = face - 1
        return (i / 2, i % 2 == 0 ? 1 : -1, clampf(amount, -60, 60), clampf(reach, 1, 200))
    }
}

/// Twist about one of the shape's own axes (`deform.rs`). The maths is in Modifiers.swift.
public struct Twist: Equatable, Sendable {
    /// 0 = X, 1 = Y, 2 = Z.
    public var axis = 2
    public var reverse = false
    public var degrees: Float = 90
    public var begin: Float = 0
    public var end: Float = 1
    public var lower: Float = 0
    public var upper: Float = 1
    public init() {}
}

public enum RippleMode: String, CaseIterable, Sendable { case Concentric, Linear, Random }

/// Waves on the surface (`ripple.rs`). The maths is in Modifiers.swift.
public struct Ripple: Equatable, Sendable {
    public var mode = RippleMode.Concentric
    public var height: Float = 2
    public var spacing: Float = 12
    public var count = 5
    public var direction: Float = 0
    public var edgeFade: Float = 0.35
    public var preserveOutline = false
    public var detail = 2
    public init() {}
}

public enum CurveNodeMode: String, Sendable { case auto, smooth, corner }
public struct CurveHandles: Equatable, Sendable {
    public var mode = CurveNodeMode.auto
    public var incoming = V3()
    public var outgoing = V3()
    public init() {}
}

/// Live copies (`pattern.rs`). The maths is in Pattern.swift.
public enum Pattern: Equatable, Sendable {
    public enum Source: Equatable, Sendable { case shape(UInt32), group(UInt32) }
    case mirror(axes: [Bool], centre: Bool)
    case rect(counts: [Int], spacing: V3)
    case circular(count: Int, angle: Float, axis: Int, centre: V3, rotate: Bool)
    /// `even`: spread from end to end; otherwise a copy every `step` mm.
    case path(source: UInt32, count: Int, even: Bool, step: Float, align: Bool)
    case geometry(source: Source, orient: Bool)
}

/// Where a linked copy stands: moved, turned (degrees) and scaled about the source's middle.
public struct Xform: Equatable, Sendable {
    public var pos = V3()
    public var rot = V3()
    public var scale: Float = 1
    public init() {}
}

public struct Shape: Equatable, Sendable, Identifiable {
    /// Only for the screen (selection, lists); never saved.
    public var id = UUID()
    public var name = ""
    public var kind = Kind.Sphere
    public var size = V3(1, 1, 1)
    /// Rounding of the edges in mm. It never makes a shape bigger.
    public var round: Float = 0
    public var pos = V3()
    /// Euler angles about X, Y, Z (degrees).
    public var rot = V3()
    public var scale = V3(1, 1, 1)
    public var op = Op.Add
    /// How far this shape melts into the rest of its group, in mm.
    public var blend: Float = 6
    public var material = Material()
    public var visible = true
    /// A sketch line: never part of the solid.
    public var guide = false
    public var outline: [V2] = []
    public var params = V4(repeating: 0)
    public var twist: Twist?
    public var ripple: Ripple?
    /// Nodes (x, y, z, radius) of a Curve or Sweep.
    public var path: [V4] = []
    public var curveHandles: [CurveHandles] = []
    public var outline2: [V2] = []
    /// Wall thickness in mm (0 = solid).
    public var shell: Float = 0
    public var corner = Corner.Round
    public var uid: UInt32 = 0
    public var faceMelt = FaceMelt()
    public var pattern: Pattern?
    /// The record as it was read, so fields this port does not know are written back unchanged.
    public var raw: [String: JSONValue] = [:]

    public init() {}
    public init(_ kind: Kind, pos: V3 = V3(), material: Material = Material()) {
        name = kind.label
        self.kind = kind
        self.pos = pos
        self.material = material
        size = kind.defaultSize
        outline = kind.defaultOutline
        outline2 = kind.defaultOutline2
        params = kind.defaultParams
        path = kind.defaultPath
    }
    /// Shown and part of the solid (a hidden shape or a sketch line is not).
    public var solid: Bool { visible && !guide }
}

public struct Group: Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var name = "Group"
    public var op = Op.Add
    /// How far the whole group melts into the groups before it, in mm.
    public var blend: Float = 0
    public var visible = true
    public var shapes: [Shape] = []
    /// 0 = top level, 1 = inside the nearest group above with depth 0.
    public var depth = 0
    public var uid: UInt32 = 0
    public var pattern: Pattern?
    /// A linked copy of the group with this `uid`.
    public var instanceOf: UInt32?
    public var xform = Xform()
    public var raw: [String: JSONValue] = [:]
    public init() {}
    public init(name: String, shapes: [Shape] = []) { self.name = name; self.shapes = shapes }

    /// Everything that is not a cut first (in list order), then the cuts.
    public var foldOrder: [Int] {
        shapes.indices.filter { shapes[$0].op != .Subtract } + shapes.indices.filter { shapes[$0].op == .Subtract }
    }
}

/// Everything about melting that belongs to the whole scene.
public struct Melt: Equatable, Sendable {
    public var mode = BlendMode.Smooth
    /// Multiplies every blend reach (1 = as set; 0 = sharp).
    public var amount: Float = 1
    /// How far the melted material sags down in drips (mm).
    public var drip: Float = 0
    /// How close together the drips are.
    public var ripple: Float = 1
    public init() {}
}

public struct Light: Equatable, Sendable {
    public var yaw: Float, pitch: Float, power: Float, color: V3
    public init(yaw: Float, pitch: Float, power: Float, color: V3) {
        self.yaw = yaw; self.pitch = pitch; self.power = power; self.color = color
    }
    /// The direction toward the light.
    public var dir: V3 {
        let (y, p) = (radians(yaw), radians(pitch))
        return V3(sinf(y) * cosf(p), -cosf(y) * cosf(p), sinf(p))
    }
}

public struct Environment: Equatable, Sendable {
    public var skyTop = V3(0.62, 0.66, 0.74)
    public var skyHorizon = V3(0.46, 0.46, 0.48)
    public var skyBottom = V3(0.22, 0.22, 0.23)
    public var backdrop = V3(0.27, 0.27, 0.285)
    public var exposure: Float = 1
    public var grid = true
    public var floor = true
    public var shadow: Float = 1
    public var ambient: Float = 1
    public var lights = [
        Light(yaw: 40, pitch: 46, power: 1.15, color: V3(1, 0.96, 0.9)),
        Light(yaw: -120, pitch: 24, power: 0.35, color: V3(0.7, 0.78, 0.95)),
    ]
    public init() {}
}

public struct Scene: Equatable, Sendable {
    public var groups: [Group] = []
    public var melt = Melt()
    public var env = Environment()
    public var raw: [String: JSONValue] = [:]
    public init() {}

    /// The scene a new window starts with.
    public static func starting() -> Scene {
        var s = Scene()
        s.groups = [Group(name: "Group 1", shapes: [Shape(.Sphere, pos: V3(0, 0, 20))])]
        return s
    }

    /// The group `g` sits in, if any.
    public func parent(of g: Int) -> Int? {
        guard groups.indices.contains(g), groups[g].depth > 0 else { return nil }
        return (0..<g).last { groups[$0].depth < groups[g].depth }
    }
    /// Its own melt amount, raised to the amount of the group around it when that is larger.
    public func groupMeltReach(_ g: Int) -> Float {
        func clean(_ v: Float) -> Float { v.isFinite ? fmax2(v, 0) : 0 }
        guard groups.indices.contains(g) else { return 0 }
        var reach = clean(groups[g].blend)
        var above = parent(of: g)
        while let p = above {
            reach = fmax2(reach, clean(groups[p].blend))
            above = parent(of: p)
        }
        return reach
    }
}
