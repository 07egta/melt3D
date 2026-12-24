// The CAD features (Revolve, Loft, Sweep) in the shape's own space: cad.rs, plus `polygon` from
// sdf.rs and the vase's radial warp from organic_vase.rs.
import Foundation
import simd

/// Signed distance to a closed outline (negative inside).
public func polygon(_ v: [V2], _ p: V2) -> Float {
    v.withUnsafeBufferPointer { polygon($0, p) }
}

func polygon(_ v: UnsafeBufferPointer<V2>, _ p: V2) -> Float {
    let n = v.count
    if n < 3 { return 1e9 }
    let x0 = p.x - v[0].x, y0 = p.y - v[0].y
    var d = x0 * x0 + y0 * y0
    var sgn: Float = 1
    var j = n - 1
    for i in 0..<n {
        let vi = v[i], vj = v[j]
        let e = V2(vj.x - vi.x, vj.y - vi.y)
        let w = V2(p.x - vi.x, p.y - vi.y)
        let t = clampf((w.x * e.x + w.y * e.y) / fmax2(e.x * e.x + e.y * e.y, 1e-12), 0, 1)
        let bx = w.x - e.x * t, by = w.y - e.y * t
        d = fmin2(d, bx * bx + by * by)
        let c1 = p.y >= vi.y
        let c2 = p.y < vj.y
        let c3 = e.x * w.y > e.y * w.x
        if (c1 && c2 && c3) || (!c1 && !c2 && !c3) { sgn = -sgn }
        j = i
    }
    return sgn * d.squareRoot()
}

/// The vase's wave envelope: vanishes smoothly at the bottom, half strength at the lip.
public func angularEnvelope(_ z01: Float) -> Float {
    let t = clampf(z01, 0, 1)
    let u = clampf(t / 0.12, 0, 1)
    let eased = u * u * (3 - 2 * u)
    let s = sinf(rustPI * t)
    return eased * (0.5 + 0.5 * (s * s))
}

/// Radial remapping of a Revolve by angle: (warped radius, distance shortening).
public func radialWarp(_ r: Float, _ q: V3, _ count: Float, _ strength: Float, _ height: Float) -> (Float, Float) {
    let n: Float = count.isFinite ? clampf(count.rounded(), 0, 16) : 0
    let amp: Float = strength.isFinite ? clampf(strength, 0, 6) : 0
    if n < 1 || amp <= 0 { return (r, 1) }
    let h: Float = height.isFinite ? clampf(height, 1, 380) : 100
    let t = clampf(q.z / h + 0.5, 0, 1)
    let gateT = clampf(r / 5, 0, 1)
    let gate = gateT * gateT * (3 - 2 * gateT)
    let phase = n * atan2f(q.y, q.x) + rustTAU * 0.4 * t
    let warped = r - amp * angularEnvelope(t) * gate * sinf(phase)
    // a bound on the warp's gradient, so small waves are not stepped over
    let safety = 1 / (1 + amp * (n / 5 + 17 / h + 0.30))
    return (warped, safety)
}

public enum Cad {
    /// A loft's blended distance is too generous by the gradient of the profile change.
    public static func loftSafety(_ dBottom: Float, _ dTop: Float, _ h: Float) -> Float {
        1 / (1 + abs(dTop - dBottom) / fmax2(h, 1e-3))
    }

    /// Bends and twists of a sweep's frame make its distance overshoot.
    public static let sweepSafety: Float = 0.7

    static func distance(_ p: Prepared, _ q: V3) -> Float {
        switch p.kind {
        case .Revolve: return revolve(p, q)
        case .Loft: return loft(p, q)
        case .Sweep: return sweep(p, q)
        default: return len(q) - p.size.x
        }
    }

    /// Like `polygon`, but sides on the Z axis are no surface once the profile is turned.
    static func polygonOffAxis(_ v: UnsafeBufferPointer<V2>, _ pt: V2) -> Float {
        let n = v.count
        if n < 3 { return 1e9 }
        var d: Float = 1e18
        var sgn: Float = 1
        var j = n - 1
        for i in 0..<n {
            let vi = v[i], vj = v[j]
            let e = V2(vj.x - vi.x, vj.y - vi.y)
            let w = V2(pt.x - vi.x, pt.y - vi.y)
            if !(vi.x <= 1e-4 && vj.x <= 1e-4) {
                let t = clampf((w.x * e.x + w.y * e.y) / fmax2(e.x * e.x + e.y * e.y, 1e-12), 0, 1)
                let bx = w.x - e.x * t, by = w.y - e.y * t
                d = fmin2(d, bx * bx + by * by)
            }
            let c1 = pt.y >= vi.y
            let c2 = pt.y < vj.y
            let c3 = e.x * w.y > e.y * w.x
            if (c1 && c2 && c3) || (!c1 && !c2 && !c3) { sgn = -sgn }
            j = i
        }
        return sgn * d.squareRoot()
    }

