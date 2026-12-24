// A shape ready to be measured (`Prepared` in sdf.rs), its box (model.rs) and bounding sphere (perf.rs).
import Foundation
import simd

public final class Prepared: @unchecked Sendable {
    public let kind: Kind, op: Op, blend: Float, material: Material
    let ripple: Ripple?
    /// Half extent for face melts and ripples (before any twist), scaled by a pattern instance.
    let half: V3
    let size: V3, round: Float, pos: V3
    /// The inverse rotation.
    let inv: Mat3
    let scale: V3, invScale: V3
    let twist: Twist?
    /// Unscaled, untwisted half extent: what the twist refers to.
    let baseHalf: V3
    // Point lists live in memory the object owns: `distance` runs on many threads at once, and
    // reading an array would count references on the same storage from all of them.
    let outline: UnsafeBufferPointer<V2>, outline2: UnsafeBufferPointer<V2>
    let params: V4
    let path: UnsafeBufferPointer<V4>
    /// A pipe's bounding spheres and greatest joint reach, so far runs of spans are skipped.
    let curveGroups: UnsafeBufferPointer<V4>, curveKmax: Float
    /// The joint reach at every node, and where a closed pipe meets itself.
    let curveBlends: UnsafeBufferPointer<Float>, curveClosedBlend: Float
    let shell: Float
    let faceMelt: (axis: Int, sign: Float, amount: Float, reach: Float)?
    let chamfer: Bool
    /// Winding and largest safe rounding of the profile (revolve, sweep, extrude).
    let polyOrient: Float, polyLimit: Float
    /// Half the size along the gradient (0 without one).
    let gradHalf: Float

    public convenience init(_ s: Shape) { self.init(s, instance: nil) }
    /// The same shape carried by a pattern instance.
    public convenience init(_ s: Shape, carriedBy inst: Inst) { self.init(s, instance: inst) }

    private init(_ s: Shape, instance: Inst?) {
        let r = rotation(s.rot)
        let round: Float = s.round.isFinite ? fmax2(s.round, 0) : 0
        // a revolve profile lives on the +x side of the axis
        let outline = s.kind == .Revolve ? s.outline.map { V2(fmax2($0.x, 0), $0.y) } : s.outline
        var po: Float = 1, pl: Float = 0
        if (s.kind == .Revolve || s.kind == .Sweep || s.kind == .Extrude) && round > 0 {
            (po, pl) = Cad.insetParams(outline, s.kind == .Revolve)
        }
        let gradHalf: Float = s.material.hasGradient ? gradientHalf(s, r) : 0
        let path = s.kind == .Curve ? Curve.buildShape(s) : s.path
        var groups: [V4] = [], kmax: Float = 0
        var blends: [Float] = [], closedBlend: Float = 0
        if s.kind == .Curve && path.count >= 2 {
            let squircle = s.size.z.isFinite && s.size.z >= 1.5
            groups = Curve.groupSpheresProfile(path, squircle)
            let closed = Curve.settings(s.params).closed
            kmax = Curve.maxJointBlend(path, closed)
            blends = Curve.jointBlends(path)
            closedBlend = path.withUnsafeBufferPointer { Curve.closedJointBlend($0, closed) }
        }
        let base = s.baseLocalHalf
        kind = s.kind
        ripple = s.ripple
        size = s.size
        self.round = round
        chamfer = s.corner == .Chamfer
        twist = s.twist
        baseHalf = base
        op = s.op
        blend = s.blend
        material = s.material
        self.outline = own(outline)
        outline2 = own(s.outline2)
        params = s.params
        self.path = own(path)
        curveGroups = own(groups)
        curveKmax = kmax
        curveBlends = own(blends)
        curveClosedBlend = closedBlend
        shell = s.shell.isFinite ? fmax2(s.shell, 0) : 0
        faceMelt = s.faceMelt.parts
        polyOrient = po
        polyLimit = pl
        invScale = V3(1 / s.scale.x, 1 / s.scale.y, 1 / s.scale.z)
        if let inst = instance {
            inv = inst.combineInverse(r.transposed)
            pos = inst.apply(s.pos)
            scale = V3(s.scale.x * inst.s, s.scale.y * inst.s, s.scale.z * inst.s)
            half = base * inst.s
            self.gradHalf = gradHalf * inst.s
        } else {
            inv = r.transposed
            pos = s.pos
            scale = s.scale
            half = base
            self.gradHalf = gradHalf
        }
    }

