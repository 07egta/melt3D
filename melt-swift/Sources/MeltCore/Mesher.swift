// A sparse, multi-threaded dual-contouring mesher (port of apps/meltcad/src/export_mesh.rs).
//
// The space is cut into blocks of 8x8x8 cells. An octree over the blocks skips every block the
// distance proves empty; only blocks near the surface are sampled, in parallel. Each cell gets one
// vertex per connected patch of surface (manifold dual contouring), placed by a quadratic error fit,
// and every crossed grid edge becomes a quad of the four cells around it, so the mesh is closed.
import Foundation
import simd
import os

/// A signed distance: negative inside, a lower bound of the way to the surface.
public protocol MeshSDF {
    func distance(_ p: V3) -> Float
    /// Factor (0 < f <= 1) that makes a value safe for skipping a cell of this radius around `p`.
    /// Twisted fields are not true distances; without it surface cells are lost and the mesh opens.
    func pruningScale(_ p: V3, _ radius: Float) -> Float
}
public extension MeshSDF {
    func pruningScale(_ p: V3, _ radius: Float) -> Float { 1 }
}

public struct TriMesh: Sendable {
    public var positions: [SIMD3<Double>] = []
    public var triangles: [SIMD3<UInt32>] = []
    /// One per vertex, or none.
    public var colors: [V3] = []
    public init() {}
}
public struct MeshStats: Sendable {
    public var blocks = 0, cells = 0, sharp = 0
    /// Every crossed edge found its four cells (the mesh is closed).
    public var complete = false
    public init() {}
}

/// Cells along a block's side.
private let B = 8
/// Refuse finer models rather than eat the memory.
private let maxBlocks = 1_400_000
private let maxVerts = 16_000_000
private let maxAxisCells = 1_000_000.0
private let tooBig = "the model is too big for this precision; choose a coarser one"
private let tooFine = "too fine for this model: choose a coarser precision"
private let nothing = "there is nothing to export: the shapes are empty"

/// Run `body` for `0..<count` on up to `threads` workers that take turns grabbing `chunk` items,
/// each with its own scratch. Polls `cancelled` before every item so a drag can stop it quickly.
func meshParallel<S>(_ threads: Int, _ count: Int, _ chunk: Int, _ cancelled: @Sendable () -> Bool,
                     _ scratch: () -> S, _ body: (inout S, Int) -> Void) throws {
    if cancelled() { throw SceneFileError("cancelled") }
    if count <= 0 { return }
    let next = OSAllocatedUnfairLock(initialState: 0)
    let workers = max(1, min(threads, (count + chunk - 1) / chunk))
    // the workers are all joined before this returns, so nothing really escapes
    withoutActuallyEscaping(scratch) { scratch in
        withoutActuallyEscaping(body) { body in
            withoutActuallyEscaping(cancelled) { cancelled in
                let work: (Int) -> Void = { _ in
                    var state = scratch()
                    while true {
                        let start = next.withLock { n -> Int in let s = n; n += chunk; return s }
                        if start >= count { return }
                        for i in start..<min(start + chunk, count) {
                            if cancelled() { return }
                            body(&state, i)
                        }
                    }
                }
                if workers == 1 { work(0) } else { DispatchQueue.concurrentPerform(iterations: workers, execute: work) }
            }
        }
    }
    if cancelled() { throw SceneFileError("cancelled") }
}

// MARK: - the cell table

/// For each of the 256 corner sign patterns: how many separate patches of surface the cell holds and
/// which patch each of its 12 edges belongs to (255: not crossed). Corner c is at x = bit 0,
/// y = bit 1, z = bit 2. Edge e = axis * 4 + u + 2 * v.
private final class CellTable: @unchecked Sendable {
    let ncomp = UnsafeMutablePointer<UInt8>.allocate(capacity: 256)
    let edge = UnsafeMutablePointer<UInt8>.allocate(capacity: 256 * 12)

