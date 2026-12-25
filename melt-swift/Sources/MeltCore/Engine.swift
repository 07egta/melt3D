// The way to the Rust engine (engine/), which does the heavy sums when it has been built.
import Foundation
import simd
#if MELT_ENGINE
import CMeltEngine
#endif

public enum Engine {
    #if MELT_ENGINE
    public static let isBuilt = true
    #else
    public static let isBuilt = false
    #endif
    /// Off = everything in Swift, to compare the two. (`MELT_ENGINE=swift` when starting.)
    public nonisolated(unsafe) static var isOn = isBuilt && ProcessInfo.processInfo.environment["MELT_ENGINE"] != "swift"
}

#if MELT_ENGINE
/// A question that many threads may ask.
private final class Ask {
    let stop: @Sendable () -> Bool
    init(_ stop: @escaping @Sendable () -> Bool) { self.stop = stop }
}

/// A mesh that Rust made and still owns: copy out what is needed.
public final class EngineMesh: @unchecked Sendable {
    private let job: OpaquePointer
    let info: MeltInfo

    /// nil when there is nothing to show.
    init?(_ field: Field, zones: [MeltZone], options: MeltOptions, cancelled: @escaping @Sendable () -> Bool) throws {
        var options = options, status: Int32 = 0
        let ask = Ask(cancelled)
        let made = withExtendedLifetime(ask) {
            field.withEngineScene(zones) { scene in
                melt_mesh(scene, &options, { Unmanaged<Ask>.fromOpaque($0!).takeUnretainedValue().stop() }, Unmanaged.passUnretained(ask).toOpaque(), &status)
            }
        }
        if status == 1 { throw CancellationError() }
        if status == 3 { throw SceneFileError("the model is too big for this precision; choose a coarser one") }
        guard let made else { return nil }
        job = made
        info = melt_info(made)
    }
    deinit { melt_free(job) }

    public var vertexCount: Int { info.vertices }
    public var triangleCount: Int { info.triangles }
    public var low: V3 { V3(info.lo.0, info.lo.1, info.lo.2) }
    public var high: V3 { V3(info.hi.0, info.hi.1, info.hi.2) }

    /// Copies a picture: `vertexCount` times four `V4` (position + owner, normal + roughness,
    /// colour + metal, smooth normal + openness) and three indices per triangle.
    public func copy(vertices: UnsafeMutableRawPointer, indices: UnsafeMutablePointer<UInt32>) {
        melt_take_picture(job, vertices.assumingMemoryBound(to: MeltVertex.self), indices)
    }

    /// The plain mesh; `SIMD3` leaves a fourth place empty, which the engine fills with 0.
    func plain(colors: Bool) -> TriMesh {
        var m = TriMesh()
        let v = info.vertices, t = info.triangles
        m.positions = [SIMD3<Double>](unsafeUninitializedCapacity: v) { p, n in
            p.baseAddress!.withMemoryRebound(to: Double.self, capacity: v * 4) { melt_take_mesh(job, $0, nil, nil) }
            n = v
        }
        m.triangles = [SIMD3<UInt32>](unsafeUninitializedCapacity: t) { p, n in
            p.baseAddress!.withMemoryRebound(to: UInt32.self, capacity: t * 4) { melt_take_mesh(job, nil, $0, nil) }
            n = t
        }
        if colors {
            m.colors = [V3](unsafeUninitializedCapacity: v) { p, n in
                p.baseAddress!.withMemoryRebound(to: Float.self, capacity: v * 4) { melt_take_mesh(job, nil, nil, $0) }
                n = v
            }
        }
        return m
    }
}

extension Op {
    var engineCode: UInt32 {
        switch self { case .Add: 0; case .Subtract: 1; case .Intersect: 2; case .Paint: 3 }
    }
}

private extension Kind {
    /// The numbers `body` in engine/src/shapes.rs goes by.
    var engineCode: UInt32 {
        switch self {
        case .Sphere: 0
        case .Box: 1
        case .Cylinder: 2
        case .Torus: 3
        case .Cone: 4
        case .Extrude: 5
        case .Prism3: 6
        case .PrismN: 7
        case .Octa: 8
        case .Tetra: 9
        case .Pyramid: 10
        case .Capsule: 11
        case .Hemi: 12
        case .Tube: 13
        case .Wedge: 14
        case .Star: 15
        case .Revolve: 16
        case .Loft: 17
        case .Sweep: 18
        case .Curve: 19
        case .Mesh: 20
        }
    }
}

