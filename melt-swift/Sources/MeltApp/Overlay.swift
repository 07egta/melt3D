// Flat drawing over the 3D picture: ghost outlines of shapes and the gizmo. Follows the pointer every frame.
import Foundation
import CoreGraphics
import MeltCore
import simd

struct OverlayBuilder {
    var out: [OverlayVertex] = []

    private func v(_ p: CGPoint, _ c: V4) -> OverlayVertex { OverlayVertex(pos: V2(Float(p.x), Float(p.y)), color: c) }
    mutating func triangle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ color: V4) { out += [v(a, color), v(b, color), v(c, color)] }
    mutating func line(_ a: CGPoint, _ b: CGPoint, width: CGFloat, _ color: V4) {
        let dx = b.x - a.x, dy = b.y - a.y, l = max(hypot(dx, dy), 0.001)
        let n = CGPoint(x: -dy / l * width / 2, y: dx / l * width / 2)
        let p = CGPoint(x: a.x + n.x, y: a.y + n.y), q = CGPoint(x: a.x - n.x, y: a.y - n.y)
        let r = CGPoint(x: b.x - n.x, y: b.y - n.y), s = CGPoint(x: b.x + n.x, y: b.y + n.y)
        triangle(p, q, r, color); triangle(p, r, s, color)
    }
    mutating func disc(_ c: CGPoint, _ radius: CGFloat, _ color: V4) {
        var last = CGPoint(x: c.x + radius, y: c.y)
        for i in 1...28 {
            let a = CGFloat(i) / 28 * 2 * .pi
            let p = CGPoint(x: c.x + cos(a) * radius, y: c.y + sin(a) * radius)
            triangle(c, last, p, color); last = p
        }
    }

    /// Cutters have no surface of their own, so they are shown as fine lines.
    mutating func outlines(editor: Editor, camera: Camera, size: CGSize) {
        for (s, visible) in editor.scene.groups.flatMap({ g in g.shapes.map { ($0, g.visible) } }) where s.op == .Subtract && s.visible && visible {
            let selected = editor.selection.contains(s.id)
            let color = selected ? V4(0.97, 0.34, 0.18, 0.95) : V4(0.45, 0.30, 0.45, 0.42)
            for poly in ShapeGeometry.outline(s) {
                let pts = poly.map { camera.project($0, size: size) }
                for i in 1..<pts.count {
                    guard let a = pts[i - 1], let b = pts[i] else { continue }
                    line(a, b, width: selected ? 1.8 : 1.2, color)
                }
            }
        }
    }

    private mutating func fill(_ q: [CGPoint], _ c: V4) { for i in 1..<(q.count - 1) { triangle(q[0], q[i], q[i + 1], c) } }
    private mutating func path(_ pts: [CGPoint], width: CGFloat, _ c: V4) {
        for i in 1..<pts.count { line(pts[i - 1], pts[i], width: width, c); if i > 1 { disc(pts[i - 1], width / 2, c) } }
    }
    /// The point of an arrow that ends at `e` coming from `b`.
    private mutating func head(_ e: CGPoint, from b: CGPoint, long: CGFloat, grow g: CGFloat, _ c: V4) {
        let l = max(hypot(e.x - b.x, e.y - b.y), 0.001), x = (e.x - b.x) / l, y = (e.y - b.y) / l, w = 6.5 + g * 1.6
        fill([CGPoint(x: e.x + x * (long + g * 2.4), y: e.y + y * (long + g * 2.4)), CGPoint(x: e.x - y * w - x * g, y: e.y + x * w - y * g), CGPoint(x: e.x + y * w - x * g, y: e.y - x * w - y * g)], c)
    }
    private mutating func square(_ c: CGPoint, _ r: CGFloat, round: CGFloat, _ color: V4) {
        var q: [CGPoint] = []
        for k in 0..<4 {
            let sx: CGFloat = k == 0 || k == 3 ? 1 : -1, sy: CGFloat = k < 2 ? 1 : -1
            for j in 0...4 {
                let a = (CGFloat(k) + CGFloat(j) / 4) * .pi / 2
                q.append(CGPoint(x: c.x + sx * (r - round) + cos(a) * round, y: c.y + sy * (r - round) + sin(a) * round))
            }
        }
        fill(q, color)
    }

    /// The handles as the original draws them. What is under the pointer turns white; on a light backdrop, where
    /// white would not be seen, it gets a dark edge, and the lines of the box are dark.
    mutating func gizmo(_ g: Gizmo, active: GizmoPart?, light: Bool) {
        let axis = [V4(232, 84, 84, 255) / 255, V4(110, 200, 100, 255) / 255, V4(80, 140, 240, 255) / 255]
        let white = V4(1, 1, 1, 1), edge = V4(0.17, 0.16, 0.22, 1)
        // once with a dark edge below when it has to stand out from a light ground, then the thing itself
        func layers(_ on: Bool, _ i: Int) -> [(CGFloat, V4)] { !on ? [(0, axis[i])] : light ? [(1.2, edge), (0, white)] : [(0, white)] }
        for a in 0..<g.corners.count {
            for bit in 0..<3 where a & (1 << bit) == 0 {
                if let p = g.corners[a], let q = g.corners[a | (1 << bit)] { line(p, q, width: 1, light ? V4(edge.x, edge.y, edge.z, 0.42) : V4(1, 1, 1, 70 / 255)) }
            }
        }
        for (i, q) in g.planes.enumerated() {
            guard let q else { continue }
            let on = active == .plane(i)
            fill(q, V4(axis[i].x, axis[i].y, axis[i].z, on ? 0.75 : 0.38))
            for (grow, c) in layers(on, i) { path(q + [q[0]], width: 1.5 + grow * 2, c) }
        }
        for (i, a) in g.arcs.enumerated() where a.count > 1 {
            let on = active == .arc(i)
            for (grow, c) in layers(on, i) {
                path(a, width: (on ? 5 : 3.5) + grow * 2, c)
                if g.tool == .all {
                    head(a[a.count - 1], from: a[a.count - 2], long: 11, grow: grow, c)
                    head(a[0], from: a[1], long: 11, grow: grow, c)
                }
            }
        }
        for (i, e) in g.ends.enumerated() where g.tool != .turn {
            guard let e else { continue }
            let on = active == .axis(i)
            for (grow, c) in layers(on, i) {
                line(g.at, e, width: (on ? 3.5 : 2.5) + grow * 2, c)
                if g.tool == .size { square(e, 5.5 + grow, round: 2, c) } else { head(e, from: g.at, long: 15, grow: grow, c) }
            }
        }
        for (k, f) in g.faces.enumerated() {
            guard let f else { continue }
            let on = active == .face(k), r: CGFloat = on ? 6.5 : 5
            square(f, r + 1.2, round: 3.2, V4(0, 0, 0, 150 / 255))
            square(f, r, round: 2, on ? white : axis[k / 2])
        }
        if g.tool != .turn {
            let on = active == .middle
            disc(g.at, on ? 8.75 : 7.55, V4(0, 0, 0, 120 / 255))
            disc(g.at, on ? 7.5 : 6, on ? white : V4(232 / 255, 232 / 255, 232 / 255, 1))
        }
    }
    static func build(editor: Editor, camera: Camera, size: CGSize, env: MeltCore.Environment, active: GizmoPart? = nil) -> [OverlayVertex] {
        var o = OverlayBuilder()
        o.outlines(editor: editor, camera: camera, size: size)
        if let g = Gizmo(editor: editor, camera: camera, size: size) { o.gizmo(g, active: active, light: dot3(env.backdrop, V3(0.3, 0.59, 0.11)) > 0.5) }
        return o.out
    }
}
