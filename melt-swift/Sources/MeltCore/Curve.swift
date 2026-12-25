// The curve: a smooth tube through the nodes of `Shape.path` (x, y, z, radius). Port of curve.rs.
// Nodes are resampled with a centripetal Catmull-Rom spline into at most `maxPoints` points; the
// tube is the union of round cones between neighbours, melted a little where it turns.
import Foundation
import simd

public enum Curve {
    public static let maxPoints = 96
    public static let groupSegments = 8
    static let maxSteps = 8
    static let coordLimit: Float = 1.0e4
    static let rMin: Float = 0.01
    static let rMax: Float = 2000

    /// (closed, smoothness, flat ends, thickness multiplier) from `Shape.params`.
    public static func settings(_ params: V4) -> (closed: Bool, smooth: Float, flat: Bool, thick: Float) {
        func ok(_ v: Float) -> Float { v.isFinite ? v : 0 }
        let thick: Float = params.w.isFinite && params.w > 0 ? clampf(params.w, 0.05, 20) : 1
        return (ok(params.x) > 0.5, clampf(ok(params.y), 0, 1), ok(params.z) > 0.5, thick)
    }

    /// The points measured for a path (thickness applied).
    public static func build(_ path: [V4], _ params: V4) -> [V4] { buildMax(path, params, maxPoints) }

    public static func buildMax(_ path: [V4], _ params: V4, _ cap: Int) -> [V4] {
        let (closed, smooth, _, thick) = settings(params)
        var pts = resample(path, smooth, closed, cap)
        if abs(thick - 1) > 1e-6 {
            for i in pts.indices { pts[i].w = clampf(pts[i].w * thick, rMin, rMax) }
        }
        return pts
    }

    /// Finite, clamped copies of the nodes (a hostile file never gets past here).
    static func clean(_ path: [V4]) -> [V4] {
        path.filter { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite }.map {
            V4(clampf($0.x, -coordLimit, coordLimit), clampf($0.y, -coordLimit, coordLimit),
               clampf($0.z, -coordLimit, coordLimit), clampf($0.w, rMin, rMax))
        }
    }

    static func lerp4(_ a: V4, _ b: V4, _ t: Float) -> V4 {
        V4(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.z + (b.z - a.z) * t, a.w + (b.w - a.w) * t)
    }

    /// Centripetal Catmull-Rom between `p1` and `p2` (Barry-Goldman form): no overshoot on uneven spans.
    static func catmull(_ p0: V4, _ p1: V4, _ p2: V4, _ p3: V4, _ t: Float) -> V4 {
        func gap(_ a: V4, _ b: V4) -> Float {
            let x = a.x - b.x, y = a.y - b.y, z = a.z - b.z
            return fmax2((x * x + y * y + z * z).squareRoot().squareRoot(), 1.0e-3)
        }
        let t0: Float = 0
        let t1 = t0 + gap(p0, p1)
        let t2 = t1 + gap(p1, p2)
        let t3 = t2 + gap(p2, p3)
        let tt = t1 + (t2 - t1) * t
        func mix(_ a: V4, _ b: V4, _ ta: Float, _ tb: Float) -> V4 { lerp4(a, b, (tt - ta) / (tb - ta)) }
        let a1 = mix(p0, p1, t0, t1)
        let a2 = mix(p1, p2, t1, t2)
        let a3 = mix(p2, p3, t2, t3)
        let b1 = mix(a1, a2, t0, t2)
        let b2 = mix(a2, a3, t1, t3)
        return mix(b1, b2, t1, t2)
    }

    /// Node `i`; open ends continue straight, a closed curve wraps around.
    static func node(_ nodes: [V4], _ i: Int, _ closed: Bool) -> V4 {
        let n = nodes.count
        func at(_ k: Int) -> V4 { nodes[min(max(k, 0), n - 1)] }
        if closed { return at(((i % n) + n) % n) }
        if i < 0 { return 2 * at(0) - at(1) }
        if i >= n { return 2 * at(n - 1) - at(n - 2) }
        return at(i)
    }