    static func corners(_ e: Int) -> (Int, Int) {
        let a = e / 4
        var o = [0, 0, 0]
        o[(a + 1) % 3] = (e % 4) & 1
        o[(a + 2) % 3] = (e % 4) >> 1
        let c0 = o[0] + 2 * o[1] + 4 * o[2]
        return (c0, c0 | (1 << a))
    }

    static let shared = CellTable()
    private init() {
        edge.initialize(repeating: 255, count: 256 * 12)
        ncomp.initialize(repeating: 0, count: 256)
        for mask in 0..<256 {
            func inside(_ c: Int) -> Bool { (mask >> c) & 1 == 1 }
            let crossed = (0..<12).map { e -> Bool in
                let (c0, c1) = Self.corners(e)
                return inside(c0) != inside(c1)
            }
            var parent = Array(0..<12)
            func find(_ start: Int) -> Int {
                var x = start
                while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
                return x
            }
            func join(_ a: Int, _ b: Int) { let x = find(a), y = find(b); parent[x] = y }
            for f in 0..<3 {
                for s in 0..<2 {
                    let edges = (0..<12).filter { $0 / 4 != f && (Self.corners($0).0 >> f) & 1 == s }
                    let cr = edges.filter { crossed[$0] }
                    if cr.count == 2 {
                        join(cr[0], cr[1])
                    } else if cr.count == 4 {
                        // ambiguous face: keep the inside corners apart
                        for c in 0..<8 where (c >> f) & 1 == s && inside(c) {
                            let own = edges.filter { Self.corners($0).0 == c || Self.corners($0).1 == c }
                            if own.count == 2 { join(own[0], own[1]) }
                        }
                    }
                }
            }
            var ids: [Int] = []
            for e in 0..<12 where crossed[e] {
                let r = find(e)
                var k = ids.firstIndex(of: r) ?? -1
                if k < 0 { ids.append(r); k = ids.count - 1 }
                edge[mask * 12 + e] = UInt8(k)
            }
            ncomp[mask] = UInt8(ids.count)
        }
    }
}

// MARK: - the vertex fit

private typealias D3 = SIMD3<Double>
@inline(__always) private func ddot(_ a: D3, _ b: D3) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }

/// Eigen decomposition of a symmetric 3x3 matrix (row-major) by Jacobi rotations; vectors as columns.
private func jacobi(_ a: UnsafeMutablePointer<Double>, _ v: UnsafeMutablePointer<Double>) {
    for i in 0..<9 { v[i] = i % 4 == 0 ? 1 : 0 }
    for _ in 0..<12 {
        if a[1] * a[1] + a[2] * a[2] + a[5] * a[5] < 1e-30 { break }
        for pair in 0..<3 {
            let p = pair == 2 ? 1 : 0, q = pair == 0 ? 1 : 2
            if abs(a[p * 3 + q]) < 1e-300 { continue }
            let theta = (a[q * 3 + q] - a[p * 3 + p]) / (2.0 * a[p * 3 + q])
            var t = (theta.sign == .minus ? -1.0 : 1.0) / (abs(theta) + (theta * theta + 1.0).squareRoot())
            if theta == 0 { t = 1 }
            let c = 1.0 / (t * t + 1.0).squareRoot(), s = t * c
            for r in 0..<3 {
                let akp = a[r * 3 + p], akq = a[r * 3 + q]
                a[r * 3 + p] = c * akp - s * akq
                a[r * 3 + q] = s * akp + c * akq
            }
            for k in 0..<3 {
                let op = a[p * 3 + k], oq = a[q * 3 + k]
                a[p * 3 + k] = c * op - s * oq
                a[q * 3 + k] = s * op + c * oq
            }
            for r in 0..<3 {
                let vkp = v[r * 3 + p], vkq = v[r * 3 + q]
                v[r * 3 + p] = c * vkp - s * vkq
                v[r * 3 + q] = s * vkp + c * vkq
            }
        }
    }
}

