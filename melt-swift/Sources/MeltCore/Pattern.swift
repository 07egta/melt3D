// Live patterns, mirrors and linked copies (pattern.rs). A group or shape is shown through many
// instances: a turn or flip, a move and a uniform scale. All numbers are hostile (they come from
// files), so counts and values are clamped and the total is capped.
import Foundation
import simd

/// One instance: `world = s * M * q + t`.
public struct Inst: Equatable, Sendable {
    public var m: Mat3, t: V3, s: Float
    public init(m: Mat3 = .identity, t: V3 = V3(), s: Float = 1) { self.m = m; self.t = t; self.s = s }
    public static let identity = Inst()
    /// Only a move.
    public static func moved(_ t: V3) -> Inst { Inst(t: t) }
    /// Turn by `m` about the point `c`.
    public static func about(_ m: Mat3, _ c: V3) -> Inst { Inst(m: m, t: c - m * c) }
    /// Where a point of the group goes.
    public func apply(_ q: V3) -> V3 { (m * q) * s + t }
    /// The point of the group that lands on the world point `w`.
    public func back(_ w: V3) -> V3 { (m.transposed * (w - t)) * (1 / fmax2(s, 1e-6)) }
    /// `inv * M^T`: a shape's inverse rotation carried through this instance.
    public func combineInverse(_ inv: Mat3) -> Mat3 { inv * m.transposed }
    /// First this, then `outer`.
    public func then(_ outer: Inst) -> Inst {
        Inst(m: outer.m * m, t: (outer.m * t) * outer.s + outer.t, s: s * outer.s)
    }
    /// A sphere carried along.
    public func bound(_ b: Bound) -> Bound { Bound(c: apply(b.c), r: b.r * s) }
    public var finite: Bool {
        func ok(_ v: V3) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite }
        return ok(m.r0) && ok(m.r1) && ok(m.r2) && ok(t) && s.isFinite && s > 0
    }
}

extension Xform {
    /// The instance transform about the centre `c` of the source.
    public func inst(_ c: V3) -> Inst {
        let m = rotation(rot)
        let k = scale.isFinite ? clampf(scale, 0.01, 100) : 1
        return Inst(m: m, t: (c - (m * c) * k) + pos, s: k)
    }
}

/// One visible group as it is drawn.
public struct ResolvedGroup {
    /// The group, and the group whose shapes are shown.
    public var gi: Int, src: Int
    /// Empty = once, as it is.
    public var insts: [Inst]
    /// Per shape of `src`: its own pattern's instances (empty for none).
    public var shapeInsts: [[Inst]]
    public var linked: Bool
    /// Some instances were left out to stay under the limit.
    public var capped = false
}

/// A line of points in the world, open or closed.
public struct Poly: Equatable, Sendable {
    public var pts: [V3]
    public var closed: Bool
}

public enum Patterns {
    /// Most instances in a scene, linked copies included.
    public static let maxInstances = 256
    /// Most copies along one side of a rectangular pattern.
    public static let maxSide = 64
    static let coord: Float = 5000

    public typealias Followed = (p: V3, tangent: V3?, rot: Mat3?)

    /// The turn about a world axis (0 = X, 1 = Y, 2 = Z) by `deg` degrees.
    public static func axisTurn(_ axis: Int, _ deg: Float) -> Mat3 {
        var r = V3()
        r[min(max(axis, 0), 2)] = deg
        return rotation(r)
    }

    /// A turn that takes the X axis to the direction `t` (Z stays upright when it can).
    public static func frameAlong(_ t: V3) -> Mat3 {
        let x = norm(t)
        let up = abs(x.z) > 0.999 ? V3(0, 1, 0) : V3(0, 0, 1)
        let y = norm(cross3(up, x))
        let z = cross3(x, y)
        // columns x, y, z
        return Mat3(V3(x.x, y.x, z.x), V3(x.y, y.y, z.y), V3(x.z, y.z, z.z))
    }