    deinit {
        outline.deallocate()
        outline2.deallocate()
        path.deallocate()
        curveGroups.deallocate()
        curveBlends.deallocate()
    }

    /// The point in the shape's own space. As in Rust, `invScale` is the shape's own scale: an
    /// instance's scale is not in it (only in `scale`, `half` and `gradHalf`).
    func local(_ p: V3) -> V3 {
        let q = inv * (p - pos)
        return V3(q.x * invScale.x, q.y * invScale.y, q.z * invScale.z)
    }

    /// The surface colour at a world point: the material's colour, or its gradient.
    public func color(at p: V3) -> V3 {
        let m = material
        if !m.hasGradient { return m.color }
        let ax = min(max(m.gradAxis, 0), 2)
        let c: Float
        if m.gradLocal {
            let q = local(p)
            c = (twist?.inverse(q, baseHalf) ?? q)[ax]
        } else {
            c = p[ax] - pos[ax]
        }
        let t = c * (m.gradFlip ? -0.5 : 0.5) / fmax2(gradHalf, 1e-3) + 0.5
        return mix3(m.color, m.color2, m.gradientWeight(fmin2(fmax2(t, 0), 1)))
    }

    var minScale: Float { fmin2(fmin2(scale.x, scale.y), scale.z) }

    /// The distance to this one shape at a world point (negative inside).
    public func distance(_ p: V3) -> Float {
        var q = local(p)
        // a twist maps the point back once; everything below is measured on the source shape
        if let t = twist { q = t.inverse(q, baseHalf) }
        var d = localDistance(q)
        if let m = faceMelt {
            d = faceMeltDistance(d, q, m.axis, m.sign, m.amount, m.reach, half[m.axis])
        }
        let lo = minScale
        d = d * lo
        let beforeRipple = d
        if let r = ripple { d = r.adjust(d, q, half, lo) }
        // hollow walls, measured in the shape's own space (a curve hollows itself)
        // (a pattern match: `!=` on a String-backed enum compares the raw strings)
        var isCurve = false
        if case .Curve = kind { isCurve = true }
        if shell > 0 && !isCurve {
            let wall = shell * lo * shellShortening(q, beforeRipple)
            return abs(d + wall * 0.5) - wall * 0.5
        }
        return d
    }

    /// How much shorter than true the shape maths makes this distance; a shell must use the same scale.
    private func shellShortening(_ q: V3, _ base: Float) -> Float {
        var shorten: Float = 1
        switch kind {
        case .Sweep: shorten = Cad.sweepSafety
        case .Loft:
            let xy = V2(q.x, q.y)
            shorten = Cad.loftSafety(polygon(outline, xy), polygon(outline2, xy), fmax2(size.x, 1e-3))
        case .Revolve: shorten = radialWarp(hypotf(q.x, q.y), q, params.y, params.z, params.w).1
        default: break
        }
        if let m = faceMelt {
            let t = m.sign * q[m.axis] - half[m.axis]
            let k = 1 / m.reach
            if clampf(1 - abs(t) * k, 0, 1) > 0 {
                let f = 6.2832 / (m.reach * 1.6)
                let slope = abs(m.amount) * (1.6 * k + 1.32 * f)
                shorten /= (1 + slope * slope).squareRoot()
            }
        }
        if let r = ripple { shorten *= r.shellShortening(base, half, minScale) }
        return shorten
    }