private func clamp3(_ p: D3, _ lo: D3, _ hi: D3) -> D3 {
    func f(_ x: Double, _ l: Double, _ h: Double) -> Double {
        let y = x.isFinite ? x : 0
        return y < l ? l : (y > h ? h : y)
    }
    return D3(f(p.x, lo.x, hi.x), f(p.y, lo.y, hi.y), f(p.z, lo.z, hi.z))
}

/// The point that best fits the planes through `points`, pulled to their mean where the planes do not
/// decide it and kept inside `lo...hi`. `sharp`: two or more independent directions decided it.
private func qef(_ points: UnsafeMutablePointer<D3>, _ normals: UnsafeMutablePointer<D3>, _ n: Int,
                 _ lo: D3, _ hi: D3, _ work: UnsafeMutablePointer<Double>) -> (D3, Bool) {
    if n == 0 { return ((lo + hi) * 0.5, false) }
    var c = D3()
    for i in 0..<n { c += points[i] }
    c /= Double(n)
    let ata = work, vec = work + 9
    ata.update(repeating: 0, count: 9)
    var atb = D3()
    var used = 0
    for i in 0..<n {
        let nm = normals[i]
        if ddot(nm, nm) < 0.25 { continue }
        used += 1
        let b = ddot(nm, points[i] - c)
        for r in 0..<3 {
            for k in 0..<3 { ata[r * 3 + k] += nm[r] * nm[k] }
            atb[r] += nm[r] * b
        }
    }
    if used == 0 { return (clamp3(c, lo, hi), false) }
    jacobi(ata, vec)
    let vmax = Swift.max(0, Swift.max(ata[0], Swift.max(ata[4], ata[8])))
    let cutoff = 0.05 * vmax
    var y = D3()
    var rank = 0
    for i in 0..<3 {
        let val = ata[i * 4]
        if val > cutoff && val > 1e-12 {
            rank += 1
            let col = D3(vec[i], vec[3 + i], vec[6 + i])
            let w = ddot(col, atb) / val
            y += col * w
        }
    }
    return (clamp3(c + y, lo, hi), rank >= 2)
}

// MARK: - the grid and the blocks

private struct Grid {
    var origin: D3, h: Double
    /// Cells per axis.
    var n: SIMD3<Int>
    @inline(__always) func pos(_ g: SIMD3<Int>) -> D3 {
        D3(origin.x + Double(g.x) * h, origin.y + Double(g.y) * h, origin.z + Double(g.z) * h)
    }
    @inline(__always) func pos32(_ g: SIMD3<Int>) -> V3 {
        let p = pos(g)
        return V3(Float(p.x), Float(p.y), Float(p.z))
    }
    @inline(__always) func onBorder(_ g: SIMD3<Int>) -> Bool {
        g.x <= 0 || g.y <= 0 || g.z <= 0 || g.x >= n.x || g.y >= n.y || g.z >= n.z
    }
}

@inline(__always) private func clean(_ d: Float, _ h: Double) -> Float { d.isFinite ? d : Float(h) }

/// Is the centre farther from the surface than the node is wide? Then it holds none.
@inline(__always) private func near(_ d: Float, _ sideCells: Double, _ h: Double) -> Bool {
    let r = sideCells * h * 0.8660254
    return abs(Double(d)) <= 1.1 * r + 0.5 * h
}

private func keyOf(_ b: SIMD3<Int>) -> UInt64 { UInt64(b.z) << 42 | UInt64(b.y) << 21 | UInt64(b.x) }

/// What one block found.
private struct BlockOut {
    var key: UInt64 = 0
    /// Which cells hold surface (bit lc = (k * 8 + j) * 8 + i).
    var occ = SIMD8<UInt64>()
    /// Per active cell in lc order: corner sign pattern and the index of its first vertex.
    var mask: [UInt8] = []
    var first: [UInt32] = []
    var verts: [V3] = []
    var sharp = 0
    /// Crossed edges this block owns: lc | axis << 9 | (corner below the edge is inside) << 11.
    var edges: [UInt16] = []
    var vbase: UInt32 = 0
}

