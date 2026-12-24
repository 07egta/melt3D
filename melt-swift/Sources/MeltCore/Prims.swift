// Distance functions of the extra solids (Prism3 .. Star), in the shape's own space. Port of prims.rs.
// All are centred on the origin with Z up, and 1-Lipschitz, so shrink-and-grow rounding works.
import Foundation
import simd

// Swift's Float.pi is rounded toward zero, Rust's f32 PI to nearest: one ulp apart.
let rustPI = Float(Double.pi)
let rustTAU = Float(2 * Double.pi)
/// Rust's `to_radians`.
@inline(__always) func rustRadians(_ deg: Float) -> Float { deg * (rustPI / 180) }

enum Prims {
    static let sqrt3_2: Float = 0.8660254
    /// 2 * sqrt(2) / 3: the sideways part of a tetrahedron face normal.
    static let tetS: Float = 0.94280904
    static let s2: Float = 0.70710677

    /// `a` modulo `m`, always in `0..m` (the same formula as the shader).
    @inline(__always) static func modp(_ a: Float, _ m: Float) -> Float { a - m * floorf(a / m) }

    /// A whole-number setting kept inside `lo..=hi`; `d` when it is not a number.
    static func count(_ v: Float, _ lo: Float, _ hi: Float, _ d: Float) -> Float {
        v.isFinite ? fmin2(fmax2(floorf(v + 0.5), lo), hi) : d
    }

    @inline(__always) static func sgn(_ x: Float) -> Float { x < 0 ? -1 : 1 }

    /// Distance of a point to a flat triangle in 3D.
    static func udTriangle(_ p: V3, _ a: V3, _ b: V3, _ c: V3) -> Float {
        let ba = b - a, pa = p - a, cb = c - b, pb = p - b, ac = a - c, pc = p - c
        let nor = cross3(ba, ac)
        @inline(__always) func d2(_ v: V3) -> Float { dot3(v, v) }
        @inline(__always) func seg(_ e: V3, _ w: V3) -> Float { d2(e * fmin2(fmax2(dot3(e, w) / fmax2(d2(e), 1e-12), 0), 1) - w) }
        let inside = sgn(dot3(cross3(ba, nor), pa)) + sgn(dot3(cross3(cb, nor), pb)) + sgn(dot3(cross3(ac, nor), pc)) >= 2
        let r = inside ? dot3(nor, pa) * dot3(nor, pa) / fmax2(d2(nor), 1e-12) : fmin2(fmin2(seg(ba, pa), seg(cb, pb)), seg(ac, pc))
        return r.squareRoot()
    }

    /// Signed distance of a point to a 2D triangle.
    static func sdTriangle(_ p: V2, _ p0: V2, _ p1: V2, _ p2: V2) -> Float {
        let e0 = p1 - p0, e1 = p2 - p1, e2 = p0 - p2
        let v0 = p - p0, v1 = p - p1, v2 = p - p2
        @inline(__always) func d2(_ a: V2) -> Float { a.x * a.x + a.y * a.y }
        @inline(__always) func pq(_ v: V2, _ e: V2) -> V2 {
            let t = fmin2(fmax2((v.x * e.x + v.y * e.y) / fmax2(d2(e), 1e-12), 0), 1)
            return V2(v.x - e.x * t, v.y - e.y * t)
        }
        let q0 = pq(v0, e0), q1 = pq(v1, e1), q2 = pq(v2, e2)
        let s = sgn(e0.x * e2.y - e0.y * e2.x)
        let c0 = V2(d2(q0), s * (v0.x * e0.y - v0.y * e0.x))
        let c1 = V2(d2(q1), s * (v1.x * e1.y - v1.y * e1.x))
        let c2 = V2(d2(q2), s * (v2.x * e2.y - v2.y * e2.x))
        let mx = fmin2(fmin2(c0.x, c1.x), c2.x), my = fmin2(fmin2(c0.y, c1.y), c2.y)
        return -mx.squareRoot() * sgn(my)
    }

