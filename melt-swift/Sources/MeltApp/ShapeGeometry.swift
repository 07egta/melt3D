// Sizes, boxes and outline lines of single shapes. No UI: used by editing, the camera and drawing.
import Foundation
import MeltCore
import simd

struct Box3 {
    var lo = V3(repeating: .greatestFiniteMagnitude), hi = V3(repeating: -.greatestFiniteMagnitude)
    var isEmpty: Bool { lo.x > hi.x }
    var center: V3 { (lo + hi) * 0.5 }
    var size: V3 { hi - lo }
    mutating func add(_ p: V3) { lo = simd_min(lo, p); hi = simd_max(hi, p) }
    mutating func add(_ b: Box3) { if !b.isEmpty { add(b.lo); add(b.hi) } }
}

enum ShapeGeometry {
    /// Half size in the shape's own axes, scale included.
    static func half(_ s: Shape) -> V3 { span(s).size * 0.5 }
    /// The middle of a shape in the world. Drawn shapes may lie to one side of their own origin.
    static func middle(_ s: Shape) -> V3 { s.pos + rotation(s.rot) * span(s).center }

    /// The box in the shape's own axes, scale included.
    static func span(_ s: Shape) -> Box3 {
        func grown(_ p: [V3], _ by: [V3]) -> Box3 {
            var b = Box3()
            for (q, r) in zip(p, by) { b.add((q - r) * s.scale); b.add((q + r) * s.scale) }
            return b
        }
        func flat(_ v: [V2]) -> [V3] { v.map { V3($0.x, $0.y, 0) } }
        // a twist turns a shape about its own axis: only the even box is sure to hold it
        if s.twist == nil {
            var b = Box3()
            switch s.kind {
            case .Curve:
                let p = Curve.buildShape(s), wide: Float = s.size.z.isFinite && s.size.z >= 1.5 ? 1.2 : 1
                b = grown(p.map { V3($0.x, $0.y, $0.z) }, p.map { V3(repeating: abs($0.w) * wide) })
            case .Sweep:
                let r = s.outline.reduce(Float(0)) { max($0, len(V3($1.x, $1.y, 0))) }
                b = grown(s.path.map { V3($0.x, $0.y, $0.z) }, s.path.map { V3(repeating: r * abs($0.w)) })
            case .Extrude, .Loft:
                let swell: Float = s.kind == .Extrude && s.params.x.isFinite ? min(max(s.params.x, 0), 40) : 0
                let p = flat(s.kind == .Loft ? s.outline + s.outline2 : s.outline)
                b = grown(p, p.map { _ in V3(swell, swell, s.size.x * 0.5 + swell) })
            case .Revolve:
                let r = s.localHalf.x
                b = grown(s.outline.map { V3(0, 0, $0.y) }, s.outline.map { _ in V3(r, r, 0) })
            default: break
            }
            // nothing drawn, or broken numbers: the rough box below
            if !b.isEmpty, all(b.size .> V3(repeating: 0.01)), b.size.x.isFinite, b.size.y.isFinite, b.size.z.isFinite { return b }
        }
        let h = roughHalf(s)
        return Box3(lo: -h, hi: h)
    }
    private static func roughHalf(_ s: Shape) -> V3 {
        var h = s.localHalf
        if s.kind == .Capsule { h = V3(s.size.x, s.size.x, s.size.y * 0.5 + s.size.x) }
        if s.kind == .Tube { h = V3(s.size.x, s.size.x, s.size.z * 0.5) }
        if [.Prism3, .PrismN, .Star, .Pyramid].contains(s.kind) { h = V3(s.size.x, s.size.x, s.size.y * 0.5) }
        return h * s.scale
    }
    static func bounds(_ s: Shape) -> Box3 {
        let m = rotation(s.rot), own = span(s), h = own.size * 0.5, c = s.pos + m * own.center
        let e = V3(dot3(abs(m.r0), h), dot3(abs(m.r1), h), dot3(abs(m.r2), h))
        var b = Box3(); b.add(c - e); b.add(c + e)
        return b
    }
    static func bounds(_ shapes: [Shape]) -> Box3 {
        shapes.reduce(into: Box3()) { $0.add(bounds($1)) }
    }
    /// The box of what can be seen and touched: a cutter or a stain that reaches lower carries nothing.
    static func solid(_ shapes: [Shape]) -> Box3 {
        let there = shapes.filter { $0.visible && $0.op == .Add }
        return bounds(there.isEmpty ? shapes : there)
    }