/// What a thread needs while it works on blocks: no allocation per cell.
private final class Scratch {
    let vals = UnsafeMutablePointer<Float>.allocate(capacity: 729)
    let hermP = UnsafeMutablePointer<V3>.allocate(capacity: 3 * 729)
    let hermN = UnsafeMutablePointer<V3>.allocate(capacity: 3 * 729)
    let hstate = UnsafeMutablePointer<UInt8>.allocate(capacity: 3 * 729)
    let masks = UnsafeMutablePointer<UInt8>.allocate(capacity: 512)
    let pts = UnsafeMutablePointer<D3>.allocate(capacity: 48)
    let nrm = UnsafeMutablePointer<D3>.allocate(capacity: 48)
    let work = UnsafeMutablePointer<Double>.allocate(capacity: 18)
    let outMask = UnsafeMutablePointer<UInt8>.allocate(capacity: 512)
    let outFirst = UnsafeMutablePointer<UInt32>.allocate(capacity: 512)
    let outVerts = UnsafeMutablePointer<V3>.allocate(capacity: 2048)
    let outEdges = UnsafeMutablePointer<UInt16>.allocate(capacity: 1536)
    deinit {
        vals.deallocate(); hermP.deallocate(); hermN.deallocate(); hstate.deallocate()
        masks.deallocate(); pts.deallocate(); nrm.deallocate(); work.deallocate()
        outMask.deallocate(); outFirst.deallocate(); outVerts.deallocate(); outEdges.deallocate()
    }
}

