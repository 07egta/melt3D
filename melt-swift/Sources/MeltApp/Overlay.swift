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

    private mutating func head(_ tip: CGPoint, _ ux: CGFloat, _ uy: CGFloat, long: CGFloat, wide: CGFloat, _ c: V4) {
        let b = CGPoint(x: tip.x - ux * long, y: tip.y - uy * long)
        triangle(tip, CGPoint(x: b.x - uy * wide, y: b.y + ux * wide), CGPoint(x: b.x + uy * wide, y: b.y - ux * wide), c)
    }
    /// A line with a head at one or both ends, drawn over a light casing.
    private mutating func arrow(_ pts: [CGPoint], width: CGFloat, long: CGFloat, wide: CGFloat, both: Bool, _ c: V4) {
        guard pts.count > 1 else { return }
        let grow: CGFloat = 1.6
        for (g, color) in [(grow, V4(1, 1, 1, 1)), (0, c)] {
            var mid = pts
            func end(_ tip: CGPoint, _ before: CGPoint) -> CGPoint {
                let l = max(hypot(tip.x - before.x, tip.y - before.y), 0.001), ux = (tip.x - before.x) / l, uy = (tip.y - before.y) / l
                head(CGPoint(x: tip.x + ux * g * 1.7, y: tip.y + uy * g * 1.7), ux, uy, long: long + g * 2.6, wide: wide + g * 1.4, color)
                return CGPoint(x: tip.x - ux * long * 0.8, y: tip.y - uy * long * 0.8)
            }
            // the line stops inside the heads
            let last = pts.count - 1
            mid[last] = end(pts[last], pts[max(last - 2, 0)])
            if both { mid[0] = end(pts[0], pts[min(2, last)]) }
            for i in 1..<mid.count { line(mid[i - 1], mid[i], width: width + g * 2, color); disc(mid[i - 1], width / 2 + g, color) }
        }
    }

    /// `active`: the handle being pulled; the others step aside.
    mutating func gizmo(_ g: Gizmo, hover: GizmoPart?, active: GizmoPart?) {
        let colors = [V4(0.93, 0.27, 0.34, 1), V4(0.16, 0.66, 0.36, 1), V4(0.20, 0.46, 0.97, 1)], ink = V4(0.12, 0.11, 0.16, 1)
        func shown(_ p: GizmoPart) -> Bool { active == nil || active == p }
        for i in 0..<3 where shown(.ring(i)) {
            let on = hover == .ring(i) || active == .ring(i)
            arrow(g.arc(i), width: on ? 4 : 2.6, long: on ? 9 : 7.5, wide: on ? 6.5 : 5, both: true, on ? colors[i] : V4(0.50, 0.49, 0.58, 1))
        }
        if shown(.lift), let l = g.lift {
            let on = hover == .lift || active == .lift
            arrow([l.from, l.to], width: on ? 6 : 4.5, long: on ? 16 : 14, wide: on ? 10 : 8, both: false, on ? colors[2] : ink)
        }
        for i in 0..<3 where shown(.stretch(i)) {
            guard let s = g.stretch(i) else { continue }
            let on = hover == .stretch(i) || active == .stretch(i), k: CGFloat = on ? 14 : 11.5
            arrow([CGPoint(x: s.at.x - s.dir.x * k, y: s.at.y - s.dir.y * k), CGPoint(x: s.at.x + s.dir.x * k, y: s.at.y + s.dir.y * k)],
                  width: on ? 5 : 4, long: on ? 10 : 8.5, wide: on ? 8 : 6.5, both: true, colors[i])
        }
        if shown(.scale), let s = g.scaleHandle {
            let on = hover == .scale || active == .scale, r: CGFloat = on ? 12 : 10
            disc(s, r + 2, V4(1, 1, 1, 1)); disc(s, r, ink)
            // a small arrow both ways: pull to resize
            let k: CGFloat = 3
            line(CGPoint(x: s.x - k, y: s.y + k), CGPoint(x: s.x + k, y: s.y - k), width: 1.8, V4(1, 1, 1, 1))
            for e in [CGFloat(1), -1] {
                let t = CGPoint(x: s.x + k * e * 1.7, y: s.y - k * e * 1.7)
                triangle(t, CGPoint(x: t.x - 4.6 * e, y: t.y), CGPoint(x: t.x, y: t.y + 4.6 * e), V4(1, 1, 1, 1))
            }
        }
    }
    static func build(editor: Editor, camera: Camera, size: CGSize, hover: GizmoPart?, active: GizmoPart? = nil, moving: Bool = false) -> [OverlayVertex] {
        var o = OverlayBuilder()
        o.outlines(editor: editor, camera: camera, size: size)
        // nothing in the way while the shape itself is carried
        if !moving, let g = Gizmo(editor: editor, camera: camera, size: size) { o.gizmo(g, hover: hover, active: active) }
        return o.out
    }
}