    /// The point at `t` (0..1) along segment `seg` of the nodes.
    public static func segmentPoint(_ nodes: [V4], _ seg: Int, _ t: Float, _ smooth: Float, _ closed: Bool) -> V4 {
        cleanSegmentPoint(clean(nodes), seg, t, smooth, closed)
    }

    static func cleanSegmentPoint(_ nodes: [V4], _ seg: Int, _ t: Float, _ smooth: Float, _ closed: Bool) -> V4 {
        let n = nodes.count
        if n == 0 { return V4(0, 0, 0, 1) }
        let closed = closed && n >= 2
        let t: Float = t.isFinite ? clampf(t, 0, 1) : 0
        let p1 = node(nodes, seg, closed), p2 = node(nodes, seg + 1, closed)
        let lin = lerp4(p1, p2, t)
        let k: Float = smooth.isFinite ? clampf(smooth, 0, 1) : 0
        if k <= 1e-4 || n < 2 { return lin }
        let cr = catmull(node(nodes, seg - 1, closed), p1, p2, node(nodes, seg + 2, closed), t)
        var out = lerp4(lin, cr, k)
        out.w = clampf(out.w, rMin, rMax)
        return out
    }

    /// At most `cap` points along the smooth curve; a loop ends on its first point again.
    public static func resample(_ path: [V4], _ smooth: Float, _ closed: Bool, _ cap: Int = maxPoints) -> [V4] {
        let cap = min(max(cap, 4), maxPoints)
        var nodes = clean(path)
        if nodes.isEmpty { return [] }
        if nodes.count == 1 { return [nodes[0], nodes[0]] }
        // too many nodes: keep an even spread, ends included
        let keep = cap - 1
        if nodes.count > keep {
            let n = nodes.count
            nodes = (0..<keep).compactMap { k in
                let i = (k * (n - 1) + (keep - 1) / 2) / (keep - 1)
                return i < n ? nodes[i] : nil
            }
        }
        let closed = closed && nodes.count >= 3
        let smooth: Float = smooth.isFinite ? clampf(smooth, 0, 1) : 0
        let n = nodes.count
        let segs = closed ? n : n - 1
        let steps = smooth <= 1e-4 ? 1 : min(max((cap - 1) / segs, 1), maxSteps)
        var out: [V4] = []
        out.reserveCapacity(segs * steps + 1)
        for seg in 0..<segs {
            for j in 0..<steps {
                out.append(cleanSegmentPoint(nodes, seg, Float(j) / Float(steps), smooth, closed))
            }
        }
        out.append(closed ? nodes[0] : nodes[n - 1])
        // a loop's ends must coincide exactly, not within a rounding step
        if closed { out[0] = nodes[0] }
        if out.count > cap { out.removeLast(out.count - cap) }
        return out
    }

    /// A segment of the shape's curve: a cubic Bezier once any node has explicit handles.
    public static func segmentShape(_ shape: Shape, _ seg: Int, _ t: Float) -> V4 {
        let n = shape.path.count
        let (closed, smooth, _, _) = settings(shape.params)
        if n < 2 || seg >= (closed && n >= 3 ? n : n - 1) { return V4(0, 0, 0, 1) }
        if !shape.curveHandles.contains(where: { $0.mode != .auto }) {
            return segmentPoint(shape.path, seg, t, smooth, closed)
        }
        let j = (seg + 1) % n
        let a = shape.path[seg], b = shape.path[j]
        func tangent(_ idx: Int) -> V3 {
            if smooth <= 1e-4 { return V3() }
            let prev = idx == 0 ? (closed ? n - 1 : 0) : idx - 1
            let next = idx + 1 == n ? (closed ? 0 : n - 1) : idx + 1
            let p = shape.path[prev], q = shape.path[next]
            return V3((q.x - p.x) * smooth / 6, (q.y - p.y) * smooth / 6, (q.z - p.z) * smooth / 6)
        }
        func handle(_ idx: Int, _ outgoing: Bool) -> V3 {
            let h = idx < shape.curveHandles.count ? shape.curveHandles[idx] : CurveHandles()
            if h.mode == .auto {
                let v = tangent(idx)
                return outgoing ? v : V3(-v.x, -v.y, -v.z)
            }
            return outgoing ? h.outgoing : h.incoming
        }
        let hout = handle(seg, true), hin = handle(j, false)
        let p1 = V3(a.x + hout.x, a.y + hout.y, a.z + hout.z)
        let p2 = V3(b.x + hin.x, b.y + hin.y, b.z + hin.z)
        let t = clampf(t, 0, 1)
        let u = 1 - t
        var out = V4()
        for k in 0..<3 {
            out[k] = u * u * u * a[k] + 3 * u * u * t * p1[k] + 3 * u * t * t * p2[k] + t * t * t * b[k]
        }
        out.w = clampf(a.w * u + b.w * t, rMin, rMax)
        return out
    }