    /// Polylines in world space that show where a shape is, even when it is cut away or buried.
    static func outline(_ s: Shape) -> [[V3]] {
        let m = rotation(s.rot), own = span(s), h = own.size * 0.5, middle = own.center
        func w(_ q: V3) -> V3 { m * (q + middle) + s.pos }
        func ring(_ rx: Float, _ ry: Float, z: Float, plane: Int = 2) -> [V3] {
            (0...40).map { i in
                let a = Float(i) / 40 * 2 * .pi, c = cos(a) * rx, n = sin(a) * ry
                return w(plane == 2 ? V3(c, n, z) : plane == 1 ? V3(c, z, n) : V3(z, c, n))
            }
        }
        switch s.kind {
        case .Sphere:
            return [ring(h.x, h.y, z: 0), ring(h.x, h.z, z: 0, plane: 1), ring(h.y, h.z, z: 0, plane: 0)]
        case .Cylinder, .Tube, .Capsule, .Cone:
            let straight = s.kind == .Capsule ? s.size.y * 0.5 * s.scale.z : h.z
            let top: Float = s.kind == .Cone ? 0 : 1
            var lines = [ring(h.x, h.y, z: -straight)]
            if top > 0 { lines.append(ring(h.x, h.y, z: straight)) }
            for i in 0..<4 {
                let a = Float(i) * .pi / 2
                lines.append([w(V3(cos(a) * h.x, sin(a) * h.y, -straight)), w(V3(cos(a) * h.x * top, sin(a) * h.y * top, straight))])
            }
            return lines
        case .Torus:
            let inner = max(s.size.x - s.size.y, 0)
            return [ring(h.x, h.y, z: 0), ring(inner * s.scale.x, inner * s.scale.y, z: 0)]
        default:
            let c = (0..<8).map { i in w(V3(i & 1 == 0 ? -h.x : h.x, i & 2 == 0 ? -h.y : h.y, i & 4 == 0 ? -h.z : h.z)) }
            return [[c[0], c[1], c[3], c[2], c[0]], [c[4], c[5], c[7], c[6], c[4]], [c[0], c[4]], [c[1], c[5]], [c[2], c[6]], [c[3], c[7]]]
        }
    }

    /// Longer or shorter in the shape's own directions. Real sizes change where there is one for that
    /// direction, so rounded edges stay round; the rest is stretched.
    static func stretched(_ s: Shape, _ k: V3) -> Shape {
        var t = s, k = simd_clamp(k, V3(repeating: 0.001), V3(repeating: 1000))
        func take(_ axis: Int, _ i: Int) { t.size[i] = min(max(t.size[i] * k[axis], 0.1), 2000); k[axis] = 1 }
        switch s.kind {
        case .Box, .Wedge: take(0, 0); take(1, 1); take(2, 2)
        case .Cylinder, .Cone, .Prism3, .PrismN, .Star, .Pyramid: take(2, 1)
        case .Tube: take(2, 2)
        case .Extrude, .Loft: take(2, 0)
        case .Capsule:
            // the ends stay round as long as there is something between them
            let h = (s.size.y * 0.5 + s.size.x) * k.z
            if h > s.size.x + 0.05 { t.size.y = min(2 * (h - s.size.x), 2000); k.z = 1 }
        default: break
        }
        t.scale = simd_clamp(t.scale * k, V3(repeating: 0.01), V3(repeating: 100))
        return t
    }
    /// The same in a world direction, away from a plane that stays put. A turned part of a model cannot
    /// lean, so it takes the nearest straight stretch.
    static func stretched(_ s: Shape, along n: V3, from p: V3, by f: Float) -> Shape {
        let m = rotation(s.rot).transposed
        func way(_ a: V3) -> Float { len(a + n * (dot3(a, n) * (f - 1))) }
        var t = stretched(s, V3(way(m.r0), way(m.r1), way(m.r2)))
        t.pos = s.pos + n * (dot3(s.pos - p, n) * (f - 1))
        return t
    }

