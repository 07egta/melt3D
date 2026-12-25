// The handles on the selection, the same as in the Rust original (apps/meltcad/src/gizmo.rs), and the maths of
// every kind of drag. No UI here.
import Foundation
import CoreGraphics
import MeltCore
import simd

/// Every handle at once, or one kind at a time. The keys are the original's: Q A W E R.
enum GizmoTool: String, CaseIterable {
    case select = "q", all = "a", move = "w", turn = "e", size = "r"
    var moves: Bool { self == .all || self == .move }
    var sizes: Bool { self == .all || self == .size }
}

enum GizmoPart: Equatable {
    /// An arrow: moves along that axis, or stretches along it in the size tool.
    case axis(Int)
    /// The square for moving in the plane across that axis.
    case plane(Int)
    /// A curved arrow, or a whole ring in the turn tool.
    case arc(Int)
    /// The cube on a face of the box: `k / 2` is the shape's own axis, odd `k` is the + side.
    case face(Int)
    case middle
}

struct Gizmo {
    /// How long an arrow is on screen. Fingers need more room between the handles.
    static let arrow: CGFloat = Device.touch ? 104 : 78
    /// How near a pointer has to be.
    static let reach: CGFloat = 11
    let tool: GizmoTool
    let center: V3
    let at: CGPoint
    /// The way the arrows point: the world's axes, the shape's own in the size tool.
    let axes: [V3]
    /// The shape's own axes, and half its size along them.
    let local: [V3]
    let half: V3
    /// World length of an arrow, so that the handles keep their size on screen.
    let length: Float
    let ends: [CGPoint?]
    let planes: [[CGPoint]?]
    let arcs: [[CGPoint]]
    /// The box and the cubes on its faces: only one shape has them.
    let corners: [CGPoint?]
    let faces: [CGPoint?]

    init?(editor: Editor, camera: Camera, size: CGSize) {
        let shapes = editor.selectedShapes, tool = editor.tool, one = shapes.count == 1
        guard tool != .select, let first = shapes.first else { return nil }
        let center = one ? ShapeGeometry.middle(first) : shapes.reduce(V3()) { $0 + $1.pos } / Float(shapes.count)
        func at(_ p: V3) -> CGPoint? { camera.project(p, size: size) }
        guard let c = at(center) else { return nil }
        let world = (0..<3).map(Gizmo.axis), m = rotation(first.rot).transposed
        let local = one ? [m.r0, m.r1, m.r2] : world, half = one ? ShapeGeometry.half(first) : V3()
        let axes = tool == .size ? local : world, length = Float(Gizmo.arrow) * camera.unitsPerPoint(at: center, size: size)
        self.tool = tool; self.center = center; self.at = c; self.axes = axes; self.local = local; self.half = half; self.length = length
        ends = axes.map { at(center + $0 * length) }
        planes = (0..<3).map { i in
            if !tool.moves { return nil }
            let a = axes[(i + 1) % 3] * length, b = axes[(i + 2) % 3] * length
            let q = [(0.28, 0.28), (0.56, 0.28), (0.56, 0.56), (0.28, 0.56)].compactMap { at(center + a * Float($0.0) + b * Float($0.1)) }
            return q.count == 4 ? q : nil
        }
        arcs = (0..<3).map { i in
            guard tool == .turn || tool == .all else { return [] }
            let whole = tool == .turn, r = length * (whole ? 0.9 : 1.16), n = whole ? 56 : 20
            let from: Float = whole ? 0 : 0.22, to: Float = whole ? 2 * .pi : 1.36
            return (0...n).compactMap { k in
                let t = from + (to - from) * Float(k) / Float(n)
                return at(center + (world[(i + 1) % 3] * cos(t) + world[(i + 2) % 3] * sin(t)) * r)
            }
        }
        let boxed = one && tool.sizes
        corners = !boxed ? [] : (0..<8).map { k in
            let s = V3(k & 1 == 0 ? -1 : 1, k & 2 == 0 ? -1 : 1, k & 4 == 0 ? -1 : 1) * half
            return at(center + local[0] * s.x + local[1] * s.y + local[2] * s.z)
        }
        faces = !boxed ? [] : (0..<6).map { k in at(center + local[k / 2] * ((k % 2 == 1 ? 1 : -1) * half[k / 2])) }
    }
    static func axis(_ i: Int) -> V3 { var a = V3(); a[i] = 1; return a }