    /// The shape's points; with handles, the segments that bend most get the most points.
    public static func buildShape(_ shape: Shape, _ cap: Int = maxPoints) -> [V4] {
        if !shape.curveHandles.contains(where: { $0.mode != .auto }) {
            return buildMax(shape.path, shape.params, cap)
        }
        let n = shape.path.count
        if n < 2 { return buildMax(shape.path, shape.params, cap) }
        let (closed, _, _, thick) = settings(shape.params)
        let segs = closed && n >= 3 ? n : n - 1
        let cap = min(max(cap, 4), maxPoints)
        if segs + 1 > cap { return buildMax(shape.path, shape.params, cap) }
        var divisions = [Int](repeating: 1, count: segs)
        for _ in 0..<max(cap - (segs + 1), 0) {
            var best: Int?
            var score: Float = 0
            for (seg, count) in divisions.enumerated() {
                if count >= 64 { continue }
                var worst: Float = 0
                for j in 0..<count {
                    let a = Float(j) / Float(count)
                    let b = Float(j + 1) / Float(count)
                    let pa = segmentShape(shape, seg, a)
                    let pb = segmentShape(shape, seg, b)
                    for fraction: Float in [0.25, 0.5, 0.75] {
                        let t = a + (b - a) * fraction
                        let actual = segmentShape(shape, seg, t)
                        let chord = lerp4(pa, pb, fraction)
                        let x = actual.x - chord.x, y = actual.y - chord.y, z = actual.z - chord.z
                        worst = fmax2(worst, (x * x + y * y + z * z).squareRoot())
                    }
                }
                if worst > score { score = worst; best = seg }
            }
            if score < 0.02 { break }
            guard let seg = best else { break }
            divisions[seg] += 1
        }
        var out: [V4] = []
        out.reserveCapacity(cap)
        for (seg, count) in divisions.enumerated() {
            for step in 0..<count { out.append(segmentShape(shape, seg, Float(step) / Float(count))) }
        }
        out.append(closed && n >= 3 ? shape.path[0] : shape.path[n - 1])
        for i in out.indices { out[i].w = clampf(out[i].w * thick, rMin, rMax) }
        return out
    }

    /// Half the box around the sampled curve, centred on the shape and at least 1 mm.
    public static func halfExtentShape(_ shape: Shape) -> V3 {
        var h = V3(1, 1, 1)
        // the rounded-square section reaches further out than the round one
        let factor: Float = shape.size.z.isFinite && shape.size.z >= 1.5 ? 1.5 : 1.25
        for p in buildShape(shape) {
            for i in 0..<3 { h[i] = fmax2(h[i], abs(p[i]) + p.w * factor) }
        }
        return h
    }