    /// The shape as a mirror shows it that stands across world axis `i` at `plane`. A mirror image is no turn, so
    /// this looks for a way to flip the shape onto itself first and then turns it. Nothing is left flipped inside out.
    static func mirrored(_ s: Shape, across i: Int, at plane: Float) -> Shape {
        var plain = s
        plain.pos = V3(); plain.rot = V3(); plain.scale = V3(1, 1, 1)
        let own = span(plain), h = max3(own.size * 0.5, 1), before = Prepared(plain)
        let probes: [V3] = (1...40).map { n in
            func f(_ k: Float) -> Float { let x = Float(n) * k; return (x - x.rounded(.down)) * 2.6 - 1.3 }
            return own.center + h * V3(f(0.754878), f(0.569840), f(0.430160))
        }
        // flips along one axis, and swaps of two
        func flip(_ k: Int) -> Mat3 { var m = Mat3.identity; m[k][k] = -1; return m }
        let swaps = [Mat3(V3(0, 1, 0), V3(1, 0, 0), V3(0, 0, 1)), Mat3(V3(0, 0, 1), V3(0, 1, 0), V3(1, 0, 0)), Mat3(V3(1, 0, 0), V3(0, 0, 1), V3(0, 1, 0))]
        var ways: [(Mat3, Shape)] = [0, 1, 2].map { (flip($0), plain) } + swaps.map { ($0, plain) }
        ways += [0, 1, 2].map { (flip($0), redrawn(plain, flipped: $0)) }
        // a slice of a turned shape is even about its own middle
        let slice = radians(s.params.x), c = cos(slice), n = sin(slice)
        if s.kind == .Revolve { ways += [1, -1].map { (Mat3(V3(c, n * $0, 0), V3(n * $0, -c, 0), V3(0, 0, 1)), plain) } }
        func fits(_ m: Mat3, _ t: Shape) -> Bool {
            let after = Prepared(t)
            return probes.allSatisfy { abs(after.distance(m * $0) - before.distance($0)) < 0.02 }
        }
        let (m, base) = ways.first { fits($0.0, $0.1) } ?? ways[6]
        var t = base
        t.scale = V3(len(m.r0 * s.scale), len(m.r1 * s.scale), len(m.r2 * s.scale))
        t.rot = eulerAngles(flip(i) * rotation(s.rot) * m)
        t.pos = s.pos
        t.pos[i] = 2 * plane - s.pos[i]
        return t
    }
    private static func max3(_ v: V3, _ least: Float) -> V3 { simd_max(v, V3(repeating: least)) }
    /// Everything drawn by hand turned over along one of the shape's own axes, and what winds around it the other way.
    private static func redrawn(_ s: Shape, flipped k: Int) -> Shape {
        var t = s
        if k < 2 {
            func over(_ v: [V2]) -> [V2] { v.reversed().map { p in var q = p; q[k] = -q[k]; return q } }
            // a turned profile is drawn as (distance, height) and swept outlines lie across their path
            if s.kind == .Extrude || s.kind == .Loft { t.outline = over(s.outline); t.outline2 = over(s.outline2) }
        }
        if s.kind.usesPath {
            t.path = s.path.map { p in var q = p; q[k] = -q[k]; return q }
            t.curveHandles = s.curveHandles.map { c in var d = c; d.incoming[k] = -d.incoming[k]; d.outgoing[k] = -d.outgoing[k]; return d }
        }
        t.twist?.degrees *= -1
        if s.faceMelt.face > 0, (s.faceMelt.face - 1) / 2 == k { t.faceMelt.face = (s.faceMelt.face - 1) ^ 1 + 1 }
        return t
    }

    /// Kinds whose size numbers do not scale the whole shape; those use `scale`.
    static func usesScale(_ k: Kind) -> Bool { [.Extrude, .Loft, .Revolve, .Curve, .Sweep, .Mesh].contains(k) }

    static func scaled(_ s: Shape, by f: Float) -> Shape {
        var t = s
        if usesScale(s.kind) {
            t.scale = simd_clamp(s.scale * f, V3(repeating: 0.01), V3(repeating: 100))
        } else {
            for i in 0..<3 where !s.kind.sizeLabels[i].isEmpty { t.size[i] = min(max(s.size[i] * f, 0.1), 2000) }
            t.round = s.round * f
            t.shell = s.shell * f
        }
        return t
    }
}

/// Rotation matrix for a turn about a world axis (0, 1, 2).
func axisRotation(_ axis: Int, _ deg: Float) -> Mat3 {
    var r = V3(); r[axis] = deg
    return rotation(r)
}

/// The inverse of `rotation`: Euler X, Y, Z in degrees.
func eulerAngles(_ m: Mat3) -> V3 {
    let sy = -m.r2.x
    if abs(sy) > 0.99999 {
        return V3(0, sy > 0 ? 90 : -90, degrees(atan2(-m.r0.y, m.r1.y)))
    }
    return V3(degrees(atan2(m.r2.y, m.r2.z)), degrees(asin(sy)), degrees(atan2(m.r1.x, m.r0.x)))
}
