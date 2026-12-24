// The handles around the selection, and the maths of every kind of drag. No UI here.
import Foundation
import CoreGraphics
import MeltCore
import simd

enum GizmoPart: Equatable {
    /// Up and down, turn about a world axis, pull one side, all sides at once.
    case lift, ring(Int), stretch(Int), scale
}

/// All handles stand outside the selection, so the clay itself is always free to be dragged.
struct Gizmo {
    let center: V3
    /// The directions it can be stretched in: the shape's own when one is selected.
    let axes: [V3]
    /// Half the size along `axes`.
    let half: V3
    /// The box around it in the world.
    let world: Box3
    let camera: Camera
    let size: CGSize
    /// World length of one screen point at the centre, so the handles keep their size.
    let unit: Float

    init?(editor: Editor, camera: Camera, size: CGSize) {
        let shapes = editor.selectedShapes
        guard let first = shapes.first else { return nil }
        world = ShapeGeometry.bounds(shapes)
        if shapes.count == 1 {
            let m = rotation(first.rot).transposed
            axes = [m.r0, m.r1, m.r2]
            center = ShapeGeometry.middle(first)
            half = ShapeGeometry.half(first)
        } else {
            axes = (0..<3).map(Gizmo.axis)
            center = world.center
            half = world.size * 0.5
        }
        self.camera = camera
        self.size = size
        unit = camera.unitsPerPoint(at: center, size: size)
    }
    static func axis(_ i: Int) -> V3 { var a = V3(); a[i] = 1; return a }
    private func at(_ p: V3) -> CGPoint? { camera.project(p, size: size) }

    // MARK: pulling a side

    /// Which of the two sides has the handle: the one that faces the viewer.
    func side(_ i: Int) -> Float { dot3(axes[i], camera.back) >= 0 ? 1 : -1 }
    /// The handle and the way it moves on screen. Pointing almost at the eye it cannot be pulled sensibly.
    func stretch(_ i: Int) -> (at: CGPoint, dir: CGPoint)? {
        let n = axes[i] * side(i)
        if abs(dot3(n, norm(center - camera.eye))) > 0.96 { return nil }
        let p = center + n * max(half[i] + unit * 13, unit * 36)
        guard let a = at(p), let b = at(p + n * (unit * 20)) else { return nil }
        let l = max(hypot(b.x - a.x, b.y - a.y), 0.001)
        return (a, CGPoint(x: (b.x - a.x) / l, y: (b.y - a.y) / l))
    }

    // MARK: up and down

    /// The arrow over the top.
    var lift: (from: CGPoint, to: CGPoint)? {
        if abs(camera.back.z) > 0.96 { return nil }
        let top = max(world.hi.z - center.z + unit * 13, unit * 36)
        guard let a = at(center + V3(0, 0, top + unit * 17)), let b = at(center + V3(0, 0, top + unit * 50)) else { return nil }
        return (a, b)
    }

    // MARK: turning

    func radius(_ i: Int) -> Float {
        let h = world.size * 0.5
        return max(hypot(h[(i + 1) % 3], h[(i + 2) % 3]) + unit * 17, unit * 58)
    }
    /// The point on the axis of turn `i` that lies in the plane of its arrow.
    func hub(_ i: Int) -> V3 {
        var h = center
        if !world.isEmpty { h[i] = i == 2 ? world.lo.z : world.center[i] }
        return h
    }
    /// A short arc about world axis `i`: over the two far edges for X and Y, at the near foot for Z.
    func arc(_ i: Int) -> [CGPoint] {
        let u = Gizmo.axis((i + 1) % 3), v = Gizmo.axis((i + 2) % 3), r = radius(i)
        var way: V3
        var middle = world.isEmpty ? center : world.center
        if i == 2 {
            way = V3(camera.back.x, camera.back.y, 0)
            way = len(way) < 0.05 ? V3(-camera.right.y, camera.right.x, 0) * -1 : norm(way)
            middle.z = world.lo.z
        } else {
            let flat = Gizmo.axis(1 - i)
            way = norm(flat * (dot3(flat, camera.back) < 0 ? 1 : -1) + V3(0, 0, 1))
        }
        let mid = atan2(dot3(way, v), dot3(way, u)), reach = min(unit * 24 / r, 0.6)
        return (0...12).compactMap { k in
            let t = mid + (Float(k) / 6 - 1) * reach
            return at(middle + (u * cos(t) + v * sin(t)) * r)
        }
    }