    /// One bounding sphere (centre, radius) for every `groupSegments` segments.
    public static func groupSpheresProfile(_ points: [V4], _ squircle: Bool) -> [V4] {
        let factor: Float = squircle ? 1.5 : 1.25
        let segs = max(points.count - 1, 0)
        return (0..<((segs + groupSegments - 1) / groupSegments)).map { g in
            let from = g * groupSegments
            let part = points[from...min(from + groupSegments, points.count - 1)]
            var lo = V3(repeating: .greatestFiniteMagnitude), hi = V3(repeating: -.greatestFiniteMagnitude)
            for p in part {
                for i in 0..<3 { lo[i] = fmin2(lo[i], p[i]); hi[i] = fmax2(hi[i], p[i]) }
            }
            let c = V3((lo.x + hi.x) * 0.5, (lo.y + hi.y) * 0.5, (lo.z + hi.z) * 0.5)
            var r: Float = 0
            for p in part { r = fmax2(r, len(V3(p.x, p.y, p.z) - c) + p.w * factor) }
            return V4(c.x, c.y, c.z, r * 1.0005 + 0.005)
        }
    }

    /// Distance to the round cone from `a` (radius `ra`) to `b` (radius `rb`).
    public static func roundCone(_ q: V3, _ a: V3, _ ra: Float, _ b: V3, _ rb: Float) -> Float {
        let ba = b - a
        let l2 = dot3(ba, ba)
        let rr = ra - rb
        let a2 = l2 - rr * rr
        let pa = q - a
        // a point, or one end swallows the other: just the bigger ball
        if l2 < 1.0e-4 || a2 < 1.0e-4 {
            return ra >= rb ? len(q - a) - ra : len(q - b) - rb
        }
        let il2 = 1 / l2
        let y = dot3(pa, ba)
        let z = y - l2
        let w = pa * l2 - ba * y
        let x2 = dot3(w, w)
        let y2 = y * y * l2
        let z2 = z * z * l2
        let k = signum(rr) * rr * rr * x2
        if signum(z) * a2 * z2 > k {
            return (x2 + z2).squareRoot() * il2 - rb
        } else if signum(y) * a2 * y2 < k {
            return (x2 + y2).squareRoot() * il2 - ra
        }
        return ((x2 * a2 * il2).squareRoot() + y * rr) * il2 - ra
    }

    /// A span with a circular, oval or rounded-square section.
    public static func sectionCone(_ q: V3, _ a: V3, _ ra: Float, _ b: V3, _ rb: Float, _ aspect: Float, _ squircle: Bool) -> Float {
        let aspect: Float = aspect.isFinite ? clampf(aspect, 0.45, 1) : 1
        if aspect >= 0.9999 && !squircle { return roundCone(q, a, ra, b, rb) }
        let delta = b - a
        if len(delta) < 1.0e-4 { return roundCone(q, a, ra, b, rb) }
        let tangent = norm(delta)
        // the frame's reference axis is blended near vertical: a hard switch would twist the section
        var w = clampf((abs(tangent.z) - 0.80) / 0.18, 0, 1)
        w = w * w * (3 - 2 * w)
        let side = norm(cross3(V3(0, w, 1 - w), tangent))
        let up = cross3(tangent, side)
        let v = q - a
        let x = dot3(v, side) / aspect
        let y = dot3(v, up)
        let transverse: Float
        if squircle {
            // powi(4) is (x^2)^2
            let x2 = x * x, y2 = y * y
            transverse = (x2 * x2 + y2 * y2).squareRoot().squareRoot()
        } else {
            transverse = hypotf(x, y)
        }
        let q2 = a + (tangent * dot3(v, tangent) + side * transverse)
        return roundCone(q2, a, ra, b, rb) * aspect
    }

    /// How much the spans either side of node `b` melt: nothing on a straight line.
    public static func jointBlend(_ a: V4, _ b: V4, _ c: V4) -> Float {
        let ab = V3(b.x, b.y, b.z) - V3(a.x, a.y, a.z)
        let bc = V3(c.x, c.y, c.z) - V3(b.x, b.y, b.z)
        let la = len(ab), lb = len(bc)
        if la < 1.0e-4 || lb < 1.0e-4 { return 0 }
        let turn = fmax2(1 - clampf(dot3(ab, bc) / (la * lb), -1, 1), 0).squareRoot()
        return fmin2(fmin2(fmin2(fmin2(a.w, b.w), c.w) * 0.5 * turn, la * 0.5), lb * 0.5)
    }