/// Sample one block and place the vertices of its cells.
private func processBlock<S: MeshSDF>(_ sdf: S, _ grid: Grid, _ b: SIMD3<Int>, _ sc: Scratch, _ tab: CellTable) -> BlockOut {
    let h = grid.h
    let c0 = b &* B
    let vals = sc.vals, hstate = sc.hstate, masks = sc.masks
    vals.update(repeating: Float.nan, count: 729)
    hstate.update(repeating: 0, count: 3 * 729)
    masks.update(repeating: 0, count: 512)

    // the value at a local lattice point, measured once
    @inline(__always) func corner(_ i: Int, _ j: Int, _ k: Int) -> Float {
        let idx = (k * 9 + j) * 9 + i
        let cur = vals[idx]
        if !cur.isNaN { return cur }
        let g = c0 &+ SIMD3(i, j, k)
        let v = grid.onBorder(g) ? Float(h) : clean(sdf.distance(grid.pos32(g)), h)
        vals[idx] = v
        return v
    }

    // which 2x2x2-cell nodes are near the surface (tested from the 4-cell nodes down)
    var near2: UInt64 = 0
    for o4 in 0..<8 {
        let ox = o4 & 1, oy = (o4 >> 1) & 1, oz = (o4 >> 2) & 1
        var d = corner(ox * 4 + 2, oy * 4 + 2, oz * 4 + 2)
        var at = c0 &+ SIMD3(ox * 4 + 2, oy * 4 + 2, oz * 4 + 2)
        d *= sdf.pruningScale(grid.pos32(at), Float(4.0 * h * 0.8660254))
        if !near(d, 4, h) { continue }
        for o2 in 0..<8 {
            let ni = ox * 2 + (o2 & 1), nj = oy * 2 + ((o2 >> 1) & 1), nk = oz * 2 + ((o2 >> 2) & 1)
            var e = corner(ni * 2 + 1, nj * 2 + 1, nk * 2 + 1)
            at = c0 &+ SIMD3(ni * 2 + 1, nj * 2 + 1, nk * 2 + 1)
            e *= sdf.pruningScale(grid.pos32(at), Float(2.0 * h * 0.8660254))
            if near(e, 2, h) { near2 |= 1 << UInt64((nk * 4 + nj) * 4 + ni) }
        }
    }
    // sample all corners of the near nodes and find the cells the surface crosses
    var rest = near2
    while rest != 0 {
        let nidx = rest.trailingZeroBitCount
        rest &= rest &- 1
        let ni = nidx % 4, nj = (nidx / 4) % 4, nk = nidx / 16
        for dk in 0..<3 {
            for dj in 0..<3 {
                for di in 0..<3 { _ = corner(ni * 2 + di, nj * 2 + dj, nk * 2 + dk) }
            }
        }
        for cidx in 0..<8 {
            let ci = ni * 2 + (cidx & 1), cj = nj * 2 + ((cidx >> 1) & 1), ck = nk * 2 + ((cidx >> 2) & 1)
            if c0.x + ci >= grid.n.x || c0.y + cj >= grid.n.y || c0.z + ck >= grid.n.z { continue }
            var mask: UInt8 = 0
            for c in 0..<8 where vals[((ck + (c >> 2)) * 9 + cj + ((c >> 1) & 1)) * 9 + ci + (c & 1)] < 0 {
                mask |= 1 << UInt8(c)
            }
            if mask != 0 && mask != 255 { masks[(ck * 8 + cj) * 8 + ci] = mask }
        }
    }

    var out = BlockOut()
    out.key = keyOf(b)
    var nCells = 0, nVerts = 0, nEdges = 0
    let e = Swift.max(0.03 * h, 1e-4)
    for lc in 0..<512 {
        let mask = Int(masks[lc])
        if mask == 0 { continue }
        let ci = lc % 8, cj = (lc / 8) % 8, ck = lc / 64
        out.occ[lc / 64] |= 1 << UInt64(lc % 64)
        sc.outMask[nCells] = UInt8(mask)
        sc.outFirst[nCells] = UInt32(nVerts)
        nCells += 1
        let ncomp = Int(tab.ncomp[mask])
        let cellLo = grid.pos(c0 &+ SIMD3(ci, cj, ck))
        let cellHi = cellLo + D3(repeating: h)
        var cnt = SIMD4<Int>()
        for ed in 0..<12 {
            let comp = Int(tab.edge[mask * 12 + ed])
            if comp == 255 { continue }
            let a = ed / 4
            // the edge's start corner, from its two cross-axis bits
            let u = (ed % 4) & 1, v = (ed % 4) >> 1
            let si = ci + (a == 0 ? 0 : (a == 1 ? v : u))
            let sj = cj + (a == 1 ? 0 : (a == 0 ? u : v))
            let sk = ck + (a == 2 ? 0 : (a == 0 ? v : u))
            let hidx = a * 729 + (sk * 9 + sj) * 9 + si
            if hstate[hidx] == 0 {
                let fa = Double(vals[(sk * 9 + sj) * 9 + si])
                let ei = si + (a == 0 ? 1 : 0), ej = sj + (a == 1 ? 1 : 0), ek = sk + (a == 2 ? 1 : 0)
                let fb = Double(vals[(ek * 9 + ej) * 9 + ei])
                let t = abs(fa - fb) < 1e-30 ? 0.5 : Swift.min(Swift.max(fa / (fa - fb), 0), 1)
                var p = grid.pos(c0 &+ SIMD3(si, sj, sk))
                p[a] += t * h
                // surface normal from four samples around the crossing (tetrahedron stencil)
                @inline(__always) func at(_ s: D3) -> Double {
                    let q = p + s * e
                    return Double(clean(sdf.distance(V3(Float(q.x), Float(q.y), Float(q.z))), h))
                }
                var g = D3()
                var fsum = 0.0
                for k in 0..<4 {
                    let s: D3 = k == 0 ? D3(1, -1, -1) : k == 1 ? D3(-1, -1, 1) : k == 2 ? D3(-1, 1, -1) : D3(1, 1, 1)
                    let f = at(s)
                    fsum += f
                    g += s * f
                }
                let gl2 = ddot(g, g)
                var rp = V3(Float(p.x), Float(p.y), Float(p.z)), rn = V3()
                if gl2 > 1e-20 {
                    let gl = gl2.squareRoot()
                    let n = D3(g.x / gl, g.y / gl, g.z / gl)
                    // one Newton step onto the surface: the stencil's mean is the value at the crossing
                    let gradientLen = gl / (4.0 * e)
                    let step = Swift.min(Swift.max(fsum * 0.25 / Swift.max(gradientLen, 0.2), -h), h)
                    let m = p - n * step
                    rp = V3(Float(m.x), Float(m.y), Float(m.z))
                    rn = V3(Float(n.x), Float(n.y), Float(n.z))
                }
                sc.hermP[hidx] = rp
                sc.hermN[hidx] = rn
                hstate[hidx] = 1
            }
            let rp = sc.hermP[hidx], rn = sc.hermN[hidx]
            let slot = comp * 12 + cnt[comp]
            sc.pts[slot] = D3(Double(rp.x), Double(rp.y), Double(rp.z))
            sc.nrm[slot] = D3(Double(rn.x), Double(rn.y), Double(rn.z))
            cnt[comp] += 1
        }
        for k in 0..<Swift.min(ncomp, 4) {
            let (p, sharp) = qef(sc.pts + k * 12, sc.nrm + k * 12, cnt[k], cellLo, cellHi, sc.work)
            sc.outVerts[nVerts] = V3(Float(p.x), Float(p.y), Float(p.z))
            nVerts += 1
            if sharp { out.sharp += 1 }
        }
        // the three edges that start at this cell's lowest corner belong to this block
        let v0 = vals[(ck * 9 + cj) * 9 + ci]
        for a in 0..<3 {
            let ei = ci + (a == 0 ? 1 : 0), ej = cj + (a == 1 ? 1 : 0), ek = ck + (a == 2 ? 1 : 0)
            let v1 = vals[(ek * 9 + ej) * 9 + ei]
            if (v0 < 0) != (v1 < 0) {
                sc.outEdges[nEdges] = UInt16(lc) | UInt16(a) << 9 | (v0 < 0 ? 1 << 11 : 0)
                nEdges += 1
            }
        }
    }
    out.mask = Array(UnsafeBufferPointer(start: sc.outMask, count: nCells))
    out.first = Array(UnsafeBufferPointer(start: sc.outFirst, count: nCells))
    out.verts = Array(UnsafeBufferPointer(start: sc.outVerts, count: nVerts))
    out.edges = Array(UnsafeBufferPointer(start: sc.outEdges, count: nEdges))
    return out
}