    /// Keep every number in a range the renderer copes with.
    static func sanitized(_ p: Pattern) -> Pattern {
        func fix(_ v: Float, _ lo: Float, _ hi: Float, _ d: Float) -> Float { v.isFinite ? clampf(v, lo, hi) : d }
        switch p {
        case .mirror, .geometry:
            return p
        case let .rect(counts, spacing):
            let c = (0..<3).map { $0 < counts.count ? min(max(counts[$0], 1), maxSide) : 1 }
            return .rect(counts: c, spacing: V3(fix(spacing.x, -coord, coord, 40), fix(spacing.y, -coord, coord, 40), fix(spacing.z, -coord, coord, 40)))
        case let .circular(count, angle, axis, centre, rotate):
            return .circular(count: min(max(count, 1), maxInstances), angle: fix(angle, -3600, 3600, 360), axis: min(max(axis, 0), 2),
                             centre: V3(fix(centre.x, -coord, coord, 0), fix(centre.y, -coord, coord, 0), fix(centre.z, -coord, coord, 0)), rotate: rotate)
        case let .path(source, count, even, step, align):
            return .path(source: source, count: min(max(count, 1), maxInstances), even: even, step: fix(step, 0.1, coord, 20), align: align)
        }
    }

    private static func finite3(_ v: V3) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite }
    private static func finite4(_ v: V4) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite && v.w.isFinite }
    private static func worldOf(_ s: Shape, _ r: Mat3, _ q: V3) -> V3 { s.pos + r * (q * s.scale) }

    /// The path a shape draws, in the world; nil for solids that have none.
    public static func shapePolyline(_ s: Shape) -> Poly? {
        let r = rotation(s.rot)
        func toWorld(_ pts: [V3], _ closed: Bool) -> Poly? {
            let w = pts.map { worldOf(s, r, $0) }.filter(finite3)
            return w.count >= 2 ? Poly(pts: w, closed: closed) : nil
        }
        switch s.kind {
        case .Curve:
            let closed = Curve.settings(s.params).closed
            return toWorld(Curve.build(s.path, s.params).map { V3($0.x, $0.y, $0.z) }, closed)
        case .Sweep:
            return toWorld(s.path.filter(finite4).map { V3($0.x, $0.y, $0.z) }, false)
        case .Extrude, .Loft:
            return toWorld(s.outline.filter { $0.x.isFinite && $0.y.isFinite }.map { V3($0.x, $0.y, 0) }, true)
        case .Revolve:
            return toWorld(s.outline.filter { $0.x.isFinite && $0.y.isFinite }.map { V3(fmax2($0.x, 0), 0, $0.y) }, true)
        default:
            return nil
        }
    }

    /// The points a shape offers a geometry pattern, with the direction along the line at each.
    static func shapePoints(_ s: Shape) -> [(V3, V3?)] {
        let r = rotation(s.rot)
        var nodes: (pts: [V3], closed: Bool)?
        switch s.kind {
        case .Curve, .Sweep:
            nodes = (s.path.filter(finite4).map { worldOf(s, r, V3($0.x, $0.y, $0.z)) }, s.kind == .Curve && Curve.settings(s.params).closed)
        case .Extrude, .Loft:
            nodes = (s.outline.filter { $0.x.isFinite && $0.y.isFinite }.map { worldOf(s, r, V3($0.x, $0.y, 0)) }, true)
        case .Revolve:
            nodes = (s.outline.filter { $0.x.isFinite && $0.y.isFinite }.map { worldOf(s, r, V3(fmax2($0.x, 0), 0, $0.y)) }, true)
        default:
            break
        }
        if let (pts, closed) = nodes {
            let n = pts.count
            return (0..<n).map { i in
                let prev: V3? = i > 0 ? pts[i - 1] : (closed ? pts[n - 1] : nil)
                let next: V3? = i + 1 < n ? pts[i + 1] : (closed ? pts[0] : nil)
                let here = pts[i]
                var tangent: V3?
                if let a = prev, let b = next { tangent = b - a }
                else if let b = next { tangent = b - here }
                else if let a = prev { tangent = here - a }
                return (here, tangent.flatMap { len($0) > 1e-6 ? norm($0) : nil })
            }
        }
        if s.kind == .Box || s.kind == .Wedge {
            // the eight corners
            let h = V3(s.size.x * 0.5, s.size.y * 0.5, s.size.z * 0.5)
            return (0..<8).map { i in
                let q = V3(i & 1 == 0 ? -h.x : h.x, i & 2 == 0 ? -h.y : h.y, i & 4 == 0 ? -h.z : h.z)
                return (worldOf(s, r, q), nil)
            }
        }
        return [(s.pos, nil)]
    }

    /// A point and direction `d` mm from the start (clamped at the ends).
    static func along(_ poly: Poly, _ d: Float) -> (V3, V3) {
        let n = poly.pts.count
        var last = (V3(), V3(1, 0, 0))
        if n == 0 { return last }
        let segs = poly.closed ? n : n - 1
        var left = fmax2(d, 0)
        for i in 0..<segs {
            let a = poly.pts[i % n], b = poly.pts[(i + 1) % n]
            let l = len(b - a)
            let dir = l > 1e-9 ? (b - a) * (1 / l) : last.1
            last = (b, dir)
            if left <= l || i + 1 == segs {
                let t = l > 1e-9 ? clampf(left / l, 0, 1) : 0
                return (a + (b - a) * t, dir)
            }
            left -= l
        }
        return last
    }

    /// The length of the line.
    public static func polyLength(_ poly: Poly) -> Float {
        let n = poly.pts.count
        let segs = poly.closed ? n : max(n - 1, 0)
        var sum: Float = 0
        for i in 0..<segs { sum += len(poly.pts[(i + 1) % n] - poly.pts[i]) }
        return sum
    }

    /// The middle of a group's visible shapes.
    public static func centreOfShapes(_ shapes: [Shape]) -> V3 {
        let vis = shapes.filter(\.solid)
        if vis.isEmpty { return V3() }
        let n = Float(vis.count)
        var c = vis.reduce(V3()) { $0 + $1.pos }
        c = c * (1 / n)
        return finite3(c) ? c : V3()
    }

    private static func followedShape(_ uid: UInt32, _ scene: Scene) -> Shape? {
        scene.shapeByUid(uid).map { scene.groups[$0.group].shapes[$0.shape] }
    }

    /// The points and directions a pattern follows.
    public static func followPoints(_ src: Pattern.Source, _ scene: Scene) -> [Followed] {
        switch src {
        case let .shape(uid):
            guard let s = followedShape(uid, scene) else { return [] }
            let rot = rotation(s.rot)
            return shapePoints(s).map { (p: $0.0, tangent: $0.1, rot: rot) }
        case let .group(uid):
            guard let g = scene.groupByUid(uid) else { return [] }
            return scene.groups[g].shapes.filter(\.solid).map { (p: $0.pos, tangent: nil, rot: nil) }
        }
    }

    /// How many instances the pattern would make before the scene's limit.
    public static func naturalCount(_ p: Pattern, _ scene: Scene) -> Int {
        switch sanitized(p) {
        case let .mirror(axes, _):
            return 1 << axes.prefix(3).filter { $0 }.count
        case let .rect(counts, _):
            return counts.reduce(1, *)
        case let .circular(count, _, _, _, _):
            return count
        case let .path(source, count, even, step, _):
            guard let poly = followedShape(source, scene).flatMap(shapePolyline) else { return 0 }
            if even { return count }
            // (saturating like Rust's `as usize`)
            let q = (polyLength(poly) / fmax2(step, 0.1)).rounded(.down)
            let whole = q.isNaN ? 0 : Int(clampf(q, 0, 1.0e9))
            return min(whole + 1, count)
        case let .geometry(source, _):
            return followPoints(source, scene).count
        }
    }

    /// The instance that puts the middle `anchor` on `pt`, turned by `frame` about it.
    private static func placeAt(_ pt: V3, _ anchor: V3, _ frame: Mat3?) -> Inst {
        let m = frame ?? .identity
        return Inst(m: m, t: pt - m * anchor)
    }

    /// The instances of a pattern, at most `room`. Empty = nothing to follow.
    public static func generate(_ p: Pattern, _ scene: Scene, anchor: V3, room: Int) -> [Inst] {
        let room = min(max(room, 1), maxInstances)
        var out: [Inst] = []
        switch sanitized(p) {
        case let .mirror(axes, centre):
            let c = centre ? anchor : V3()
            let used = (0..<3).filter { $0 < axes.count && axes[$0] }
            for mask in 0..<(1 << used.count) {
                var m = Mat3.identity
                for (bit, a) in used.enumerated() where mask >> bit & 1 == 1 {
                    var row = m[a]
                    row[a] = -1
                    m[a] = row
                }
                out.append(.about(m, c))
            }
        case let .rect(counts, spacing):
            grid: for k in 0..<counts[2] {
                for j in 0..<counts[1] {
                    for i in 0..<counts[0] {
                        out.append(.moved(V3(spacing.x * Float(i), spacing.y * Float(j), spacing.z * Float(k))))
                        if out.count >= room { break grid }
                    }
                }
            }
        case let .circular(count, angle, axis, centre, rotate):
            let per = abs(angle) >= 359.5 ? angle / Float(count) : angle / Float(max(count - 1, 1))
            for k in 0..<min(count, room) {
                let m = axisTurn(axis, per * Float(k))
                if rotate {
                    out.append(.about(m, centre))
                } else {
                    // the group's middle goes round, the group keeps its direction
                    let moved = centre + m * (anchor - centre)
                    out.append(.moved(moved - anchor))
                }
            }
        case let .path(source, count, even, step, align):
            guard let poly = followedShape(source, scene).flatMap(shapePolyline) else { return out }
            let total = polyLength(poly)
            let n = min(count, room)
            var dists: [Float] = []
            if even {
                let gaps = max(poly.closed ? n : n - 1, 1)
                dists = (0..<n).map { total * Float($0) / Float(gaps) }
            } else {
                for k in 0..<n {
                    let d = step * Float(k)
                    if !(d <= total + 1e-3) { break }
                    dists.append(d)
                }
            }
            for d in dists {
                let (pt, tan) = along(poly, d)
                out.append(placeAt(pt, anchor, align ? frameAlong(tan) : nil))
            }
        case let .geometry(source, orient):
            for f in followPoints(source, scene).prefix(room) {
                out.append(placeAt(f.p, anchor, orient ? (f.tangent.map(frameAlong) ?? f.rot) : nil))
            }
        }
        out.removeAll { !$0.finite }
        // a mirror makes up to 8 at once: keep to the room
        if out.count > room { out.removeLast(out.count - room) }
        return out
    }

    /// The instances that draw one shape: its own pattern about its middle, or just itself.
    public static func shapeInstances(_ scene: Scene, _ gi: Int, _ si: Int, room: Int) -> [Inst] {
        guard scene.groups.indices.contains(gi), scene.groups[gi].shapes.indices.contains(si) else { return [] }
        let s = scene.groups[gi].shapes[si]
        var out = s.pattern.map { generate($0, scene, anchor: s.pos, room: room) } ?? []
        if out.isEmpty { out.append(.identity) }
        return out
    }

    /// The source group of a linked copy, following links a few steps (a loop ends it).
    public static func linkSource(_ scene: Scene, _ gi: Int) -> Int? {
        var at = gi
        for _ in 0..<4 {
            guard scene.groups.indices.contains(at), let uid = scene.groups[at].instanceOf, let next = scene.groupByUid(uid) else { return nil }
            if next == at { return nil }
            at = next
            if scene.groups[at].instanceOf == nil { return at }
        }
        return nil
    }

    private typealias Plan = (insts: [[Inst]], capped: Bool)

    /// The shape copies of a source group, planned once and shared by linked copies.
    private static func shapePlan(_ scene: Scene, _ src: Int, _ left: inout Int, _ plans: inout [Int: Plan]) -> Plan {
        if let plan = plans[src] { return plan }
        let g = scene.groups[src]
        var plan: Plan = ([], false)
        if g.shapes.contains(where: { $0.pattern != nil }) {
            plan.insts = Array(repeating: [], count: g.shapes.count)
            for (si, s) in g.shapes.enumerated() {
                guard let p = s.pattern, s.solid else { continue }
                let natural = max(naturalCount(p, scene), 1)
                let insts = shapeInstances(scene, src, si, room: max(left, 1))
                plan.capped = plan.capped || natural > insts.count
                left = max(left - insts.count, 0)
                plan.insts[si] = insts
            }
        }
        plans[src] = plan
        return plan
    }

    /// The groups to draw, in order. Hidden groups and copies without a source are left out.
    static func resolve(_ scene: Scene) -> [ResolvedGroup] {
        var left = maxInstances
        // shape copies cost shape slots, so they have the shape budget
        let shapeCount = scene.groups.reduce(0) { $0 + $1.shapes.count }
        var shapeLeft = min(max(maxShapes - shapeCount, 0), maxInstances)
        var plans: [Int: Plan] = [:]
        var out: [ResolvedGroup] = []
        // hiding a group hides everything nested in it
        var hiddenBelow: Int?
        for (gi, g) in scene.groups.enumerated() {
            if let d = hiddenBelow {
                if g.depth > d { continue }
                hiddenBelow = nil
            }
            if !g.visible {
                hiddenBelow = g.depth
                continue
            }
            let linked = g.instanceOf != nil
            var src = gi
            if linked {
                guard let s = linkSource(scene, gi) else { continue }
                src = s
            }
            let centre = centreOfShapes(scene.groups[src].shapes)
            let own: Inst? = linked ? g.xform.inst(centre) : nil
            let anchor = own.map { $0.apply(centre) } ?? centre
            if !linked && g.pattern == nil {
                let plan = shapePlan(scene, src, &shapeLeft, &plans)
                out.append(ResolvedGroup(gi: gi, src: src, insts: [], shapeInsts: plan.insts, linked: false, capped: plan.capped))
                continue
            }
            let natural = g.pattern.map { max(naturalCount($0, scene), 1) } ?? 1
            var insts = g.pattern.map { generate($0, scene, anchor: anchor, room: max(left, 1)) } ?? []
            if insts.isEmpty { insts.append(.identity) }
            let capped = natural > insts.count
            // a linked copy's own placement comes first, then the pattern's
            if let o = own { insts = insts.map { o.then($0) } }
            left = max(left - insts.count, 0)
            if !linked && insts.count == 1 && insts[0] == .identity { insts = [] }
            let plan = shapePlan(scene, src, &shapeLeft, &plans)
            out.append(ResolvedGroup(gi: gi, src: src, insts: insts, shapeInsts: plan.insts, linked: linked, capped: capped || plan.capped))
        }
        return out
    }
}

extension Scene {
    /// The groups to draw, in order, with their instances.
    public func resolved() -> [ResolvedGroup] { Patterns.resolve(self) }
    /// The group with this `uid` (0 is no group).
    public func groupByUid(_ uid: UInt32) -> Int? {
        uid == 0 ? nil : groups.firstIndex { $0.uid == uid }
    }
    /// The (group, shape) with this `uid` (0 is no shape).
    public func shapeByUid(_ uid: UInt32) -> (group: Int, shape: Int)? {
        if uid == 0 { return nil }
        for (gi, g) in groups.enumerated() {
            if let si = g.shapes.firstIndex(where: { $0.uid == uid }) { return (gi, si) }
        }
        return nil
    }
}