    private func localDistance(_ q: V3) -> Float {
        let s = size
        switch kind {
        case .Sphere:
            return len(q) - s.x
        case .Box:
            let b = V3(s.x * 0.5, s.y * 0.5, s.z * 0.5)
            let r = fmin2(fmin2(fmin2(round, b.x), b.y), b.z)
            if chamfer { return CornerCut.cutBox(q, b, r) }
            let d0 = abs(q.x) - b.x + r, d1 = abs(q.y) - b.y + r, d2 = abs(q.z) - b.z + r
            return len(V3(fmax2(d0, 0), fmax2(d1, 0), fmax2(d2, 0))) + fmin2(fmax2(fmax2(d0, d1), d2), 0) - r
        case .Cylinder:
            let r = fmin2(fmin2(round, s.x), s.y * 0.5)
            if chamfer { return CornerCut.pair(hypotf(q.x, q.y) - s.x, abs(q.z) - s.y * 0.5, r) }
            let d0 = hypotf(q.x, q.y) - s.x + r, d1 = abs(q.z) - s.y * 0.5 + r
            return fmin2(fmax2(d0, d1), 0) + hypotf(fmax2(d0, 0), fmax2(d1, 0)) - r
        case .Torus:
            return hypotf(hypotf(q.x, q.y) - s.x, q.z) - s.y
        case .Cone:
            if round > 0 {
                return chamfer ? Prims.chamferedCone(q, s, round) : Prims.roundedCone(q, s, round)
            }
            // capped cone: base radius s.x at the bottom, a point at the top, height s.y
            let h = s.y * 0.5
            let r1 = s.x, r2: Float = 0
            let qx = hypotf(q.x, q.y), qy = q.z
            let k1x = r2, k1y = h
            let k2x = r2 - r1, k2y = 2 * h
            let cax = qx - fmin2(qx, qy < 0 ? r1 : r2), cay = abs(qy) - h
            let t = clampf(((k1x - qx) * k2x + (k1y - qy) * k2y) / fmax2(k2x * k2x + k2y * k2y, 1e-9), 0, 1)
            let cbx = qx - k1x + k2x * t, cby = qy - k1y + k2y * t
            let sg: Float = cbx < 0 && cay < 0 ? -1 : 1
            return sg * fmin2(cax * cax + cay * cay, cbx * cbx + cby * cby).squareRoot()
        case .Extrude:
            let xy = V2(q.x, q.y)
            let hh = s.x * 0.5
            if chamfer && round > 0 {
                let d2 = CornerCut.cutPolygon(polygon(outline, xy), xy, outline, polyOrient, round, false)
                return CornerCut.pair(d2, abs(q.z) - hh, fmin2(round, hh))
            }
            // every convex corner of the outline and the top and bottom edges are rounded
            let r: Float = round > 0 ? fmin2(fmin2(round, hh), polyLimit) : 0
            let d2 = r > 0 ? Cad.polygonInset(outline, xy, r, polyOrient, false) : polygon(outline, xy)
            let w1 = abs(q.z) - hh + r
            // params.x is a signed puff (inflated text)
            return fmin2(fmax2(d2, w1), 0) + hypotf(fmax2(d2, 0), fmax2(w1, 0)) - r - clampf(params.x, -40, 40)
        case .Curve:
            return Curve.distance(self, q)
        case .Mesh:
            return 1.0e4  // imported volumes are not ported
        case .Prism3, .PrismN, .Octa, .Tetra, .Pyramid, .Capsule, .Hemi, .Tube, .Wedge, .Star:
            return Prims.distance(self, q)
        case .Revolve, .Loft, .Sweep:
            return Cad.distance(self, q)
        }
    }
}

/// A copy of trivial values in memory of its own.
private func own<T>(_ a: [T]) -> UnsafeBufferPointer<T> {
    let b = UnsafeMutableBufferPointer<T>.allocate(capacity: a.count)
    _ = b.initialize(from: a)
    return UnsafeBufferPointer(b)
}

/// Colours are stored in display space; they are mixed in linear light.
private func mix3(_ a: V3, _ b: V3, _ t: Float) -> V3 {
    if t <= 0 { return a }
    if t >= 1 { return b }
    var out = V3()
    for i in 0..<3 {
        let x = powf(fmax2(a[i], 0), 2.2)
        let y = powf(fmax2(b[i], 0), 2.2)
        out[i] = powf(fmax2(x + (y - x) * t, 0), 1.0 / 2.2)
    }
    return out
}