// MARK: - meshing

public enum Mesher {
    /// Mesh the zero level of `sdf` inside the box `lo...hi` with cells of size `cell`.
    public static func mesh<S: MeshSDF>(_ sdf: S, lo: SIMD3<Double>, hi: SIMD3<Double>, cell: Double, threads: Int,
                                        cancelled: @escaping @Sendable () -> Bool = { false }) throws -> (mesh: TriMesh, stats: MeshStats) {
        guard (0..<3).allSatisfy({ lo[$0].isFinite && hi[$0].isFinite }), cell.isFinite, cell > 0 else {
            throw SceneFileError("the model has no usable size")
        }
        let h = cell, pad = 2.0 * cell
        var n = SIMD3<Int>()
        for a in 0..<3 {
            let cells = (Swift.max(hi[a] - lo[a], 0) + 2.0 * pad) / h
            guard cells.isFinite, cells <= maxAxisCells else { throw SceneFileError(tooBig) }
            n[a] = Swift.max(Int(cells.rounded(.up)), 2)
        }
        let grid = Grid(origin: lo - D3(repeating: pad), h: h, n: n)
        let nb = SIMD3((n.x + B - 1) / B, (n.y + B - 1) / B, (n.z + B - 1) / B)
        let threads = Swift.min(Swift.max(threads, 1), 64)

        // 1. the octree over blocks: keep the ones that may hold surface
        let top = nb.max()
        var level = 0
        while (1 << level) < top { level += 1 }
        var frontier: [SIMD3<Int>] = [SIMD3()]
        var blocks: [SIMD3<Int>] = []
        for lvl in stride(from: level, through: 0, by: -1) {
            let sideBlocks = 1 << lvl
            let sideCells = Double(B * sideBlocks)
            let radius = Float(sideCells * h * 0.8660254)
            var keep = [Bool](repeating: false, count: frontier.count)
            try keep.withUnsafeMutableBufferPointer { keep in
                try frontier.withUnsafeBufferPointer { nodes in
                    try meshParallel(threads, nodes.count, 32, cancelled, {}) { _, i in
                        let c = nodes[i] &* (sideBlocks * B) &+ SIMD3(repeating: B * sideBlocks / 2)
                        let p = grid.pos32(c)
                        let d = clean(sdf.distance(p) * sdf.pruningScale(p, radius), h)
                        keep[i] = near(d, sideCells, h)
                    }
                }
            }
            var survivors: [SIMD3<Int>] = []
            for i in 0..<frontier.count where keep[i] { survivors.append(frontier[i]) }
            survivors.sort { ($0.z, $0.y, $0.x) < ($1.z, $1.y, $1.x) }
            if lvl == 0 {
                blocks = survivors
            } else {
                var next: [SIMD3<Int>] = []
                next.reserveCapacity(survivors.count * 8)
                for s in survivors {
                    for o in 0..<8 {
                        let c = s &* 2 &+ SIMD3(o & 1, (o >> 1) & 1, (o >> 2) & 1)
                        // a child wholly outside the grid has nothing to show
                        if c.x * (sideBlocks / 2) < nb.x && c.y * (sideBlocks / 2) < nb.y && c.z * (sideBlocks / 2) < nb.z {
                            next.append(c)
                        }
                    }
                }
                if next.count > maxBlocks * 8 { throw SceneFileError(tooBig) }
                frontier = next
                if frontier.isEmpty { break }
            }
        }
        if blocks.isEmpty { throw SceneFileError(nothing) }
        if blocks.count > maxBlocks || blocks.count * 20 > maxVerts { throw SceneFileError(tooFine) }

        // 2. sample and place the vertices, block by block (blocks are already in key order)
        let tab = CellTable.shared
        var outs = [BlockOut](repeating: BlockOut(), count: blocks.count)
        try outs.withUnsafeMutableBufferPointer { outs in
            try blocks.withUnsafeBufferPointer { blocks in
                try meshParallel(threads, blocks.count, 1, cancelled, { Scratch() }) { sc, i in
                    outs[i] = processBlock(sdf, grid, blocks[i], sc, tab)
                }
            }
        }
        var total = 0, cells = 0, sharp = 0
        for i in 0..<outs.count {
            outs[i].vbase = UInt32(truncatingIfNeeded: total)
            total += outs[i].verts.count
            cells += outs[i].first.count
            sharp += outs[i].sharp
        }
        if total > maxVerts { throw SceneFileError(tooFine) }
        var positions = [V3]()
        positions.reserveCapacity(total)
        for o in outs { positions.append(contentsOf: o.verts) }

        // 3. one quad for every crossed edge, from the four cells around it
        // Block lookup: a dense table when the grid is small, else binary search on the sorted keys.
        let volume = nb.x * nb.y * nb.z
        var dense = [Int32]()
        if volume <= 4_000_000 {
            dense = [Int32](repeating: -1, count: volume)
            for (i, b) in blocks.enumerated() { dense[(b.z * nb.y + b.y) * nb.x + b.x] = Int32(i) }
        }
        var tris = [[SIMD3<UInt32>]](repeating: [], count: outs.count)
        let missed = OSAllocatedUnfairLock(initialState: 0)
        try tris.withUnsafeMutableBufferPointer { tris in
            try outs.withUnsafeBufferPointer { outs in
                try dense.withUnsafeBufferPointer { dense in
                    try positions.withUnsafeBufferPointer { pos in
                        /// The vertex of the patch of `cell` that holds its edge `e`, or -1.
                        func vertex(_ cell: SIMD3<Int>, _ e: Int) -> Int {
                            if cell.x < 0 || cell.y < 0 || cell.z < 0 { return -1 }
                            let b = SIMD3(cell.x >> 3, cell.y >> 3, cell.z >> 3)
                            var slot = -1
                            if b.x < nb.x && b.y < nb.y && b.z < nb.z {
                                if !dense.isEmpty {
                                    slot = Int(dense[(b.z * nb.y + b.y) * nb.x + b.x])
                                } else {
                                    let key = keyOf(b)
                                    var l = 0, r = outs.count
                                    while l < r {
                                        let m = (l + r) / 2
                                        if outs[m].key < key { l = m + 1 } else { r = m }
                                    }
                                    if l < outs.count && outs[l].key == key { slot = l }
                                }
                            }
                            if slot < 0 { return -1 }
                            let o = outs.baseAddress! + slot
                            let lc = (cell.z & 7) * 64 + (cell.y & 7) * 8 + (cell.x & 7)
                            let w = lc / 64, bit = lc % 64
                            let word = o.pointee.occ[w]
                            if (word >> UInt64(bit)) & 1 == 0 { return -1 }
                            var rank = (word & ((1 << UInt64(bit)) &- 1)).nonzeroBitCount
                            for k in 0..<w { rank += o.pointee.occ[k].nonzeroBitCount }
                            let comp = tab.edge[Int(o.pointee.mask[rank]) * 12 + e]
                            if comp == 255 { return -1 }
                            return Int(o.pointee.vbase) + Int(o.pointee.first[rank]) + Int(comp)
                        }
                        try meshParallel(threads, outs.count, 8, cancelled, {}) { _, i in
                            let o = outs.baseAddress! + i
                            var out: [SIMD3<UInt32>] = []
                            out.reserveCapacity(o.pointee.edges.count * 2)
                            let key = o.pointee.key
                            let base = SIMD3(Int(key & 0x1F_FFFF), Int((key >> 21) & 0x1F_FFFF), Int((key >> 42) & 0x1F_FFFF)) &* B
                            var miss = 0
                            for code in o.pointee.edges {
                                let lc = Int(code & 511), axis = Int((code >> 9) & 3)
                                let p = base &+ SIMD3(lc % 8, (lc / 8) % 8, lc / 64)
                                let ab = (axis + 1) % 3, ac = (axis + 2) % 3
                                var q = SIMD4<Int>()
                                for k in 0..<4 {
                                    let db = (k == 1 || k == 2) ? 1 : 0, dc = k >= 2 ? 1 : 0
                                    var c = p
                                    c[ab] -= db
                                    c[ac] -= dc
                                    q[k] = vertex(c, axis * 4 + db + 2 * dc)
                                }
                                if q.min() < 0 { miss += 1; continue }
                                if (code >> 11) & 1 == 0 { let t = q[1]; q[1] = q[3]; q[3] = t }
                                let d02 = simd_length_squared(pos[q[0]] - pos[q[2]])
                                let d13 = simd_length_squared(pos[q[1]] - pos[q[3]])
                                let v = SIMD4<UInt32>(truncatingIfNeeded: q)
                                if d02 <= d13 {
                                    out.append(SIMD3(v.x, v.y, v.z))
                                    out.append(SIMD3(v.x, v.z, v.w))
                                } else {
                                    out.append(SIMD3(v.x, v.y, v.w))
                                    out.append(SIMD3(v.y, v.z, v.w))
                                }
                            }
                            if miss > 0 { let m = miss; missed.withLock { $0 += m } }
                            tris[i] = out
                        }
                    }
                }
            }
        }
        var mesh = TriMesh()
        mesh.triangles.reserveCapacity(tris.reduce(0) { $0 + $1.count })
        for t in tris { mesh.triangles.append(contentsOf: t) }
        if mesh.triangles.isEmpty { throw SceneFileError(nothing) }
        mesh.positions = positions.map { D3(Double($0.x), Double($0.y), Double($0.z)) }
        var stats = MeshStats()
        stats.blocks = blocks.count
        stats.cells = cells
        stats.sharp = sharp
        stats.complete = missed.withLock { $0 } == 0
        return (mesh, stats)
    }
}