    // MARK: all sides at once

    /// Beyond the corner that is furthest up and to the right.
    var scaleHandle: CGPoint? {
        guard let c = at(center) else { return nil }
        var best: CGPoint?
        for k in 0..<8 {
            let s = V3(k & 1 == 0 ? -1 : 1, k & 2 == 0 ? -1 : 1, k & 4 == 0 ? -1 : 1) * half
            guard let p = at(center + axes[0] * s.x + axes[1] * s.y + axes[2] * s.z) else { return nil }
            if best == nil || p.x - p.y > best!.x - best!.y { best = p }
        }
        let p = best!, x = max(p.x + 13, c.x + 44), y = min(p.y - 13, c.y - 44)
        return CGPoint(x: x, y: y)
    }

    /// Which handle is under the pointer. Hit areas are larger than what is drawn.
    func hit(_ p: CGPoint) -> GizmoPart? {
        var best: (GizmoPart, CGFloat)?
        func consider(_ part: GizmoPart, _ d: CGFloat, _ limit: CGFloat) {
            if d < limit && d < (best?.1 ?? .greatestFiniteMagnitude) { best = (part, d) }
        }
        if let s = scaleHandle { consider(.scale, hypot(p.x - s.x, p.y - s.y), 16) }
        for i in 0..<3 { if let s = stretch(i) { consider(.stretch(i), hypot(p.x - s.at.x, p.y - s.at.y), 16) } }
        if let l = lift { consider(.lift, segmentDistance(p, l.from, l.to), 13) }
        for i in 0..<3 {
            let a = arc(i)
            for k in 1..<max(a.count, 1) { consider(.ring(i), segmentDistance(p, a[k - 1], a[k]), 12) }
        }
        return best?.0
    }
}

func segmentDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
    let ab = CGPoint(x: b.x - a.x, y: b.y - a.y)
    let l = ab.x * ab.x + ab.y * ab.y
    let t = l > 0 ? min(max(((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / l, 0), 1) : 0
    return hypot(p.x - a.x - ab.x * t, p.y - a.y - ab.y * t)
}

struct DragModifiers: Equatable {
    var shift = false
    var command = false
}

/// One drag from press to release: one undo step.
final class DragSession {
    enum Mode { case body(grab: V3, primary: UUID), part(GizmoPart) }

    private let editor: Editor
    private let camera: Camera
    private let size: CGSize
    private let start: CGPoint
    private let mode: Mode
    private var base: [Shape]
    private let primary: UUID
    private var vertical = false
    /// The point the pointer holds, where the drag (or its current up/down phase) began.
    private var anchor = V3()
    private var anchorScreen: CGPoint
    private let gizmo: Gizmo?
    private var turned: Float = 0
    private var lastAngle: Float = 0
    private(set) var label = ""

    init?(editor: Editor, camera: Camera, size: CGSize, start: CGPoint, mode: Mode) {
        self.editor = editor; self.camera = camera; self.size = size; self.start = start; self.mode = mode
        anchorScreen = start
        gizmo = Gizmo(editor: editor, camera: camera, size: size)
        base = editor.selectedShapes
        switch mode {
        case .body(let grab, let id):
            anchor = grab; primary = id
        case .part(let part):
            guard let first = base.first, let gizmo else { return nil }
            primary = first.id
            if case .ring(let i) = part { lastAngle = angle(start, axis: i, center: gizmo.hub(i)) }
        }
        if base.isEmpty { return nil }
        editor.beginGesture()
    }

    /// The handle being pulled; nil while the shape itself is carried.
    var part: GizmoPart? { if case .part(let p) = mode { return p } else { return nil } }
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

    func update(_ p: CGPoint, _ mods: DragModifiers) {
        switch mode {
        case .body: moveBody(p, mods)
        case .part(.lift): lift(p, mods)
        case .part(.stretch(let i)): stretch(i, p, mods)
        case .part(.ring(let i)): turn(i, p, mods)
        case .part(.scale): resize(p, mods)
        }
    }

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
        if !mods.command {
            let from = primaryBase.pos, to = from + d
            if vertical { d.z = to.z.rounded() - from.z }
            else { d.x = to.x.rounded() - from.x; d.y = to.y.rounded() - from.y }
        }
        move(by: d)
    }

    /// How far along a line through `origin` the pointer is.
    private func along(_ axis: V3, _ origin: V3, _ q: CGPoint) -> Float? {
        let r = camera.ray(q, size: size)
        let w = r.origin - origin, ad = dot3(axis, r.dir), k = 1 - ad * ad
        return k < 0.01 ? nil : (dot3(w, axis) - dot3(w, r.dir) * ad) / k
    }
    private func lift(_ p: CGPoint, _ mods: DragModifiers) {
        guard let gizmo, let a = along(V3(0, 0, 1), gizmo.center, start), let b = along(V3(0, 0, 1), gizmo.center, p) else { return }
        let from = primaryBase.pos.z
        move(by: V3(0, 0, mods.command ? b - a : (from + b - a).rounded() - from))
    }

    /// Pulls one side; the side opposite stays where it is.
    private func stretch(_ i: Int, _ p: CGPoint, _ mods: DragModifiers) {
        guard let gizmo else { return }
        let n = gizmo.axes[i] * gizmo.side(i), h = gizmo.half[i]
        guard h > 0.001, let a = along(n, gizmo.center, start), let b = along(n, gizmo.center, p) else { return }
        var long = max(h * 2 + b - a, 1)
        if !mods.command { long = max(long.rounded(), 1) }
        let fixed = gizmo.center - n * h, f = long / (h * 2)
        apply { ShapeGeometry.stretched($0, along: n, from: fixed, by: f) }
        label = "\(Str.extent(i)) \(mm(long)) mm"
    }

    private func angle(_ p: CGPoint, axis i: Int, center: V3) -> Float {
        let n = Gizmo.axis(i), r = camera.ray(p, size: size)
        if abs(dot3(r.dir, n)) > 0.15, let q = intersect(r, planeThrough: center, normal: n) {
            let v = q - center
            return degrees(atan2(dot3(v, Gizmo.axis((i + 2) % 3)), dot3(v, Gizmo.axis((i + 1) % 3))))
        }
        // the ring is edge-on: turn by how far the pointer travels along it
        let tangent = cross3(n, norm(camera.eye - center))
        let a = camera.project(center, size: size) ?? .zero
        let b = camera.project(center + norm(tangent) * camera.unitsPerPoint(at: center, size: size) * 100, size: size) ?? .zero
        let dir = V2(Float(b.x - a.x), Float(b.y - a.y))
        let l = max(simd_length(dir), 1)
        return degrees(simd_dot(V2(Float(p.x - a.x), Float(p.y - a.y)), dir / l) * camera.unitsPerPoint(at: center, size: size) / (gizmo?.radius(i) ?? 60))
    }

    private func turn(_ i: Int, _ p: CGPoint, _ mods: DragModifiers) {
        guard let gizmo else { return }
        let now = angle(p, axis: i, center: gizmo.hub(i))
        var step = now - lastAngle
        if step > 180 { step -= 360 }
        if step < -180 { step += 360 }
        lastAngle = now
        turned += step
        let a = mods.command ? turned : (turned / 15).rounded() * 15
        let m = axisRotation(i, a)
        apply { s in
            var t = s
            if a != 0 {
                let e = eulerAngles(m * rotation(s.rot))
                t.rot = V3((e.x * 100).rounded() / 100, (e.y * 100).rounded() / 100, (e.z * 100).rounded() / 100)
                t.pos = gizmo.center + m * (s.pos - gizmo.center)
            }
            return t
        }
        label = "\(mm(a))°"
    }

    private func resize(_ p: CGPoint, _ mods: DragModifiers) {
        guard let gizmo, let c = camera.project(gizmo.center, size: size) else { return }
        let d0 = max(hypot(start.x - c.x, start.y - c.y), 10)
        // the handle sits up and to the right: pulling that way grows, towards the centre shrinks
        let ux = (start.x - c.x) / d0, uy = (start.y - c.y) / d0
        let d = (p.x - c.x) * ux + (p.y - c.y) * uy
        var f = Float(max(d / d0, 0.05))
        let tall = gizmo.world.size.z
        if !mods.command && tall > 0.001 { f = max((tall * f).rounded(), 1) / tall }
        // it keeps standing where it stands
        let foot = V3(gizmo.world.center.x, gizmo.world.center.y, gizmo.world.lo.z)
        apply { s in
            var t = ShapeGeometry.scaled(s, by: f)
            t.pos = foot + (s.pos - foot) * f
            return t
        }
        let e = gizmo.half * 2 * f
        label = "\(mm(e.x)) × \(mm(e.y)) × \(mm(e.z)) mm"
    }
}