extension Prepared {
    func engineShape(owner: Int32, blend: Float, bound: Bound, numbers: inout [Float]) -> MeltShape {
        func three(_ v: V3) -> (Float, Float, Float) { (v.x, v.y, v.z) }
        func list(_ v: UnsafeBufferPointer<V2>) -> MeltList {
            defer { for p in v { numbers.append(p.x); numbers.append(p.y) } }
            return MeltList(first: UInt32(numbers.count), count: UInt32(v.count))
        }
        func list(_ v: UnsafeBufferPointer<V4>) -> MeltList {
            defer { for p in v { for k in 0..<4 { numbers.append(p[k]) } } }
            return MeltList(first: UInt32(numbers.count), count: UInt32(v.count))
        }
        var s = MeltShape()
        s.kind = kind.engineCode; s.op = op.engineCode; s.owner = owner; s.chamfer = chamfer ? 1 : 0
        s.inv = (inv.r0.x, inv.r0.y, inv.r0.z, inv.r1.x, inv.r1.y, inv.r1.z, inv.r2.x, inv.r2.y, inv.r2.z)
        s.pos = three(pos); s.inv_scale = three(invScale); s.min_scale = minScale
        s.size = three(size); s.round = round; s.params = (params.x, params.y, params.z, params.w)
        s.half = three(half); s.base_half = three(baseHalf); s.shell = shell
        s.orient = polyOrient; s.limit = polyLimit; s.blend = blend
        s.bound = (bound.c.x, bound.c.y, bound.c.z, bound.r)
        s.twist_axis = -1; s.ripple_mode = -1; s.face_axis = -1; s.grad_axis = -1
        if let t = twist {
            s.twist_axis = Int32(t.axisIndex)
            s.twist = (t.begin, t.end, t.lower, t.upper, t.reverse ? -t.degrees : t.degrees)
        }
        if let r = ripple {
            switch r.mode { case .Concentric: s.ripple_mode = 0; case .Linear: s.ripple_mode = 1; case .Random: s.ripple_mode = 2 }
            s.ripple_count = Float(r.count); s.ripple_detail = UInt32(clamping: Int(r.detail)); s.ripple_keep = r.preserveOutline ? 1 : 0
            s.ripple = (r.height, r.spacing, r.direction, r.edgeFade)
        }
        if let f = faceMelt { s.face_axis = Int32(f.axis); s.face = (f.sign, f.amount, f.reach) }
        let m = material
        s.color = three(m.color); s.color2 = three(m.color2); s.rough = m.roughness; s.metal = m.metallic
        if m.hasGradient {
            s.grad_axis = Int32(min(max(m.gradAxis, 0), 2)); s.grad_local = m.gradLocal ? 1 : 0; s.grad_flip = m.gradFlip ? 1 : 0
            s.grad = (m.gradFrom, m.gradTo, m.gradSoft, m.gradient, gradHalf)
        }
        s.outline = list(outline); s.outline2 = list(outline2); s.path = list(path); s.spheres = list(curveGroups)
        s.blends = MeltList(first: UInt32(numbers.count), count: UInt32(curveBlends.count))
        numbers.append(contentsOf: curveBlends)
        s.curve_kmax = curveKmax; s.curve_closed = curveClosedBlend
        return s
    }
}

extension Field {
    /// The engine's answers for the same points, to compare: distance, colour, roughness, metal, owner.
    public func engineSamples(_ points: [V3]) -> [[Float]] {
        var out = [Float](repeating: 0, count: points.count * 8)
        let flat = points.flatMap { [$0.x, $0.y, $0.z] }
        withEngineScene([]) { melt_sample($0, flat, points.count, &out) }
        return points.indices.map { Array(out[($0 * 8)..<($0 * 8 + 7)]) }
    }
}
#endif
