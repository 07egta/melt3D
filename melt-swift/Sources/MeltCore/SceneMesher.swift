// The mesh of a whole scene (port of the meshing part of apps/meltcad/src/export_job.rs), and the
// per-vertex normals and colours of a mesh.
import Foundation
import simd
#if MELT_ENGINE
import CMeltEngine
#endif

/// A radius around the shape's position that surely holds all of it (before blending).
private func reach(of s: Shape) -> Double {
    let sz = SIMD3<Double>(Double(s.size.x), Double(s.size.y), Double(s.size.z))
    let local: Double
    switch s.kind {
    case .Sphere: local = sz.x
    case .Box: local = 0.5 * (sz.x * sz.x + sz.y * sz.y + sz.z * sz.z).squareRoot()
    case .Cylinder, .Cone: local = hypot(sz.x, sz.y * 0.5)
    case .Torus: local = sz.x + sz.y
    case .Extrude:
        let wide = s.outline.reduce(0.0) { Double.maximum($0, hypot(Double($1.x), Double($1.y))) }
        local = hypot(wide, sz.x * 0.5) + Double(s.params.x.isNaN ? 0 : clampf(s.params.x, 0, 40))
    default:
        let v = s.localHalf
        local = (Double(v.x) * Double(v.x) + Double(v.y) * Double(v.y) + Double(v.z) * Double(v.z)).squareRoot()
    }
    let scale = Double.maximum(0, Double.maximum(Double(s.scale.x), Double.maximum(Double(s.scale.y), Double(s.scale.z))))
    let extra = s.ripple.map { $0.preserveOutline ? 0 : Double($0.height) * scale } ?? 0
    let r = local * scale + extra
    return r.isFinite ? r : 0
}

/// Upper bound on a twist's turn per mm (deform.rs `max_radians_per_mm`).
private func twistRate(_ t: Twist, _ half: V3) -> Float {
    let h = fmax2(half[min(max(t.axis, 0), 2)], 0.01)
    let height = fmax2(2 * h * fmax2(t.end - t.begin, 0.02), 0.01)
    return 1.5 * abs(radians(t.degrees)) * abs(t.upper - t.lower) / height
}

private struct TwistInfluence {
    var center: V3
    /// Region holding the shape and its blend reach.
    var radius: Float
    /// Extra Lipschitz slope per mm.
    var rate: Float
}

/// The scene's distance as the mesher sees it. Values stay exact (Booleans, vertices); only pruning
/// is made cautious around twisted shapes, whose inverse-mapped distance is not 1-Lipschitz.
private struct ExportField: MeshSDF {
    let field: Field
    var twists: [TwistInfluence] = []
    var drip: Float
    /// Below 1 the mesher skips less: slower, but it also closes surfaces whose distance is only a guess.
    var caution: Float = 1

    init(_ field: Field, _ scene: Scene) {
        self.field = field
        drip = fmax2(scene.melt.drip, 0)
        let mult: Float = scene.melt.mode == .Smooth ? 1 : (scene.melt.mode == .Round ? 1.3 : 6)
        let amount = fmax2(scene.melt.amount, 0)
        for rg in scene.resolved() {
            let group = scene.groups[rg.gi]
            let insts = rg.insts.isEmpty ? [Inst.identity] : rg.insts
            for (si, sh) in scene.groups[rg.src].shapes.enumerated() where sh.visible {
                guard let t = sh.twist else { continue }
                let rate = twistRate(t, sh.baseLocalHalf)
                let own = si < rg.shapeInsts.count && !rg.shapeInsts[si].isEmpty ? rg.shapeInsts[si] : [Inst.identity]
                for inner in own {
                    for outer in insts {
                        let s = fmax2(outer.s * inner.s, 1e-6)
                        let minScale = fmax2(fmin2(sh.scale.x, fmin2(sh.scale.y, sh.scale.z)), 0.01) * s
                        let radius = Float(reach(of: sh)) * 1.1 * s + mult * amount * fmax2(sh.blend + group.blend, 0) + drip + 4
                        twists.append(TwistInfluence(center: outer.apply(inner.apply(sh.pos)), radius: radius, rate: rate / minScale))
                    }
                }
            }
        }
    }

    @inline(__always) func distance(_ p: V3) -> Float { field.distance(p) }

    func pruningScale(_ p: V3, _ cellRadius: Float) -> Float {
        var factor = caution
        for t in twists {
            let d = p - t.center
            let distance = hypotf(hypotf(d.x, d.y), d.z)
            // bound the slope over the whole octree node, not just its centre
            if distance <= t.radius + cellRadius {
                factor = fmin2(factor, caution / (1 + t.rate * (distance + cellRadius + drip)))
            }
        }
        return factor
    }
}