    public static func maxJointBlend(_ points: [V4], _ closed: Bool) -> Float {
        var maxK: Float = 0
        if points.count > 2 {
            for i in 1..<(points.count - 1) { maxK = fmax2(maxK, jointBlend(points[i - 1], points[i], points[i + 1])) }
        }
        return fmax2(maxK, points.withUnsafeBufferPointer { closedJointBlend($0, closed) })
    }

    /// The reach where a closed curve's last and first spans meet.
    static func closedJointBlend(_ points: UnsafeBufferPointer<V4>, _ closed: Bool) -> Float {
        closed && points.count >= 4 ? jointBlend(points[points.count - 2], points[0], points[1]) : 0
    }

    /// `jointBlend` at every inner node, worked out once: it only depends on the points.
    static func jointBlends(_ points: [V4]) -> [Float] {
        points.indices.map { i in
            i > 0 && i + 1 < points.count ? jointBlend(points[i - 1], points[i], points[i + 1]) : 0
        }
    }

    /// Polynomial soft minimum of two adjoining spans.
    static func jointMin(_ a: Float, _ b: Float, _ k: Float) -> Float {
        if k <= 1.0e-6 { return fmin2(a, b) }
        let h = clampf(0.5 + 0.5 * (b - a) / k, 0, 1)
        return b + (a - b) * h - k * h * (1 - h)
    }

    @inline(__always)
    static func cone(_ points: UnsafeBufferPointer<V4>, _ i: Int, _ q: V3, _ aspect: Float, _ squircle: Bool) -> Float {
        let a = points[i], b = points[i + 1]
        return sectionCone(q, V3(a.x, a.y, a.z), a.w, V3(b.x, b.y, b.z), b.w, aspect, squircle)
    }

    /// `smoothTubeSection`, never measuring runs of spans whose sphere is too far to matter.
    static func smoothTubeGrouped(_ points: UnsafeBufferPointer<V4>, _ groups: UnsafeBufferPointer<V4>, _ kmax: Float, _ q: V3, _ closed: Bool, _ aspect: Float, _ squircle: Bool,
                                   _ blends: UnsafeBufferPointer<Float>, _ closedK: Float) -> Float {
        let maxGroups = 16
        let nseg = max(points.count - 1, 0)
        // a rounded-square section is not bounded by the spheres' simple scaling
        if squircle || groups.count < 2 || groups.count > maxGroups || groups.count != (nseg + groupSegments - 1) / groupSegments || !kmax.isFinite {
            return smoothTubeSection(points, q, closed, aspect, squircle, blends, closedK)
        }
        let asp: Float = aspect.isFinite ? clampf(aspect, 0.45, 1) : 1
        let plain = asp >= 0.9999
        var lb = SIMD16<Float>(repeating: 0)
        var ub = Float.greatestFiniteMagnitude
        var nearest = 0
        var best = Float.greatestFiniteMagnitude
        for g in 0..<groups.count {
            let s = groups[g]
            let dc = len(q - V3(s.x, s.y, s.z))
            // a lower bound of every span's distance in the run
            let l = dc > s.w ? (dc - s.w) * asp : dc - s.w
            lb[g] = l
            if plain { ub = fmin2(ub, dc + s.w) }
            if l < best { best = l; nearest = g }
        }
        // measure the nearest run first; its spans are used again below
        let nFrom = nearest * groupSegments
        let nTo = min(nFrom + groupSegments, nseg)
        var cache = SIMD8<Float>(repeating: 1.0e6)
        var known: Float = 1.0e6
        for i in nFrom..<nTo {
            let c = cone(points, i, q, aspect, squircle)
            cache[i - nFrom] = c
            known = fmin2(known, c)
        }
        if plain { known = fmin2(known, ub + 0.01) }
        var d: Float = 1.0e6
        var first: Float = 0, last: Float = 0
        var hasFirst = false
        var prev = -1  // the span `last` belongs to, -1 after a skipped run
        for g in 0..<groups.count {
            if g != nearest && lb[g] >= fmin2(d, known) + kmax {
                prev = -1
                continue
            }
            for i in (g * groupSegments)..<min((g + 1) * groupSegments, nseg) {
                let one = g == nearest ? cache[i - nFrom] : cone(points, i, q, aspect, squircle)
                d = fmin2(d, one)
                if prev >= 0 && prev + 1 == i {
                    d = fmin2(d, jointMin(last, one, blends[i]))
                }
                if i == 0 { first = one; hasFirst = true }
                prev = i
                last = one
            }
        }
        if closed && hasFirst && prev >= 0 && prev + 1 == nseg {
            d = fmin2(d, jointMin(last, first, closedK))
        }
        return d
    }