    /// The wedge of angles 0..`deg` about the Z axis.
    static func wedge(_ x: Float, _ y: Float, _ deg: Float) -> Float {
        let a0 = rustRadians(deg)
        let s = sinf(a0), c = cosf(a0)
        @inline(__always) func ray(_ ex: Float, _ ey: Float) -> Float {
            let along = x * ex + y * ey
            return along > 0 ? abs(ex * y - ey * x) : hypotf(x, y)
        }
        let d = fmin2(ray(1, 0), ray(c, s))
        let a = y >= 0
        let b = c * y - s * x <= 0
        let inside = deg <= 180 ? a && b : a || b
        return inside ? -d : d
    }

    // Rounding a profile (revolve, sweep, extrude): shrink by `rr`, measure, grow by `rr` again.

    /// The corner `cur` moved inwards by `rr`.
    static func insetCorner(_ prev: V2, _ cur: V2, _ next: V2, _ orient: Float, _ rr: Float, _ axis: Bool) -> V2 {
        let (n1, n2, den) = cornerNormals(prev, cur, next, orient, axis)
        let k = rr / den
        return V2(cur.x + (n1.x + n2.x) * k, cur.y + (n1.y + n2.y) * k)
    }

    /// The inward normals of the two sides at a corner, and `1 + n1 . n2` (kept away from zero).
    static func cornerNormals(_ prev: V2, _ cur: V2, _ next: V2, _ orient: Float, _ axis: Bool) -> (V2, V2, Float) {
        let t1 = CornerCut.unit(V2(cur.x - prev.x, cur.y - prev.y))
        let t2 = CornerCut.unit(V2(next.x - cur.x, next.y - cur.y))
        var n1 = V2(-t1.y * orient, t1.x * orient)
        var n2 = V2(-t2.y * orient, t2.x * orient)
        if axis {
            let onA = prev.x <= 1e-4 && cur.x <= 1e-4
            let onB = cur.x <= 1e-4 && next.x <= 1e-4
            if onA && !onB {
                n1 = V2(-n2.x, n2.y)
            } else if !onA && onB {
                n2 = V2(-n1.x, n1.y)
            } else if onA && onB {
                n1 = V2(0, 0)
                n2 = V2(0, 0)
            }
        }
        return (n1, n2, fmax2(1 + n1.x * n2.x + n1.y * n2.y, 0.1))
    }

    /// (winding, largest safe `rr`) of a profile.
    public static func insetParams(_ v: [V2], _ axis: Bool) -> (Float, Float) {
        let n = v.count
        if n < 3 { return (1, 0) }
        var area: Float = 0
        for i in 0..<n {
            let a = v[i], b = v[(i + 1) % n]
            area += a.x * b.y - b.x * a.y
        }
        let orient: Float = area < 0 ? -1 : 1
        var limit: Float = 1e4
        for i in 0..<n {
            // the side a -> b, with the corners before a and after b
            let z = v[(i + n - 1) % n], a = v[i], b = v[(i + 1) % n], c = v[(i + 2) % n]
            let t = CornerCut.unit(V2(b.x - a.x, b.y - a.y))
            let l = hypotf(b.x - a.x, b.y - a.y)
            let (_, nb, db) = cornerNormals(a, b, c, orient, axis)
            let (na, _, da) = cornerNormals(z, a, b, orient, axis)
            // how fast the side changes length per unit of rr
            let shrink = (nb.x * t.x + nb.y * t.y) / db - (na.x * t.x + na.y * t.y) / da
            if shrink < -1e-6 { limit = fmin2(limit, l / -shrink) }
        }
        return (orient, limit * 0.98)
    }

    /// Distance to the profile shrunk by `rr`; sides are counted as in `polygonOffAxis`.
    static func polygonInset(_ v: UnsafeBufferPointer<V2>, _ pt: V2, _ rr: Float, _ orient: Float, _ axis: Bool) -> Float {
        let n = v.count
        if n < 3 { return 1e9 }
        @inline(__always) func shrunk(_ i: Int) -> V2 {
            insetCorner(v[(i + n - 1) % n], v[i % n], v[(i + 1) % n], orient, rr, axis)
        }
        var d: Float = 1e18
        var sgn: Float = 1
        var j = n - 1
        var vj = shrunk(j)
        for i in 0..<n {
            let vi = shrunk(i)
            let e = V2(vj.x - vi.x, vj.y - vi.y)
            let w = V2(pt.x - vi.x, pt.y - vi.y)
            if !(axis && v[i].x <= 1e-4 && v[j].x <= 1e-4) {
                let t = clampf((w.x * e.x + w.y * e.y) / fmax2(e.x * e.x + e.y * e.y, 1e-12), 0, 1)
                let bx = w.x - e.x * t, by = w.y - e.y * t
                d = fmin2(d, bx * bx + by * by)
            }
            let c1 = pt.y >= vi.y
            let c2 = pt.y < vj.y
            let c3 = e.x * w.y > e.y * w.x
            if (c1 && c2 && c3) || (!c1 && !c2 && !c3) { sgn = -sgn }
            j = i
            vj = vi
        }
        return sgn * d.squareRoot()
    }