/// Half the shape's size along its gradient: in its own axes, or the box of the turned shape.
private func gradientHalf(_ s: Shape, _ rot: Mat3) -> Float {
    let ax = min(max(s.material.gradAxis, 0), 2)
    let half = s.localHalf
    let h: Float
    if s.material.gradLocal {
        h = half[ax]
    } else {
        let r = rot[ax]
        h = abs(r.x) * abs(s.scale.x) * half.x + abs(r.y) * abs(s.scale.y) * half.y + abs(r.z) * abs(s.scale.z) * half.z
    }
    return h.isFinite ? fmax2(h, 1e-3) : 1
}

extension Shape {
    /// Half the shape's box in its own axes, before scaling, with a twist's extra room.
    public var localHalf: V3 {
        let original = baseLocalHalf
        return twist?.expandedHalf(original) ?? original
    }

    /// The same without a twist. Rough for the fancy kinds.
    public var baseLocalHalf: V3 {
        let s = size
        func mx(_ v: [V2], _ i: Int) -> Float { v.reduce(1) { fmax2($0, abs($1[i])) } }
        switch kind {
        case .Sphere, .Octa, .Tetra: return V3(repeating: s.x)
        case .Box, .Wedge: return V3(s.x * 0.5, s.y * 0.5, s.z * 0.5)
        case .Cylinder, .Cone: return V3(s.x, s.x, s.y * 0.5)
        case .Torus: return V3(s.x + s.y, s.x + s.y, s.y)
        case .Extrude:
            let swell: Float = params.x.isNaN ? 0 : clampf(params.x, 0, 40)
            return V3(mx(outline, 0) + swell, mx(outline, 1) + swell, s.x * 0.5 + swell)
        case .Prism3, .PrismN, .Star, .Pyramid: return V3(s.x, s.x, s.y * 0.5)
        case .Hemi: return V3(s.x, s.x, s.x * 0.5)
        case .Capsule: return V3(s.x, s.x, s.y * 0.5 + s.x)
        case .Tube: return V3(s.x, s.x, s.z * 0.5)
        case .Revolve:
            // a vase's waves reach past its profile
            let vase = raw["vase"].map { $0 != .null } ?? false
            let wave: Float = vase ? fmin2(abs(params.z), 6) : 0
            let r = mx(outline, 0) + wave
            return V3(r, r, mx(outline, 1))
        case .Loft:
            return V3(fmax2(mx(outline, 0), mx(outline2, 0)), fmax2(mx(outline, 1), mx(outline2, 1)), s.x * 0.5)
        case .Curve: return Curve.halfExtentShape(self)
        case .Mesh: return V3(s.x * 0.5, s.y * 0.5, s.z * 0.5)
        case .Sweep:
            let prof = fmax2(mx(outline, 0), mx(outline, 1)) * 1.5
            var h = V3(1, 1, 1)
            for p in path {
                let r = prof * fmax2(abs(p.w), 1)
                for i in 0..<3 { h[i] = fmax2(h[i], abs(p[i]) + r) }
            }
            return h
        }
    }

    /// A sphere around the shape, centred on `pos`, a little generous (perf.rs `shape_radius`).
    public var boundRadius: Float {
        let h = localHalf
        let sc = scale
        let v = V3(h.x * abs(sc.x), h.y * abs(sc.y), h.z * abs(sc.z))
        let top = fmax2(fmax2(abs(sc.x), abs(sc.y)), abs(sc.z))
        let low = fmin2(fmin2(abs(sc.x), abs(sc.y)), abs(sc.z))
        // a stretched shape's distance is only a lower bound, so it is never skipped
        if top.isFinite && low.isFinite && top > low * 1.0001 + 1e-6 { return 1.0e4 }
        let swell: Float = faceMelt.parts.map { abs($0.amount) * top } ?? 0
        let wave: Float = ripple.map { $0.preserveOutline ? 0 : $0.height * top } ?? 0
        let r = (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot() * 1.08 + 1 + swell + wave
        return r.isFinite ? fmin2(r, 1.0e4) : 1.0e4
    }

    /// Ray step factor of a twisted shape (1 without a twist).
    public var rayStepSafety: Float { twist?.rayStepSafety(baseLocalHalf) ?? 1 }
}