    /// Folds a point into the first sector of a regular n-gon with a vertex on +X:
    /// (distance along the face normal, distance along the face, >= 0).
    static func foldPoly(_ x: Float, _ y: Float, _ n: Float) -> (Float, Float) {
        let an = rustPI / n
        let bn = modp(atan2f(y, x), 2 * an) - an
        let rho = hypotf(x, y)
        return (rho * cosf(bn), rho * abs(sinf(bn)))
    }

    /// Signed distance to a regular n-gon with circumradius `r`.
    static func polyN(_ x: Float, _ y: Float, _ r: Float, _ n: Float) -> Float {
        let an = rustPI / n
        let (fx, fy) = foldPoly(x, y, n)
        let px = fx - r * cosf(an)
        let ky = r * sinf(an)
        let py = fy - ky + fmin2(fmax2(ky - fy, 0), ky)
        return hypotf(px, py) * sgn(px)
    }

    /// A flat shape (already shrunk by `rr`) pushed to half height `hh`, then grown by `rr`.
    static func extrude(_ d2: Float, _ z: Float, _ hh: Float, _ rr: Float) -> Float {
        let w0 = d2
        let w1 = abs(z) - hh + rr
        return fmin2(fmax2(w0, w1), 0) + hypotf(fmax2(w0, 0), fmax2(w1, 0)) - rr
    }

    /// Octahedron with vertices at distance `s` on the axes (exact).
    static func octa(_ q: V3, _ s: Float) -> Float {
        let p = V3(abs(q.x), abs(q.y), abs(q.z))
        let m = p.x + p.y + p.z - s
        let r: V3
        if 3 * p.x < m { r = p }
        else if 3 * p.y < m { r = V3(p.y, p.z, p.x) }
        else if 3 * p.z < m { r = V3(p.z, p.x, p.y) }
        else { return m * 0.57735026 }
        let k = fmin2(fmax2(0.5 * (r.z - r.y + s), 0), s)
        return len(V3(r.x, r.y - s + k, r.z - k))
    }

    /// Regular tetrahedron with circumradius `rc`, one vertex straight up (exact).
    static func tetra(_ q: V3, _ rc: Float) -> Float {
        let off = rc / 3
        let dnx = tetS * 0.5, dny = tetS * sqrt3_2
        let dpl = fmax2(fmax2(fmax2(-q.z - off,
            dnx * q.x + dny * q.y + q.z / 3 - off),
            -tetS * q.x + q.z / 3 - off),
            dnx * q.x - dny * q.y + q.z / 3 - off)
        if dpl <= 0 { return dpl }
        let rho = rc * tetS
        let t = V3(0, 0, rc)
        let b0 = V3(rho, 0, -off)
        let b1 = V3(-0.5 * rho, sqrt3_2 * rho, -off)
        let b2 = V3(-0.5 * rho, -sqrt3_2 * rho, -off)
        return fmin2(fmin2(fmin2(udTriangle(q, t, b0, b1), udTriangle(q, t, b1, b2)), udTriangle(q, t, b2, b0)), udTriangle(q, b0, b1, b2))
    }

    /// Pyramid on a regular n-gon with apothem `a`, base at `zb`, apex at `zt` (exact).
    static func pyramid(_ q: V3, _ n: Float, _ a: Float, _ zb: Float, _ zt: Float) -> Float {
        let an = rustPI / n
        let (fx, fy) = foldPoly(q.x, q.y, n)
        let z = q.z
        let l = fmax2(hypotf(zt - zb, a), 1e-6)
        var din = ((zt - zb) * fx + a * z - a * zt) / l
        din = fmax2(din, zb - z)
        if din <= 0 { return din }
        let e = a * tanf(an)
        let tri = udTriangle(V3(fx, fy, z), V3(0, 0, zt), V3(a, e, zb), V3(a, -e, zb))
        let base = len(V3(fmax2(fx - a, 0), fmax2(fy - e, 0), z - zb))
        return fmin2(tri, base)
    }