    /// The rounding that really applies: kept inside what the profile can take.
    static func profileRound(_ p: Prepared, _ scale: Float) -> Float {
        fmin2(fmax2(p.round / fmax2(scale, 1e-3), 0), p.polyLimit)
    }

    static func revolve(_ p: Prepared, _ q: V3) -> Float {
        let rr = profileRound(p, 1)
        // a vase is the same profile with its radius changing with the angle
        let (r, safety) = radialWarp(hypotf(q.x, q.y), q, p.params.y, p.params.z, p.params.w)
        let pt = V2(r, q.z)
        var d: Float
        if p.chamfer && p.round > 0 {
            d = CornerCut.cutPolygon(polygonOffAxis(p.outline, pt), pt, p.outline, p.polyOrient, p.round, true)
        } else if rr > 0 {
            d = polygonInset(p.outline, pt, rr, p.polyOrient, true) - rr
        } else {
            d = polygonOffAxis(p.outline, pt)
        }
        d *= safety
        let a: Float = p.params.x.isFinite ? clampf(p.params.x, 1, 360) : 360
        return a < 359.99 ? fmax2(d, wedge(q.x, q.y, a)) : d
    }

    static func loft(_ p: Prepared, _ q: V3) -> Float {
        let h = fmax2(p.size.x, 1e-3)
        let xy = V2(q.x, q.y)
        let d1 = polygon(p.outline, xy), d2 = polygon(p.outline2, xy)
        let t = clampf(q.z / h + 0.5, 0, 1)
        let dm = d1 + (d2 - d1) * t
        // rounding softens the top and bottom edges, never more than half the height
        let rr = fmin2(fmax2(p.round, 0), h * 0.5)
        let d: Float
        if p.chamfer && rr > 0 {
            d = CornerCut.pair(dm, abs(q.z) - h * 0.5, rr)
        } else {
            let w0 = dm + rr, w1 = abs(q.z) - h * 0.5 + rr
            d = fmin2(fmax2(w0, w1), 0) + hypotf(fmax2(w0, 0), fmax2(w1, 0)) - rr
        }
        return d * loftSafety(d1, d2, h)
    }

    static func sweep(_ p: Prepared, _ q: V3) -> Float {
        let n = p.path.count
        if n < 2 || p.outline.count < 3 { return 1e5 }
        // the nearest point on the polyline
        var bestD = Float.greatestFiniteMagnitude, i = 0
        var t: Float = 0
        for k in 0..<(n - 1) {
            let a = p.path[k], b = p.path[k + 1]
            let ab = V3(b.x - a.x, b.y - a.y, b.z - a.z)
            let ap = q - V3(a.x, a.y, a.z)
            let u = clampf(dot3(ap, ab) / fmax2(dot3(ab, ab), 1e-12), 0, 1)
            let c = V3(ap.x - ab.x * u, ap.y - ab.y * u, ap.z - ab.z * u)
            let d2 = dot3(c, c)
            if d2 < bestD { bestD = d2; i = k; t = u }
        }
        let a = p.path[i], b = p.path[i + 1]
        let tan = norm(V3(b.x - a.x, b.y - a.y, b.z - a.z))
        let up = abs(tan.z) > 0.99 ? V3(0, 1, 0) : V3(0, 0, 1)
        let nrm = norm(cross3(up, tan))
        let bin = cross3(tan, nrm)
        let c = V3(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.z + (b.z - a.z) * t)
        let r = fmax2(abs(a.w + (b.w - a.w) * t), 1e-3)
        let d = q - c
        let uv = V2(dot3(d, nrm) / r, dot3(d, bin) / r)
        // rounding is in mm, the profile in units of the node radius
        let rr = profileRound(p, r)
        let d2: Float
        if p.chamfer && p.round > 0 {
            d2 = CornerCut.cutPolygon(polygon(p.outline, uv), uv, p.outline, p.polyOrient, p.round / fmax2(r, 1e-3), false) * r
        } else if rr > 0 {
            d2 = (polygonInset(p.outline, uv, rr, p.polyOrient, false) - rr) * r
        } else {
            d2 = polygon(p.outline, uv) * r
        }
        // flat end caps
        var axial: Float = -1e5
        if i == 0 && t <= 0 {
            axial = -dot3(q - V3(a.x, a.y, a.z), tan)
        }
        if i == n - 2 && t >= 1 {
            axial = fmax2(axial, dot3(q - V3(b.x, b.y, b.z), tan))
        }
        return (fmin2(fmax2(d2, axial), 0) + hypotf(fmax2(d2, 0), fmax2(axial, 0))) * sweepSafety
    }
}