    /// Each adjacent pair is softened on its own, so a long chain never swells with its node count.
    static func smoothTubeSection(_ points: UnsafeBufferPointer<V4>, _ q: V3, _ closed: Bool, _ aspect: Float, _ squircle: Bool,
                                  _ blends: UnsafeBufferPointer<Float>, _ closedK: Float) -> Float {
        var d: Float = 1.0e6
        var first: Float = 0, prev: Float = 0
        let n = points.count - 1
        if n < 1 { return d }
        for i in 0..<n {
            let one = cone(points, i, q, aspect, squircle)
            d = fmin2(d, one)
            if i > 0 {
                d = fmin2(d, jointMin(prev, one, blends[i]))
            } else {
                first = one
            }
            prev = one
        }
        if closed {
            d = fmin2(d, jointMin(prev, first, closedK))
        }
        return d
    }

    /// Flat caps (positive beyond an end): 0 = fully round ends, 1 = cut through the end nodes.
    static func endCutAmount(_ points: UnsafeBufferPointer<V4>, _ q: V3, _ flatness: Float) -> Float {
        if points.count < 2 { return -1.0e6 }
        let first = points[0], second = points[1]
        let last = points[points.count - 1], before = points[points.count - 2]
        let t0 = norm(V3(second.x, second.y, second.z) - V3(first.x, first.y, first.z))
        let t1 = norm(V3(last.x, last.y, last.z) - V3(before.x, before.y, before.z))
        let round = 1 - clampf(flatness, 0, 1)
        let c0 = dot3(q - V3(first.x, first.y, first.z), t0 * -1) - round * first.w
        let c1 = dot3(q - V3(last.x, last.y, last.z), t1) - round * last.w
        return fmax2(c0, c1)
    }

    /// A solid distance turned into a wall just inside the surface.
    static func hollow(_ d: Float, _ wall: Float) -> Float { abs(d + wall * 0.5) - wall * 0.5 }

    /// Distance from `q` to the tube. It hollows itself, so flat ends are cut after the hollowing.
    static func distance(_ p: Prepared, _ q: V3) -> Float {
        let closed = settings(p.params).closed
        if p.path.count < 2 { return 1.0e6 }
        let flatness: Float = p.params.z.isFinite ? clampf(p.params.z, 0, 1) : 0
        let aspect: Float = p.size.y.isFinite ? clampf(p.size.y, 0.45, 1) : 1
        let squircle = p.size.z.isFinite && p.size.z >= 1.5
        var d = smoothTubeGrouped(p.path, p.curveGroups, p.curveKmax, q, closed, aspect, squircle, p.curveBlends, p.curveClosedBlend)
        let wall: Float = p.shell.isFinite ? fmax2(p.shell, 0) : 0
        if wall > 0 { d = hollow(d, wall) }
        if !closed && flatness > 0 { d = fmax2(d, endCutAmount(p.path, q, flatness)) }
        return d
    }
}