    /// Signed distance to a star outline: `n` outer points of radius `r`, inner radius `ratio * r`.
    static func star2(_ x: Float, _ y: Float, _ r: Float, _ n: Float, _ ratio: Float) -> Float {
        let an = rustPI / n
        let bn = abs(modp(atan2f(y, x) + an, 2 * an) - an)
        let rho = hypotf(x, y)
        let px = rho * cosf(bn), py = rho * sinf(bn)
        let ex = ratio * r * cosf(an) - r, ey = ratio * r * sinf(an)
        let t = fmin2(fmax2(((px - r) * ex + py * ey) / fmax2(ex * ex + ey * ey, 1e-12), 0), 1)
        let d = hypotf(px - r - ex * t, py - ey * t)
        return ex * py - ey * (px - r) > 0 ? -d : d
    }

    /// A cone with its edges rounded: the profile triangle shrunk about its incentre, then grown.
    static func roundedCone(_ q: V3, _ s: V3, _ round: Float) -> Float {
        let rad = s.x, hh = s.y * 0.5
        let slant = hypotf(rad, s.y)
        let rin = fmax2(rad * s.y / fmax2(rad + slant, 1e-6), 1e-6)
        let rr = fmin2(fmax2(round, 0), rin * 0.98)
        let k = (rin - rr) / rin
        let cx: Float = 0, cz = -hh + rin
        @inline(__always) func g(_ x: Float, _ z: Float) -> V2 { V2(cx + (x - cx) * k, cz + (z - cz) * k) }
        return sdTriangle(V2(hypotf(q.x, q.y), q.z), g(-rad, -hh), g(rad, -hh), g(0, hh)) - rr
    }

    /// A cone with the base rim and the tip cut off `c` along the sides.
    static func chamferedCone(_ q: V3, _ s: V3, _ c: Float) -> Float {
        let rad = s.x, hh = s.y * 0.5
        let p = V2(hypotf(q.x, q.y), q.z)
        let a = V2(-rad, -hh), b = V2(rad, -hh), t = V2(0, hh)
        var d = sdTriangle(p, a, b, t)
        d = CornerCut.cutVertex(d, p, a, b, t, 1, c)
        return CornerCut.cutVertex(d, p, b, t, a, 1, c)
    }

    /// Cuts the symmetric corner at `(r, 0)` off a flat shape, with a line across X.
    static func cutSymmetricTip(_ d: Float, _ px: Float, _ py: Float, _ r: Float, _ leg: Float, _ da: Float) -> Float {
        let g = px - (r + leg * da)
        return fmax2(d, fmin2(g, leg - hypotf(px - r, py)))
    }

    /// `(x, y)` turned into the sector of the nearest of `n` corners.
    static func foldToCorner(_ x: Float, _ y: Float, _ n: Float) -> (Float, Float) {
        let an = rustPI / n
        let bn = modp(atan2f(y, x) + an, 2 * an) - an
        let rho = hypotf(x, y)
        return (rho * cosf(bn), rho * sinf(bn))
    }

    static func cutPolyTip(_ d: Float, _ x: Float, _ y: Float, _ r: Float, _ n: Float, _ c: Float) -> Float {
        let an = rustPI / n
        let (px, py) = foldToCorner(x, y, n)
        return cutSymmetricTip(d, px, py, r, fmin2(c, r * sinf(an)), -sinf(an))
    }

    static func cutStarTips(_ d: Float, _ x: Float, _ y: Float, _ r: Float, _ n: Float, _ ratio: Float, _ c: Float) -> Float {
        let an = rustPI / n
        let ex = ratio * r * cosf(an) - r, ey = ratio * r * sinf(an)
        let el = fmax2(hypotf(ex, ey), 1e-6)
        let (px, py) = foldToCorner(x, y, n)
        return cutSymmetricTip(d, px, py, r, fmin2(c, el * 0.5), ex / el)
    }

    /// The cap of a ball above the plane `zc = h0 >= 0`, seen in the half plane (rho, zc).
    static func ballCap(_ rho: Float, _ zc: Float, _ rad: Float, _ h0: Float) -> Float {
        let dome = hypotf(rho, zc) - rad
        let floorD = h0 - zc
        if dome <= 0 && floorD <= 0 { return fmax2(dome, floorD) }
        let rim = fmax2(rad * rad - h0 * h0, 0).squareRoot()
        if zc >= h0 {
            return zc * rad >= h0 * hypotf(rho, zc) ? dome : hypotf(rho - rim, zc - h0)
        } else if rho <= rim {
            return floorD
        }
        return hypotf(rho - rim, zc - h0)
    }