public enum SceneMesher {
    /// For a file, with colours: meshes again with more caution when the surface has gaps (a swept
    /// shape can have them). The last try looks at every cell.
    public static func closedMesh(_ scene: Scene, field: Field, cell: Double, threads: Int,
                                  cancelled: @escaping @Sendable () -> Bool = { false }) throws -> (mesh: TriMesh, stats: MeshStats) {
        var r: (mesh: TriMesh, stats: MeshStats)
        var cautions: [Float] = [0, 0.08, 0.3, 1]
        repeat {
            r = try mesh(scene, field: field, cell: cell, threads: threads, caution: cautions.removeLast(), colors: true, cancelled: cancelled)
            // the engine has looked already
            if !Engine.isOn { r.stats.complete = isClosed(r.mesh) }
        } while !r.stats.complete && !cautions.isEmpty
        if r.mesh.colors.isEmpty { r.mesh.colors = looks(r.mesh, field: field, threads: threads).samples.map(\.color) }
        return r
    }
    /// Every edge has a neighbour that runs along it the other way.
    public static func isClosed(_ mesh: TriMesh) -> Bool {
        var there = [UInt64](), back = [UInt64]()
        there.reserveCapacity(mesh.triangles.count * 3); back.reserveCapacity(mesh.triangles.count * 3)
        for t in mesh.triangles {
            for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] where a != b {
                there.append(UInt64(a) << 32 | UInt64(b)); back.append(UInt64(b) << 32 | UInt64(a))
            }
        }
        there.sort(); back.sort()
        return there == back
    }

    /// The mesh of the whole scene with cells of `cell` mm.
    public static func mesh(_ scene: Scene, field: Field, cell: Double, threads: Int, caution: Float = 1, colors: Bool = false,
                            cancelled: @escaping @Sendable () -> Bool = { false }) throws -> (mesh: TriMesh, stats: MeshStats) {
        #if MELT_ENGINE
        if Engine.isOn {
            guard let m = try engineMesh(scene, field: field, cell: cell, threads: threads, caution: caution, picture: false, colors: colors, reach: 0, cancelled: cancelled) else {
                throw SceneFileError("there is nothing to export: the shapes are empty")
            }
            var stats = MeshStats()
            stats.blocks = m.info.blocks; stats.cells = m.info.cells; stats.sharp = m.info.sharp; stats.complete = m.info.closed
            return (m.plain(colors: colors), stats)
        }
        #endif
        var (lo, hi) = try bounds(scene)
        var sdf = ExportField(field, scene)
        sdf.caution = caution
        for _ in 0..<4 {
            let size = hi - lo
            let extent = Swift.max(0, size.max())
            guard extent.isFinite, extent > 1e-9 else { throw SceneFileError("the shapes have no size") }
            let meshed = try Mesher.mesh(sdf, lo: lo, hi: hi, cell: cell, threads: threads, cancelled: cancelled)
            // the surface reaching past the box means the box was too tight: grow it and mesh again
            let slack = SIMD3<Double>(repeating: cell * 0.5)
            let low = lo - slack, high = hi + slack
            if !meshed.mesh.positions.contains(where: { any($0 .< low) || any($0 .> high) }) { return meshed }
            lo -= SIMD3(repeating: extent * 0.3)
            hi += SIMD3(repeating: extent * 0.3)
        }
        throw SceneFileError("the model is bigger than expected")
    }

    #if MELT_ENGINE
    /// The scene meshed by the Rust engine; nil when there is nothing to see.
    private static func engineMesh(_ scene: Scene, field: Field, cell: Double, threads: Int, caution: Float, picture: Bool, colors: Bool, reach: Float,
                                   cancelled: @escaping @Sendable () -> Bool) throws -> EngineMesh? {
        var (lo, hi) = try bounds(scene)
        let zones = ExportField(field, scene).twists.map { MeltZone(c: ($0.center.x, $0.center.y, $0.center.z), radius: $0.radius, rate: $0.rate) }
        for _ in 0..<4 {
            let extent = Swift.max(0, (hi - lo).max())
            guard extent.isFinite, extent > 1e-9 else { throw SceneFileError("the shapes have no size") }
            let o = MeltOptions(lo: (lo.x, lo.y, lo.z), hi: (hi.x, hi.y, hi.z), cell: cell, threads: UInt32(Swift.max(threads, 1)),
                                caution: caution, picture: picture, colors: colors, reach: reach)
            guard let m = try EngineMesh(field, zones: zones, options: o, cancelled: cancelled) else { return nil }
            // the surface reaching past the box means the box was too tight: grow it and mesh again
            let slack = Float(cell * 0.5)
            if (0..<3).allSatisfy({ m.low[$0] >= Float(lo[$0]) - slack && m.high[$0] <= Float(hi[$0]) + slack }) { return m }
            lo -= SIMD3(repeating: extent * 0.3)
            hi += SIMD3(repeating: extent * 0.3)
        }
        throw SceneFileError("the model is bigger than expected")
    }

    /// Everything a picture needs in one go: split vertices with normals, colours and openness.
    public static func picture(_ scene: Scene, field: Field, cell: Double, threads: Int, reach: Float,
                               cancelled: @escaping @Sendable () -> Bool = { false }) throws -> EngineMesh? {
        try engineMesh(scene, field: field, cell: cell, threads: threads, caution: 1, picture: true, colors: false, reach: reach, cancelled: cancelled)
    }
    #endif

    /// The box around everything that is added to the scene, with room for blending and drips.
    public static func bounds(_ scene: Scene) throws -> (lo: SIMD3<Double>, hi: SIMD3<Double>) {
        let m = scene.melt
        let factor: Double = m.mode == .Smooth ? 1 : (m.mode == .Round ? 3.5 : 6)
        let amount = m.amount.isFinite ? Double(fmax2(m.amount, 0)) : 1
        let drip = m.drip.isFinite ? Double(fmax2(m.drip, 0)) : 0
        var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
        func add(_ at: V3, _ r: Double) {
            for a in 0..<3 {
                let c = Double(at[a])
                lo[a] = Double.minimum(lo[a], c - r)
                hi[a] = Double.maximum(hi[a], c + r)
            }
        }
        for rg in scene.resolved() where scene.groups[rg.gi].op == .Add {
            let insts = rg.insts.isEmpty ? [Inst.identity] : rg.insts
            for (si, s) in scene.groups[rg.src].shapes.enumerated() where s.solid && s.op == .Add {
                let r = reach(of: s) * 1.05 + (Double(fmax2(s.blend, 0)) + Double(scene.groupMeltReach(rg.gi))) * amount * factor
                for inst in insts { add(inst.apply(s.pos), r * Double(inst.s)) }
                // A shape's own pattern may reach past the source (Rust leaves it out and can clip it).
                if si < rg.shapeInsts.count {
                    for own in rg.shapeInsts[si] {
                        for inst in insts { add(inst.apply(own.apply(s.pos)), r * Double(inst.s * own.s)) }
                    }
                }
            }
        }
        lo.z -= drip
        guard (0..<3).allSatisfy({ lo[$0].isFinite && hi[$0].isFinite }) else {
            throw SceneFileError("there is nothing to export: add a shape first")
        }
        return (lo, hi)
    }

    /// How open each vertex lies: 1 on a free surface, towards 0 deep in a crease. Measured by stepping
    /// off the surface along the normal and seeing how much of the way the field agrees with.
    public static func openness(_ mesh: TriMesh, normals: [V3], field: Field, reach: Float, threads: Int) -> [Float] {
        let count = min(mesh.positions.count, normals.count), chunk = 256
        var out = [Float](repeating: 1, count: count)
        out.withUnsafeMutableBufferPointer { out in
            try! meshParallel(Swift.max(threads, 1), (count + chunk - 1) / chunk, 1, { false }, {}) { _, c in
                for i in (c * chunk)..<Swift.min((c + 1) * chunk, count) {
                    let q = mesh.positions[i], p = V3(Float(q.x), Float(q.y), Float(q.z)), n = normals[i]
                    let a = field.distance(p + n * (reach * 0.35)) / (reach * 0.35), b = field.distance(p + n * reach) / reach
                    out[i] = clampf(0.45 * a + 0.55 * b, 0, 1)
                }
            }
        }
        return out
    }

    /// Per-vertex unit normals (outward, from the field) and colours.
    public static func looks(_ mesh: TriMesh, field: Field, threads: Int) -> (normals: [V3], samples: [Sample]) {
        let count = mesh.positions.count
        if count == 0 { return ([], []) }
        let chunk = 256
        let chunks = (count + chunk - 1) / chunk
        var samples: [Sample] = []
        var normals = [V3](repeating: V3(0, 0, 1), count: count)
        normals.withUnsafeMutableBufferPointer { normals in
            samples = [Sample](unsafeUninitializedCapacity: count) { out, filled in
                // never cancelled, so this cannot throw and every slot gets written
                try! meshParallel(Swift.max(threads, 1), chunks, 1, { false }, {}) { _, c in
                    let h: Float = 0.02
                    for i in (c * chunk)..<Swift.min((c + 1) * chunk, count) {
                        let q = mesh.positions[i]
                        let p = V3(Float(q.x), Float(q.y), Float(q.z))
                        let g = V3(field.distance(p + V3(h, 0, 0)) - field.distance(p - V3(h, 0, 0)),
                                   field.distance(p + V3(0, h, 0)) - field.distance(p - V3(0, h, 0)),
                                   field.distance(p + V3(0, 0, h)) - field.distance(p - V3(0, 0, h)))
                        normals[i] = norm(g)
                        (out.baseAddress! + i).initialize(to: field.sample(p))
                    }
                }
                filled = count
            }
        }
        return (normals, samples)
    }
}