    /// Which handle is at a point. A finger, with a longer reach, takes what is right below it first, then what is near.
    func hit(_ p: CGPoint, reach: CGFloat = Gizmo.reach) -> GizmoPart? {
        for r in stride(from: Gizmo.reach, through: max(reach, Gizmo.reach), by: Gizmo.reach / 2) { if let part = hit(p, within: r) { return part } }
        return nil
    }
    /// Smaller things win over big ones.
    private func hit(_ p: CGPoint, within reach: CGFloat) -> GizmoPart? {
        func far(_ q: CGPoint) -> CGFloat { hypot(p.x - q.x, p.y - q.y) }
        // the middle does not grow: that is where a finger takes the shape itself
        if tool != .turn && far(at) < Gizmo.reach { return .middle }
        if let (k, f) = faces.enumerated().compactMap({ i, f in f.map { (i, far($0)) } }).min(by: { $0.1 < $1.1 }), f < reach { return .face(k) }
        for (i, q) in planes.enumerated() { if let q, inside(p, q) { return .plane(i) } }
        var best: (GizmoPart, CGFloat)?
        func consider(_ part: GizmoPart, _ d: CGFloat) { if d < reach && d < (best?.1 ?? .greatestFiniteMagnitude) { best = (part, d) } }
        for i in 0..<3 {
            if tool != .turn, let e = ends[i] { consider(.axis(i), segmentDistance(p, at, e)) }
            for k in 1..<max(arcs[i].count, 1) { consider(.arc(i), segmentDistance(p, arcs[i][k - 1], arcs[i][k])) }
        }
        return best?.0
    }
}

private func inside(_ p: CGPoint, _ q: [CGPoint]) -> Bool {
    var sign: CGFloat = 0
    for i in 0..<4 {
        let a = q[i], b = q[(i + 1) % 4], c = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
        if abs(c) > 1e-6 {
            let s: CGFloat = c > 0 ? 1 : -1
            if sign != 0 && s != sign { return false }
            sign = s
        }
    }
    return true
}

func segmentDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
    let ab = CGPoint(x: b.x - a.x, y: b.y - a.y)
    let l = ab.x * ab.x + ab.y * ab.y
    let t = l > 0 ? min(max(((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / l, 0), 1) : 0
    return hypot(p.x - a.x - ab.x * t, p.y - a.y - ab.y * t)
}

struct DragModifiers: Equatable {
    var shift = false
    /// Control or Command: whole millimetres, 15 degrees, steps of 0.05 in size.
    var snap = false
}

/// One drag from press to release: one undo step.
final class DragSession {
    enum Mode { case body(grab: V3, primary: UUID), part(GizmoPart, shift: Bool) }
    private enum Act { case body, along, across(Int), view, stretchAxis(Int), all, face(Int), turn(Int) }

    private let editor: Editor
    private let camera: Camera
    private let size: CGSize
    private let start: CGPoint
    private let act: Act
    private var base: [Shape]
    private let primary: UUID
    /// The handle being pulled; nil while the shape itself is carried.
    let part: GizmoPart?
    private(set) var label = ""

    // the shape itself in the hand
    private var vertical = false
    /// The point the pointer holds, where the drag (or its current up/down phase) began.
    private var anchor = V3()
    private var anchorScreen: CGPoint

    // a handle, as it was when the drag began
    private let center: V3
    private let axis: V3
    private let local: [V3]
    private let half: V3
    /// Which way the handle runs on screen, and how long that is in points.
    private var way = CGPoint(x: 1, y: 0)
    private var long: CGFloat = 60
    /// Screen directions of the shape's own axes, per point of an arrow.
    private let ways: [CGPoint]
    private let unit: Float
    /// Where along the axis or in the plane the pointer first was.
    private var from: Float = 0
    private var held = V3()
    private var lastAngle: Float = 0
    private var turned: Float = 0

    init?(editor: Editor, camera: Camera, size: CGSize, start: CGPoint, mode: Mode) {
        self.editor = editor; self.camera = camera; self.size = size; self.start = start
        anchorScreen = start
        base = editor.selectedShapes
        guard let first = base.first else { return nil }
        let g = Gizmo(editor: editor, camera: camera, size: size), ray = camera.ray(start, size: size)
        center = g?.center ?? V3(); local = g?.local ?? []; half = g?.half ?? V3()
        unit = camera.unitsPerPoint(at: center, size: size)
        switch mode {
        case .body(let grab, let id):
            anchor = grab; primary = id; part = nil; act = .body; axis = V3(); ways = []
        case .part(let p, let shift):
            guard let g else { return nil }
            primary = first.id; part = p
            switch p {
            case .plane(let i): act = .across(i)
            case .arc(let i): act = .turn(i)
            case .face(let k): act = .face(k)
            case .axis(let i): act = g.tool != .size ? .along : base.count == 1 ? .stretchAxis(i) : .all
            case .middle: act = g.tool == .size || (g.tool == .all && !shift) ? .all : .view
            }
            var n = 0
            switch p { case .axis(let i), .plane(let i), .arc(let i): n = i; default: break }
            axis = g.axes[n]
            let middle = g.at
            ways = g.local.map { d in
                camera.project(g.center + d * g.length, size: size).map { CGPoint(x: ($0.x - middle.x) / Gizmo.arrow, y: ($0.y - middle.y) / Gizmo.arrow) } ?? CGPoint(x: 1, y: 0)
            }
            let e = g.ends[n] ?? CGPoint(x: middle.x + 1, y: middle.y), l = hypot(e.x - middle.x, e.y - middle.y)
            if l > 0.001 { way = CGPoint(x: (e.x - middle.x) / l, y: (e.y - middle.y) / l) }
            long = max(l, 8)
            switch act {
            case .along: from = DragSession.nearest(ray, center, axis) ?? 0
            case .across(let i): held = DragSession.meet(ray, center, Gizmo.axis(i)) ?? center
            case .face(let k): long = max(g.faces[k].map { hypot($0.x - middle.x, $0.y - middle.y) } ?? 60, 14)
            case .turn(let i):
                if let q = DragSession.meet(ray, center, Gizmo.axis(i)) { lastAngle = DragSession.angle(q - center, i) }
                let a = g.arcs[i]
                if a.count > 1 {
                    long = max(a.reduce(0) { $0 + hypot($1.x - middle.x, $1.y - middle.y) } / CGFloat(a.count), 20)
                    let k = a.indices.min { hypot(a[$0].x - start.x, a[$0].y - start.y) < hypot(a[$1].x - start.x, a[$1].y - start.y) }!
                    let u = a[max(k - 1, 0)], v = a[min(k + 1, a.count - 1)], t = hypot(v.x - u.x, v.y - u.y)
                    if t > 0.001 { way = CGPoint(x: (v.x - u.x) / t, y: (v.y - u.y) / t) }
                }
            default: break
            }
        }
        editor.beginGesture()
    }

    func end() { editor.endGesture() }
    func cancel() { editor.cancelGesture() }

    private var primaryBase: Shape { base.first { $0.id == primary } ?? base[0] }
    private func apply(_ transform: (Shape) -> Shape) {
        var map: [UUID: Shape] = [:]
        for s in base { map[s.id] = transform(s) }
        editor.updateSelected { if let s = map[$0.id] { $0 = s } }
    }
    private func move(by delta: V3) {
        apply { var t = $0; t.pos += delta; return t }
        let p = primaryBase.pos + delta
        label = "X \(mm(p.x))  Y \(mm(p.y))  Z \(mm(p.z)) mm"
    }
    private func mm(_ v: Float) -> String {
        let r = (v * 10).rounded() / 10
        return r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)
    }

    // MARK: the maths of the original

    /// Where a ray meets a plane; nil when it only grazes it.
    private static func meet(_ r: Ray, _ c: V3, _ n: V3) -> V3? {
        let d = dot3(r.dir, n)
        if abs(d) < 0.04 { return nil }
        let t = dot3(c - r.origin, n) / d
        return t.isFinite && t > 0 ? r.origin + r.dir * t : nil
    }
    /// How far along the line through `c` it comes closest to the ray.
    private static func nearest(_ r: Ray, _ c: V3, _ a: V3) -> Float? {
        let w = r.origin - c, b = dot3(r.dir, a), k = 1 - b * b
        return k < 0.001 ? nil : (dot3(a, w) - b * dot3(r.dir, w)) / k
    }
    private static func angle(_ v: V3, _ i: Int) -> Float { atan2(v[(i + 2) % 3], v[(i + 1) % 3]) }
    /// A new scale from an old one, and what that is as a factor.
    private func factor(_ scale: Float, _ f: Float, _ snap: Bool) -> Float {
        let to = snap ? (scale * f / 0.05).rounded() * 0.05 : scale * f
        return min(max(to, 0.01), 100) / max(scale, 1e-6)
    }

    func update(_ p: CGPoint, _ mods: DragModifiers) {
        let dx = p.x - start.x, dy = p.y - start.y, pulled = Float((dx * way.x + dy * way.y) / long)
        let ray = camera.ray(p, size: size)
        func slide(_ d: V3) {
            let to = primaryBase.pos + d
            move(by: mods.snap ? to.rounded(.toNearestOrAwayFromZero) - primaryBase.pos : d)
        }
        switch act {
        case .body: moveBody(p, mods)
        case .along:
            let far = DragSession.nearest(ray, center, axis).map { $0 - from } ?? pulled * unit * Float(Gizmo.arrow)
            slide(axis * (mods.snap ? far.rounded() : far))
        case .across(let i):
            if let q = DragSession.meet(ray, center, Gizmo.axis(i)) { slide(q - held) }
        case .view: slide(camera.right * (Float(dx) * unit) + camera.up * (Float(-dy) * unit))
        case .turn(let i): turn(i, ray, pulled, mods.snap)
        case .stretchAxis(let i):
            // from the middle to both sides
            stretch(i, max(1 + pulled, 0.05), side: 0, mods.snap)
        case .face(let k):
            let side: Float = k % 2 == 1 ? 1 : -1, d = ways[k / 2]
            stretch(k / 2, max(1 + side * Float((dx * d.x + dy * d.y) / long), 0.05), side: side, mods.snap)
        case .all:
            var f = exp(Float(dx - dy) / 160)
            if case .axis = part { f = max(1 + pulled, 0.05) }
            grow(f, mods.snap)
        }
    }

    /// One direction only. The face across from the one that is pulled stays where it is.
    private func stretch(_ i: Int, _ f: Float, side: Float, _ snap: Bool) {
        let k = factor(base[0].scale[i], f, snap), n = local[i], fixed = center - n * (side * half[i])
        apply { ShapeGeometry.stretched($0, along: n, from: fixed, by: k) }
        label = "\(Str.extent(i)) \(mm(half[i] * 2 * k)) mm"
    }

    private func grow(_ f: Float, _ snap: Bool) {
        let k = factor(base[0].scale.x, f, snap)
        apply { s in
            var t = ShapeGeometry.scaled(s, by: k)
            t.pos = center + (s.pos - center) * k
            return t
        }
        let e = (base.count == 1 ? half * 2 : ShapeGeometry.bounds(base).size) * k
        label = "\(mm(e.x)) × \(mm(e.y)) × \(mm(e.z)) mm"
    }

    private func turn(_ i: Int, _ ray: Ray, _ pulled: Float, _ snap: Bool) {
        var a = degrees(pulled)
        if let q = DragSession.meet(ray, center, Gizmo.axis(i)) {
            let now = DragSession.angle(q - center, i)
            var step = now - lastAngle
            while step > .pi { step -= 2 * .pi }
            while step < -.pi { step += 2 * .pi }
            lastAngle = now
            turned += step
            a = degrees(turned)
        }
        if snap { a = (a / 15).rounded() * 15 }
        // about the world's axis, however the shape was turned before
        let m = axisRotation(i, a)
        apply { s in
            var t = s
            if a != 0 {
                let e = eulerAngles(m * rotation(s.rot))
                t.rot = V3((e.x * 100).rounded() / 100, (e.y * 100).rounded() / 100, (e.z * 100).rounded() / 100)
                t.pos = center + m * (s.pos - center)
            }
            return t
        }
        label = "\(mm(a))°"
    }

    // MARK: the shape itself in the hand

    /// Where the pointer is on the drag plane, relative to the anchor.
    private func planeDelta(_ p: CGPoint) -> V3? {
        let from = camera.ray(anchorScreen, size: size), to = camera.ray(p, size: size)
        let facing = norm(V3(camera.forward.x, camera.forward.y, 0))
        // seen almost edge-on the floor is useless: slide in the upright plane that faces the viewer
        let flat = !vertical && abs(camera.forward.z) > 0.12
        let normal = flat ? V3(0, 0, 1) : facing
        guard let a = intersect(from, planeThrough: anchor, normal: normal),
              let b = intersect(to, planeThrough: anchor, normal: normal) else { return nil }
        var d = b - a
        if vertical { d = V3(0, 0, d.z) } else { d.z = 0 }
        if len(d) > camera.distance * 20 { return nil }
        return d
    }

    private func moveBody(_ p: CGPoint, _ mods: DragModifiers) {
        if mods.shift != vertical {
            // switching between floor and height carries on from where things are now, without a jump
            let now = editor.shape(primary)?.pos ?? primaryBase.pos
            anchor += now - primaryBase.pos
            base = editor.selectedShapes
            vertical = mods.shift
            anchorScreen = p
        }
        guard var d = planeDelta(p) else { return }
        if mods.snap {
            let from = primaryBase.pos, to = from + d
            if vertical { d.z = to.z.rounded() - from.z }
            else { d.x = to.x.rounded() - from.x; d.y = to.y.rounded() - from.y }
        }
        move(by: d)
    }
}