    /// Distance from `q` (local, unscaled) to the shape. Negative inside.
    static func distance(_ p: Prepared, _ q: V3) -> Float {
        let s = p.size
        let round = p.round.isFinite ? fmax2(p.round, 0) : 0
        let ch = p.chamfer && round > 0
        switch p.kind {
        case .Prism3, .PrismN:
            var n: Float = 3
            if case .PrismN = p.kind { n = count(p.params.x, 3, 32, 6) }
            let hh = s.y * 0.5
            let an = rustPI / n
            if ch {
                let d2 = cutPolyTip(polyN(q.x, q.y, s.x, n), q.x, q.y, s.x, n, round)
                return CornerCut.pair(d2, abs(q.z) - hh, fmin2(round, hh))
            }
            let rr = fmin2(fmin2(round, hh), s.x * cosf(an) * 0.98)
            return extrude(polyN(q.x, q.y, s.x - rr / cosf(an), n), q.z, hh, rr)
        case .Octa:
            if ch {
                // the faces stay; the twelve edges get a flat bevel each
                let c = fmin2(round, s.x * 0.3)
                let x = abs(q.x), y = abs(q.y), z = abs(q.z)
                let f = (x + y + z - s.x) * 0.57735026
                @inline(__always) func e(_ a: Float, _ b: Float) -> Float { (a + b - s.x) * s2 + c * CornerCut.S }
                return fmax2(fmax2(fmax2(f, e(x, y)), e(x, z)), e(y, z))
            }
            let rr = fmin2(round, s.x * 0.3)
            return octa(q, s.x - rr * 1.7320508) - rr
        case .Tetra:
            if ch {
                let c = fmin2(round, s.x * 0.3)
                let off = s.x / 3
                let dnx = tetS * 0.5, dny = tetS * sqrt3_2
                let f = V4(
                    -q.z - off,
                    dnx * q.x + dny * q.y + q.z / 3 - off,
                    -tetS * q.x + q.z / 3 - off,
                    dnx * q.x - dny * q.y + q.z / 3 - off)
                var d = fmax2(fmax2(fmax2(f[0], f[1]), f[2]), f[3])
                for i in 0..<4 {
                    for j in (i + 1)..<4 {
                        d = fmax2(d, CornerCut.bevel(f[i], f[j], -1.0 / 3.0, c))
                    }
                }
                return d
            }
            let rr = fmin2(round, s.x * 0.3)
            return tetra(q, s.x - 3 * rr) - rr
        case .Pyramid:
            let n = count(p.params.x, 3, 16, 4)
            let a = s.x * cosf(rustPI / n), h = s.y
            let l = fmax2(hypotf(h, a), 1e-6)
            if ch {
                // base edges and slanted edges get a flat bevel each
                let c = fmin2(round, a * h / (l + a) * 0.98)
                let an = rustPI / n
                let (fx, fy) = foldPoly(q.x, q.y, n)
                let zb = -h * 0.5, zt = h * 0.5
                let kx = h / l, kz = a / l
                let din = (h * fx + a * q.z - a * zt) / l
                let dnext = (h * (fx * cosf(2 * an) + fy * sinf(2 * an)) + a * q.z - a * zt) / l
                let db = zb - q.z
                let d = fmax2(fmax2(din, db), CornerCut.bevel(din, db, -kz, c))
                return fmax2(d, CornerCut.bevel(din, dnext, kx * kx * cosf(2 * an) + kz * kz, c))
            }
            let rr = fmin2(round, a * h / (l + a) * 0.98)
            let hh = h * 0.5
            return pyramid(q, n, a - rr * (l + a) / fmax2(h, 1e-6), -hh + rr, hh - rr * l / fmax2(a, 1e-6)) - rr
        case .Capsule:
            let hl = s.y * 0.5
            return len(V3(q.x, q.y, q.z - fmin2(fmax2(q.z, -hl), hl))) - s.x
        case .Hemi:
            // a ball cut at its centre; rounding shrinks the ball, lifts the floor and grows again
            let r = s.x
            if ch {
                let rho = hypotf(q.x, q.y), zp = q.z + r * 0.5
                let c = fmin2(round, r * 0.5)
                return fmax2(fmax2(hypotf(rho, zp) - r, -zp), (rho - zp - (r - c)) * CornerCut.S)
            }
            let rr = fmin2(round, r * 0.5)
            return ballCap(hypotf(q.x, q.y), q.z + r * 0.5, r - rr, rr) - rr
        case .Tube:
            let t = fmin2(fmax2(s.y, 0), s.x)
            let hw = t * 0.5, hh = s.z * 0.5
            let rr = fmin2(fmin2(round, hw), hh)
            let rho = hypotf(q.x, q.y)
            if ch {
                let dx = t >= s.x ? rho - s.x : abs(rho - (s.x - hw)) - hw
                return CornerCut.pair(dx, abs(q.z) - hh, rr)
            }
            // a wall as thick as the radius is a solid rod: no inner wall to measure to
            let dx = t >= s.x ? rho - s.x + rr : abs(rho - (s.x - hw)) - hw + rr
            let d1 = abs(q.z) - hh + rr
            return fmin2(fmax2(dx, d1), 0) + hypotf(fmax2(dx, 0), fmax2(d1, 0)) - rr
        case .Wedge:
            let w = s.x * 0.5, d = s.y * 0.5, h = s.z * 0.5
            let rin = fmax2((s.x + s.z - hypotf(s.x, s.z)) * 0.5, 1e-6)
            if ch {
                let a = V2(-w, -h), b = V2(w, -h), c = V2(-w, h)
                let pt = V2(q.x, q.z)
                var d2 = sdTriangle(pt, a, b, c)
                d2 = CornerCut.cutVertex(d2, pt, c, a, b, 1, round)
                d2 = CornerCut.cutVertex(d2, pt, a, b, c, 1, round)
                d2 = CornerCut.cutVertex(d2, pt, b, c, a, 1, round)
                return CornerCut.pair(d2, abs(q.y) - d, fmin2(round, d))
            }
            let rr = fmin2(fmin2(round, d), rin * 0.98)
            // the triangle shrunk about its incentre so that every side moves in by `rr`
            let cx = -w + rin, cz = -h + rin, k = (rin - rr) / rin
            @inline(__always) func g(_ x: Float, _ z: Float) -> V2 { V2(cx + (x - cx) * k, cz + (z - cz) * k) }
            let w0 = sdTriangle(V2(q.x, q.z), g(-w, -h), g(w, -h), g(-w, h))
            let w1 = abs(q.y) - d + rr
            return fmin2(fmax2(w0, w1), 0) + hypotf(fmax2(w0, 0), fmax2(w1, 0)) - rr
        case .Star:
            let n = count(p.params.x, 3, 16, 5)
            let ratio = p.params.y.isFinite ? fmin2(fmax2(p.params.y, 0.1), 0.9) : 0.45
            let hh = s.y * 0.5
            if ch {
                let d2 = cutStarTips(star2(q.x, q.y, s.x, n, ratio), q.x, q.y, s.x, n, ratio, round)
                return CornerCut.pair(d2, abs(q.z) - hh, fmin2(round, hh))
            }
            var rr = fmin2(round, hh)
            // shrink the star so that every side moves in by `rr`
            let an = rustPI / n
            let ex = ratio * s.x * cosf(an) - s.x, ey = ratio * s.x * sinf(an)
            let el = fmax2(hypotf(ex, ey), 1e-6)
            rr = fmin2(rr, ey * s.x / el * 0.5)
            let c2 = (ey * s.x - rr * el) / el  // offset line: n . P = c2, n = (e.y, -e.x) / |e|
            let r2 = c2 * el / fmax2(ey, 1e-6)
            let w2 = c2 * el / fmax2(ey * cosf(an) - ex * sinf(an), 1e-6)
            return extrude(star2(q.x, q.y, r2, n, w2 / fmax2(r2, 1e-6)), q.z, hh, rr)
        default:
            return len(q) - s.x
        }
    }
}
