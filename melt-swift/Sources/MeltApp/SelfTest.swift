// Checks of the editing logic that need no window.
import Foundation
import CoreGraphics
import MeltCore
import simd

enum SelfTest {
    static var failures = 0
    static var checks = 0
    static func check(_ ok: Bool, _ what: String) {
        checks += 1
        if !ok { failures += 1; print("FAIL: \(what)") }
    }

    static func run() -> Bool {
        let size = CGSize(width: 900, height: 700)
        dragFollowsPointer(size)
        gizmoDrags(size)
        history()
        adding()
        mirroring()
        copying()
        languages()
        files()
        picking(size)
        camera(size)
        fingers()
        preview()
        print("\(checks - failures)/\(checks) checks passed")
        return failures == 0
    }

    static func box(_ pos: V3 = V3(0, 0, 15)) -> (Editor, UUID) {
        var scene = Editor.emptyScene()
        var s = Shape(.Box, pos: pos); s.blend = 0
        scene.groups[0].shapes = [s]
        let e = Editor(scene)
        e.select([s.id])
        return (e, s.id)
    }
    /// English until somebody chooses, on a Japanese Mac too; and nothing Japanese is left in it.
    static func languages() {
        check(Language.first(of: []) == .en, "the app starts in English")
        check(Language.first(of: ["xx"]) == .en, "an unknown language is English")
        for l in Language.allCases { check(Language.first(of: [l.rawValue]) == l, "\(l.name) is remembered") }
        let before = Str.language
        defer { Str.language = before }
        guard let folder = Library.folder() else { return }
        let items = Library.load(folder)
        Str.language = .ja
        check(items.allSatisfy { $0.placed.name == $0.name && $0.placed.shapes.map(\.name) == $0.group.shapes.map(\.name) }, "in Japanese every model keeps its names")
        Str.language = .en
        for i in items {
            let g = i.placed
            check(([g.name] + g.shapes.map { Str.shown($0) }).allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isASCII) }, "\(i.name) is in English: \(g.name)")
        }
        let left = Set(items.map { Str.category($0.category) }).filter { !$0.allSatisfy(\.isASCII) }
        check(left.isEmpty, "every category is in English \(left)")
    }
    static func near(_ a: CGPoint, _ b: CGPoint, _ tol: CGFloat) -> Bool { hypot(a.x - b.x, a.y - b.y) <= tol }

    static func dragFollowsPointer(_ size: CGSize) {
        for (yaw, pitch) in [(0.0, 0.5), (1.3, 0.2), (-2.4, 1.2), (3.0, -0.6), (0.7, 1.53), (0.4, 0.02)] as [(Float, Float)] {
            for shift in [false, true] {
                let (e, id) = box()
                let cam = Camera(yaw: yaw, pitch: pitch)
                let grab = V3(5, -4, 27)
                guard let from = cam.project(grab, size: size),
                      let drag = DragSession(editor: e, camera: cam, size: size, start: from, mode: .body(grab: grab, primary: id)) else {
                    check(false, "drag starts"); continue
                }
                let to = CGPoint(x: from.x + 37, y: from.y - 23)
                let before = e.shape(id)!.pos
                // the first move switches to the vertical plane from where the pointer is
                drag.update(from, DragModifiers(shift: shift))
                check(len(e.shape(id)!.pos - before) < 0.01, "no jump at start (yaw \(yaw) pitch \(pitch) shift \(shift))")
                drag.update(to, DragModifiers(shift: shift))
                let delta = e.shape(id)!.pos - before
                let now = cam.project(grab + delta, size: size)!
                let flat = !shift && abs(cam.forward.z) > 0.12
                if flat {
                    check(near(now, to, 0.5), "grabbed point stays under pointer (yaw \(yaw) pitch \(pitch))")
                    check(abs(delta.z) < 1e-4, "floor drag keeps height")
                } else if shift {
                    check(abs(delta.x) < 1e-4 && abs(delta.y) < 1e-4, "shift drag is vertical only")
                    if abs(pitch) < 0.7 { check(abs(now.y - to.y) < 4, "height follows pointer (yaw \(yaw) pitch \(pitch))") }
                }
                drag.update(to, DragModifiers(shift: shift, snap: true))
                let p = e.shape(id)!.pos
                if shift { check(p.z == p.z.rounded(), "height snaps to whole mm") }
                else { check(p.x == p.x.rounded() && p.y == p.y.rounded(), "position snaps to whole mm") }
                drag.end()
                check(e.undoStack.count <= 1, "one drag is one undo step")
            }
        }
    }

    /// Pulls one handle by some points and gives the shape back.
    static func pull(_ part: GizmoPart, by d: CGPoint, tool: GizmoTool = .all, rot: V3 = V3(), snap: Bool = false, shift: Bool = false,
                     _ cam: Camera, _ size: CGSize, _ also: (Editor, UUID) -> Void = { _, _ in }) -> (before: Shape, after: Shape, g: Gizmo) {
        let (e, id) = box()
        e.update([id]) { $0.rot = rot }
        also(e, id)
        e.tool = tool
        let undo = e.undoStack.count, before = e.shape(id)!, g = Gizmo(editor: e, camera: cam, size: size)!
        // a place on that handle where it is the one that is hit
        let along = { (a: CGPoint, b: CGPoint) in stride(from: CGFloat(1), to: 0.1, by: -0.02).map { CGPoint(x: a.x + (b.x - a.x) * $0, y: a.y + (b.y - a.y) * $0) } }
        var places: [CGPoint] = []
        switch part {
        case .axis(let i): places = g.ends[i].map { along(g.at, $0) } ?? []
        case .plane(let i): places = g.planes[i].map { q in [CGPoint(x: (q[0].x + q[2].x) / 2, y: (q[0].y + q[2].y) / 2)] } ?? []
        case .arc(let i): places = g.arcs[i]
        case .face(let k): places = [g.faces[k]].compactMap { $0 }
        case .middle: places = [g.at]
        }
        guard let start = places.first(where: { g.hit($0) == part }) else { check(false, "\(part) can be reached in \(tool)"); return (before, before, g) }
        let drag = DragSession(editor: e, camera: cam, size: size, start: start, mode: .part(part, shift: shift))!
        drag.update(start, DragModifiers())
        let still = e.shape(id)!
        check(len(still.pos - before.pos) + len(still.scale - before.scale) + len(still.size - before.size) + len(still.rot - before.rot) < 0.01, "no jump when \(part) is grabbed")
        for n in 1...10 { drag.update(CGPoint(x: start.x + d.x * CGFloat(n) / 10, y: start.y + d.y * CGFloat(n) / 10), DragModifiers(shift: shift, snap: snap)) }
        drag.end()
        if d != .zero { check(e.undoStack.count == undo + 1, "one pull of \(part) is one step") }
        return (before, e.shape(id)!, g)
    }

    static func gizmoDrags(_ size: CGSize) {
        let cam = Camera(yaw: 0.7, pitch: 0.55)
        for i in 0..<3 {
            let j = (i + 1) % 3, k = (i + 2) % 3
            // an arrow: that way only, and the point held stays under the pointer
            var r = pull(.axis(i), by: CGPoint(x: 30, y: -24), cam, size)
            var d = r.after.pos - r.before.pos
            check(abs(d[i]) > 3 && abs(d[j]) < 1e-3 && abs(d[k]) < 1e-3 && r.after.size == r.before.size, "arrow \(i) moves that way only (\(d))")
            r = pull(.axis(i), by: CGPoint(x: 30, y: -24), snap: true, cam, size)
            check(r.after.pos == r.after.pos.rounded(.toNearestOrAwayFromZero), "whole millimetres with Ctrl (\(r.after.pos))")
            // a square: in its plane only
            r = pull(.plane(i), by: CGPoint(x: 26, y: 14), cam, size)
            d = r.after.pos - r.before.pos
            check(abs(d[i]) < 1e-3 && abs(d[j]) + abs(d[k]) > 3, "square \(i) moves in its plane (\(d))")
            // the cubes: one side grows, the one across from it stays
            for side in 0..<2 {
                let part = GizmoPart.face(i * 2 + side), sign: Float = side == 1 ? 1 : -1
                for rot in [V3(), V3(20, 0, 35)] {
                    let g = pull(part, by: .zero, rot: rot, cam, size).g, at = g.faces[i * 2 + side]!, l = max(hypot(at.x - g.at.x, at.y - g.at.y), 1)
                    let way = CGPoint(x: (at.x - g.at.x) / l * 30, y: (at.y - g.at.y) / l * 30)
                    r = pull(part, by: way, rot: rot, cam, size)
                    let was = ShapeGeometry.half(r.before), now = ShapeGeometry.half(r.after)
                    check(now[i] > was[i] + 1 && abs(now[j] - was[j]) < 1e-3 && abs(now[k] - was[k]) < 1e-3, "\(part) stretches one way (\(was) to \(now))")
                    let far = r.before.pos - g.local[i] * (sign * was[i]), then = r.after.pos - g.local[i] * (sign * now[i])
                    check(len(far - then) < 0.001, "the face across from \(part) stays (\(len(far - then)))")
                }
            }
            // a curved arrow and a ring: about the world's axis, also when it was turned before
            for tool in [GizmoTool.all, .turn] {
                r = pull(.arc(i), by: CGPoint(x: 24, y: 30), tool: tool, rot: V3(20, 30, 40), cam, size)
                let m = rotation(r.after.rot) * rotation(r.before.rot).transposed, rows = [m.r0, m.r1, m.r2]
                check(abs(rows[i][i] - 1) < 0.001 && rows[j][j] < 0.995, "\(tool): arc \(i) turns about the world's axis (\(rows[i]), \(rows[j]))")
                check(len(r.after.pos - r.before.pos) < 0.001, "it turns where it stands")
            }
            r = pull(.arc(i), by: CGPoint(x: 24, y: 30), snap: true, cam, size)
            check(abs(r.after.rot[i] / 15 - (r.after.rot[i] / 15).rounded()) < 0.001 && r.after.rot[i] != 0, "steps of 15 degrees with Ctrl (\(r.after.rot))")
            // the size tool: an arrow stretches to both sides
            r = pull(.axis(i), by: CGPoint(x: (r.g.ends[i]!.x - r.g.at.x) / 2, y: (r.g.ends[i]!.y - r.g.at.y) / 2), tool: .size, cam, size)
            let f = ShapeGeometry.half(r.after) / ShapeGeometry.half(r.before)
            check(abs(f[i] - 1.5) < 0.01 && abs(f[j] - 1) < 1e-3 && abs(f[k] - 1) < 1e-3 && len(r.after.pos - r.before.pos) < 0.001, "size arrow \(i) stretches about the middle (\(f))")
        }
        // the middle: bigger to the upper right by the original's rule, about its own middle; with Shift it moves
        var r = pull(.middle, by: CGPoint(x: 50, y: -40), cam, size)
        let grown = exp(Float(90) / 160)
        check(len(r.after.size / r.before.size - V3(repeating: grown)) < 0.001 && r.after.pos == r.before.pos, "the middle grows all sides (\(r.after.size))")
        r = pull(.middle, by: CGPoint(x: 50, y: -40), snap: true, cam, size)
        check(abs(r.after.size.x / r.before.size.x - 1.75) < 0.001, "steps of 0.05 with Ctrl (\(r.after.size.x))")
        r = pull(.middle, by: CGPoint(x: 50, y: -40), shift: true, cam, size)
        check(r.after.size == r.before.size && abs(dot3(r.after.pos - r.before.pos, cam.forward)) < 0.01 && len(r.after.pos - r.before.pos) > 5, "with Shift it moves in the plane of the picture")
        // each tool shows its own handles
        do {
            let (e, _) = box()
            func shown(_ t: GizmoTool) -> Gizmo? { e.tool = t; return Gizmo(editor: e, camera: cam, size: size) }
            check(shown(.select) == nil, "no handles in the select tool")
            let m = shown(.move)!, t = shown(.turn)!, s = shown(.size)!, a = shown(.all)!
            check(m.faces.isEmpty && m.arcs.allSatisfy(\.isEmpty) && m.planes.allSatisfy { $0 != nil }, "the move tool has arrows and squares")
            check(t.faces.isEmpty && t.arcs.allSatisfy { $0.count == 57 } && t.hit(t.at) == nil, "the turn tool has three rings")
            check(s.faces.count == 6 && s.arcs.allSatisfy(\.isEmpty) && s.planes.allSatisfy { $0 == nil }, "the size tool has cubes")
            check(a.faces.count == 6 && a.arcs.allSatisfy { $0.count == 21 } && a.planes.allSatisfy { $0 != nil } && a.corners.count == 8, "everything at once")
            check(a.ends.allSatisfy { hypot($0!.x - a.at.x, $0!.y - a.at.y) < 100 }, "an arrow is about 78 points long")
        }
        // several shapes: no box, and they turn and grow about their middle
        do {
            var scene = Editor.emptyScene()
            var p = Shape(.Box, pos: V3(-20, 0, 15)), q = Shape(.Sphere, pos: V3(20, 0, 15))
            p.blend = 0; q.blend = 0
            scene.groups[0].shapes = [p, q]
            let e = Editor(scene); e.select([p.id, q.id])
            let g = Gizmo(editor: e, camera: cam, size: size)!
            check(g.faces.isEmpty && len(g.center - V3(0, 0, 15)) < 0.001 && g.hit(g.at) == .middle, "several shapes have no cubes, and one middle")
            let grow = DragSession(editor: e, camera: cam, size: size, start: g.at, mode: .part(.middle, shift: false))!
            grow.update(CGPoint(x: g.at.x + 160 * CGFloat(log(2.0)), y: g.at.y), DragModifiers()); grow.end()
            check(len(e.shape(p.id)!.pos - V3(-40, 0, 15)) < 0.01 && len(e.shape(q.id)!.pos - V3(40, 0, 15)) < 0.01, "they grow about their middle (\(e.shape(p.id)!.pos))")
        }
        for rot in [V3(30, 40, 50), V3(10, 90, 0), V3(-120, -90, 33), V3(170, 5, -170)] {
            let a = rotation(rot), b = rotation(eulerAngles(a))
            check(len(a.r0 - b.r0) + len(a.r1 - b.r1) + len(a.r2 - b.r2) < 0.01, "angles survive the round trip \(rot)")
        }
        for k in Kind.addable {
            let s = Shape(k, pos: V3(0, 0, 20)), h = ShapeGeometry.half(s)
            for i in 0..<3 {
                var f = V3(repeating: 1); f[i] = 1.5
                let t = ShapeGeometry.half(ShapeGeometry.stretched(s, f))
                check(abs(t[i] - h[i] * 1.5) < 0.02 * h[i] && abs(t[(i + 1) % 3] - h[(i + 1) % 3]) < 0.01, "\(k) gets longer in direction \(i) (\(h) to \(t))")
            }
        }
        var a = Shape(.Box, pos: V3(-20, 0, 15)), b = Shape(.Box, pos: V3(20, 0, 15))
        a.size = V3(20, 20, 30); b.size = V3(10, 30, 30); b.rot = V3(0, 0, 90)
        let far = [a, b].map { ShapeGeometry.stretched($0, along: V3(1, 0, 0), from: V3(-30, 0, 0), by: 2) }
        check(far[0].size == V3(40, 20, 30) && abs(far[0].pos.x + 10) < 0.001 && abs(far[1].size.y - 60) < 0.01 && abs(far[1].pos.x - 70) < 0.001, "a model stretches as a whole (\(far.map(\.size)))")
    }

    static func history() {
        let (e, id) = box()
        e.beginGesture()
        for i in 1...20 { e.update([id]) { $0.pos.x = Float(i) } }
        e.endGesture()
        check(e.undoStack.count == 1, "a slider gesture is one step")
        e.undo()
        check(e.shape(id)!.pos.x == 0 && e.selection == [id], "undo restores value and selection")
        e.redo()
        check(e.shape(id)!.pos.x == 20, "redo")
        e.duplicate(right: V3(1, 0, 0))
        check(e.allShapes.count == 2 && e.selection.count == 1 && !e.selection.contains(id), "duplicate selects the copy")
        check(e.selectedShapes.first?.pos.x == 30, "the copy stands beside")
        e.selectAll()
        e.delete()
        check(e.allShapes.isEmpty && e.selection.isEmpty, "delete")
        e.undo()
        check(e.allShapes.count == 2 && e.selection.count == 2, "undo delete restores selection")
        let steps = e.undoStack.count
        e.beginGesture(); e.endGesture()
        check(e.undoStack.count == steps, "a gesture without change adds no step")
        e.nudge(V3(0, 10, 0))
        check(e.undoStack.count == steps + 1, "nudge is one step")
        e.toggleHidden()
        check(e.allShapes.allSatisfy { !$0.visible }, "hide")
        e.toggleHidden()
        check(e.allShapes.allSatisfy(\.visible), "show")
    }

    static func adding() {
        let e = Editor(Editor.emptyScene())
        for k in Kind.addable {
            guard let id = e.add(k, target: V3(3, 4, 15), right: V3(1, 0, 0)), let s = e.shape(id) else { check(false, "add \(k)"); continue }
            check(abs(ShapeGeometry.bounds(s).lo.z) < 0.01, "\(k) stands on the ground")
            check(e.selection == [id], "added shape is selected")
        }
        let two = Editor(Editor.emptyScene())
        let a = two.add(.Sphere, target: V3(), right: V3(1, 0, 0))!
        let b = two.add(.Sphere, target: V3(), right: V3(1, 0, 0))!
        let d = len(two.shape(a)!.pos - two.shape(b)!.pos)
        check(d > 5 && d < 40, "second shape overlaps the first, beside it (\(d))")
        check(two.shape(a)!.material.color != two.shape(b)!.material.color, "fresh colour")
        if let folder = Library.folder(), let item = Library.load(folder).first {
            let l = Editor(Editor.emptyScene())
            l.insert(item.group, target: V3())
            l.insert(item.group, target: V3())
            check(l.allShapes.count == item.group.shapes.count * 2, "library insert")
            // by the surface itself, not by the boxes
            var floating: [String] = [], loose: [String] = []
            for item in Library.load(folder) {
                let e = Editor(Editor.emptyScene())
                e.insert(item.group, target: V3())
                guard let m = PreviewMesh.build(e.scene, cells: 70, threads: 4), !m.box.isEmpty else { floating.append(item.name + " (nothing)"); continue }
                let box = ShapeGeometry.solid(e.allShapes), slack = max(len(box.size) * 0.01, 0.5)
                if abs(m.box.lo.z) > slack { floating.append(String(format: "%@ %.1f of %.0f", item.name, m.box.lo.z, box.size.z)) }
                if abs(box.hi.z - m.box.hi.z) > slack * 2 { loose.append(String(format: "%@ %.1f/%.1f", item.name, box.hi.z, m.box.hi.z)) }
            }
            check(floating.isEmpty, "every library model touches the ground: \(floating.count) do not, \(floating.prefix(60).joined(separator: ", "))")
            print("note: \(loose.count) library models are lower or higher than their box: \(loose.prefix(12).joined(separator: ", "))")
            let uids = l.allShapes.map(\.uid).filter { $0 != 0 }
            check(Set(uids).count == uids.count, "file ids stay unique")
        } else {
            print("note: library not found, its checks were skipped (set MELT_LIBRARY)")
        }
    }

    /// A mirrored shape must have the surface that a mirror shows, whatever its kind, turn and stretch.
    static func mirroring() {
        var some: [Shape] = Kind.addable.map { Shape($0, pos: V3(12, -7, 20)) }
        // at a bend of its path a swept shape belongs to either side by a rounding error, so this one has none
        for i in some.indices where some[i].kind == .Sweep { some[i].path = [V4(-30, 0, 0, 1), V4(20, 8, 25, 1.4)] }
        var odd = Shape(.PrismN); odd.params.x = 5; some.append(odd)
        var pie = Shape(.Revolve); pie.params.x = 130; some.append(pie)
        var leaning = Shape(.Extrude); leaning.outline = [V2(-10, -10), V2(14, -10), V2(3, 16)]; some.append(leaning)
        var bent = Shape(.Curve); bent.path = [V4(-20, 4, 0, 5), V4(0, -8, 18, 7), V4(26, 0, 9, 4)]; some.append(bent)
        var wound = Shape(.Box); wound.size = V3(20, 12, 40); wound.twist = Twist(); some.append(wound)
        for s in some {
            for (n, rot) in [V3(), V3(25, -40, 70), V3(0, 90, 15)].enumerated() {
                for i in 0..<2 {
                    var s = s
                    s.rot = rot
                    // a slice that is stretched unevenly has no exact mirror image among the turned shapes
                    if n == 1 { s.scale = s.kind == .Revolve && s.params.x < 360 ? V3(1.2, 1.2, 1.5) : V3(1.2, 0.8, 1.5) }
                    let plane: Float = 9, t = ShapeGeometry.mirrored(s, across: i, at: plane)
                    let a = Prepared(s), b = Prepared(t), box = ShapeGeometry.bounds(s)
                    var worst: Float = 0
                    for k in 1...400 {
                        func f(_ x: Float) -> Float { let y = Float(k) * x; return y - y.rounded(.down) }
                        let p = box.lo - box.size * 0.1 + box.size * 1.2 * V3(f(0.7549), f(0.5698), f(0.4302))
                        var q = p; q[i] = 2 * plane - q[i]
                        // far away a distance is only a rough guess: what counts is where the surface is
                        let x = a.distance(p), y = b.distance(q)
                        if min(abs(x), abs(y)) < 1.5 { worst = max(worst, abs(x - y)) }
                    }
                    check(worst < 0.05, "\(s.kind)\(s.twist == nil ? "" : " with a twist"), turn \(n), is mirrored across \(i == 0 ? "X" : "Y") (off by \(worst))")
                }
            }
        }
        // an ear on a head: the copy goes to the other side of the head, not of the world
        let e = Editor(Editor.emptyScene())
        var head = Shape(.Sphere, pos: V3(40, 0, 20)), ear = Shape(.Cone, pos: V3(52, 3, 40))
        head.material.color = V3(1, 0, 0); ear.size = V3(4, 10, 1)
        e.perform { $0.groups[0].shapes = [head, ear] }
        e.select([ear.id])
        let steps = e.undoStack.count
        e.mirror(right: V3(1, 0, 0))
        check(e.allShapes.count == 3 && len(e.selectedShapes[0].pos - V3(28, 3, 40)) < 0.01 && e.undoStack.count == steps + 1, "the other ear lands on the other side of the head")
        e.select([head.id]); e.mirror(right: V3(1, 0, 0))
        check(e.allShapes.count == 4 && len(e.selectedShapes[0].pos - head.pos) > 20, "a shape in the middle gets its copy beside it")
    }

    static func copying() {
        func model(_ name: String, _ x: Float) -> MeltCore.Group {
            var a = Shape(.Sphere, pos: V3(x, 0, 20)), b = Shape(.Box, pos: V3(x + 12, 0, 15))
            a.uid = 7; b.uid = 8
            return MeltCore.Group(name: name, shapes: [a, b])
        }
        let e = Editor(Editor.emptyScene())
        e.insert(model("Dog", 0), target: V3())
        e.duplicate(right: V3(1, 0, 0))
        let models = e.scene.groups.filter { e.isModel($0) }
        check(models.count == 2 && Set(models[1].shapes.map(\.id)) == e.selection, "a copied model is a model of its own")
        check(Set(e.allShapes.map(\.uid)).count == 4, "and its parts have numbers of their own")
        e.select([]); e.click(models[0].shapes[0].id, extend: false)
        check(e.selection == Set(models[0].shapes.map(\.id)), "a click takes one of the two, not both")
        e.click(models[0].shapes[0].id, extend: false, part: true); e.duplicate(right: V3(1, 0, 0))
        check(e.scene.groups.filter { e.isModel($0) }.count == 2 && e.selection.count == 1, "one part is copied into the same model")

        // through the clipboard, also into another document
        let m = AppModel(scene: Editor.welcomeScene(), persistent: false), ball = m.editor.allShapes[0]
        m.paste()
        check(m.editor.allShapes.count == 2, "nothing copied, nothing pasted")
        m.editor.select([ball.id]); m.copy(); m.paste()
        let one = m.editor.selectedShapes
        m.paste()
        let two = m.editor.selectedShapes
        check(m.editor.allShapes.count == 4 && one.count == 1 && two.count == 1 && len(one[0].pos - ball.pos) > 9 && len(two[0].pos - one[0].pos) > 9, "every paste lands beside the one before")
        check(one[0].kind == ball.kind && len(one[0].material.color - ball.material.color) < 1e-4 && one[0].name == ball.name, "what is pasted is what was copied")
        m.editor.select([ball.id]); m.cut()
        check(m.editor.shape(ball.id) == nil, "cut takes it out")
        m.newForTest(); m.paste()
        check(m.editor.allShapes.count == 1 && len(m.editor.allShapes[0].pos - ball.pos) < 1e-3, "and it can be pasted into another document, at the same place")
        m.editor.insert(model("Dog", 0), target: V3(80, 0, 0)); m.copy(); m.paste()
        check(m.editor.scene.groups.filter { m.editor.isModel($0) }.count == 2, "a pasted model is a model of its own")
        check(!m.editor.paste(Data("nonsense".utf8), offset: V3()), "a broken clipping is refused")
        m.board.release()
    }

    static func files() {
        let e = Editor(Editor.welcomeScene())
        e.perform { $0.melt.amount = 2.25; $0.melt.mode = .Gooey; $0.melt.drip = 3 }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("melt-selftest-\(getpid()).meltcad")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try e.scene.fileData().write(to: url, options: .atomic)
            let back = try MeltCore.Scene(data: Data(contentsOf: url))
            check(back.melt == e.scene.melt, "melt survives saving")
            check(back.groups.flatMap(\.shapes).map(\.pos) == e.allShapes.map(\.pos), "positions survive saving")
            check(back.groups.flatMap(\.shapes).map(\.name) == e.allShapes.map(\.name), "names survive saving")
            check(try back.fileData() == e.scene.fileData(), "save, open, save is stable")
        } catch {
            check(false, "save/open: \(error.localizedDescription)")
        }
        do { _ = try MeltCore.Scene(data: Data("nonsense".utf8)); check(false, "bad file is refused") }
        catch { check(!error.localizedDescription.isEmpty, "bad file gives words") }
    }

    /// Fingers on the 3D view. They work the same whether an iPad or this test puts them down.
    static func fingers() {
        let m = AppModel(scene: Editor.welcomeScene(), persistent: false), e = m.editor
        guard let r = m.renderer else { check(false, "a view for the fingers"); return }
        let v = ViewportView(model: m, renderer: r)
        v.frame = CGRect(x: 0, y: 0, width: 1180, height: 820)
        m.viewport = v
        v.frameShapes(animated: false)
        let f = Fingers(v), start = v.camera, size = v.bounds.size
        let a = e.allShapes[0].id, b = e.allShapes[1].id, nothing = CGPoint(x: 40, y: 40)
        /// Where the shape is seen and nothing else is in front of it.
        func on(_ id: UUID) -> CGPoint {
            let c = v.camera.project(e.shape(id)!.pos, size: size)!
            for d in stride(from: CGFloat(0), to: 160, by: 8) {
                for k in 0..<8 {
                    let w = CGFloat(k) * .pi / 4, p = CGPoint(x: c.x + cos(w) * d, y: c.y + sin(w) * d)
                    if v.pick(p)?.id == id && v.part(at: p, reach: Fingers.reach) == nil { return p }
                }
            }
            return c
        }
        func tap(_ p: CGPoint) { f.down(1, p); f.move([1: CGPoint(x: p.x + 4, y: p.y + 3)]); f.up(1) }
        func drag(_ p: CGPoint, _ dx: CGFloat, _ dy: CGFloat, lift: Bool = true) {
            f.down(1, p)
            for i in 1...10 { f.move([1: CGPoint(x: p.x + dx * CGFloat(i) / 10, y: p.y + dy * CGFloat(i) / 10)]) }
            if lift { f.up(1) }
        }

        e.select([])
        tap(on(a)); check(e.selection == [a], "a tap takes a shape, though a finger never stays quite still")
        check(v.camera == start, "and leaves the view alone")
        tap(on(b)); check(e.selection == [b], "the next tap takes another instead")
        f.adds = { true }; tap(on(a)); check(e.selection == [a, b], "with \"select several\" it is added"); f.adds = { false }
        tap(nothing); check(e.selection.isEmpty, "a tap on nothing lets go of everything")

        var before = e.shape(a)!.pos
        drag(on(a), 90, 0)
        check(len(e.shape(a)!.pos - before) > 5 && e.shape(a)!.pos.z == before.z, "one finger pulls a shape over the floor")
        check(v.camera == start, "while the view stays")
        m.undo(); check(e.shape(a)!.pos == before, "one pull is one step to undo")

        e.select([])
        drag(nothing, 60, 30)
        check(v.camera.target != start.target && v.camera.yaw == start.yaw && v.camera.distance == start.distance, "one finger on nothing slides the view")

        // two fingers, side by side
        func two(_ from: (CGPoint, CGPoint), _ to: (CGPoint, CGPoint)) {
            func way(_ p: CGPoint, _ q: CGPoint, _ i: Int) -> CGPoint { CGPoint(x: p.x + (q.x - p.x) * CGFloat(i) / 12, y: p.y + (q.y - p.y) * CGFloat(i) / 12) }
            f.down(1, from.0); f.down(2, from.1)
            for i in 1...12 { f.move([1: way(from.0, to.0, i), 2: way(from.1, to.1, i)]) }
        }
        let p = on(a), q = CGPoint(x: p.x + 90, y: p.y)
        var cam = v.camera; before = e.shape(a)!.pos
        // not quite together, as hands are
        two((p, q), (CGPoint(x: p.x + 100, y: p.y + 20), CGPoint(x: q.x + 108, y: q.y + 16)))
        check(abs(v.camera.yaw - cam.yaw) > 0.5 && v.camera.distance == cam.distance, "two fingers turn the view and do not zoom by accident")
        check(e.shape(a)!.pos == before && e.selection.isEmpty, "whatever is below them")
        cam = v.camera
        f.up(1); f.move([2: CGPoint(x: 700, y: 500)]); f.up(2)
        check(v.camera == cam && e.selection.isEmpty, "the finger that is left over does nothing")
        two((CGPoint(x: 500, y: 400), CGPoint(x: 600, y: 400)), (CGPoint(x: 400, y: 402), CGPoint(x: 702, y: 398)))
        f.up(2); f.up(1)
        check(v.camera.distance < cam.distance * 0.5 && v.camera.yaw == cam.yaw, "spreading them comes closer and does not turn")

        // handles
        v.frameShapes(animated: false, everything: true)
        e.select([a])
        // as far beside the arrow as a fingertip may be off, where no other handle is nearer
        var beside: CGPoint?
        if let g = Gizmo(editor: e, camera: v.camera, size: size), let end = g.ends[2] {
            for i in 0..<12 where beside == nil {
                let k = 0.9 - CGFloat(i) * 0.05
                for off in [CGFloat(-18), 18] {
                    let p = CGPoint(x: g.at.x + (end.x - g.at.x) * k + off, y: g.at.y + (end.y - g.at.y) * k)
                    if v.part(at: p) == nil && v.part(at: p, reach: Fingers.reach) == .axis(2) { beside = p }
                }
            }
        }
        if let beside {
            check(true, "a finger beside an arrow means the arrow, a pointer does not")
            before = e.shape(a)!.pos
            drag(beside, 0, -50, lift: false)
            check(e.shape(a)!.pos.z > before.z + 3 && e.shape(a)!.pos.x == before.x, "and pulls it up")
            let height = e.shape(a)!.pos.z
            f.down(2, CGPoint(x: 900, y: 600)); f.move([2: CGPoint(x: 800, y: 500)])
            check(e.shape(a)!.pos.z == height && v.isPulling, "a hand laid on the glass changes nothing")
            f.up(2); f.cancel()
            check(e.shape(a)!.pos == before && !v.isDragging, "taken away by the system, the shape goes back")
        } else { check(false, "a finger beside an arrow means the arrow") }

        // holding still
        var menu: CGPoint?
        f.onHold = { menu = $0 }
        e.select([])
        let spot = on(b)
        f.down(1, spot); f.held()
        check(menu == spot && v.entries(at: spot).last?.title == Str.delete && e.selection == [b], "a finger held still opens the menu of that shape")
        f.move([1: nothing]); f.up(1)
        check(e.selection == [b] && !v.isDragging, "and lifting it does nothing more")
        menu = nil
        drag(on(b), 40, 0, lift: false); f.held()
        check(menu == nil && v.isPulling, "no menu in the middle of a pull")
        f.up(1)
        check(!v.isDragging, "everything is let go in the end")
    }

    static func picking(_ size: CGSize) {
        var scene = Editor.emptyScene()
        var base = Shape(.Box, pos: V3(0, 0, 15)); base.blend = 0
        var cutter = Shape(.Cylinder, pos: V3(0, 0, 30)); cutter.op = .Subtract; cutter.blend = 0
        cutter.size = V3(8, 20, 1)
        scene.groups[0].shapes = [base, cutter]
        let e = Editor(scene)
        check(e.pick(Ray(origin: V3(0, 0, 100), dir: V3(0, 0, -1)))?.id == cutter.id, "the floor of a hole picks the cutter")
        check(e.pick(Ray(origin: V3(12, 12, 100), dir: V3(0, 0, -1)))?.id == base.id, "the rest of the top picks the box")
        check(e.pick(Ray(origin: V3(200, 0, 100), dir: V3(0, 0, -1))) == nil, "empty space picks nothing")
        e.click(base.id, extend: false); e.click(cutter.id, extend: true)
        check(e.selection == [base.id, cutter.id], "shift-click adds")
        e.click(nil, extend: false)
        check(e.selection.isEmpty, "click on nothing deselects")
    }

    static func camera(_ size: CGSize) {
        var c = Camera()
        c.orbit(dx: 0, dy: 100000)
        check(c.pitch <= Camera.maxPitch && c.up.z > 0, "camera cannot flip")
        c = Camera()
        let p = CGPoint(x: 200, y: 150)
        let r = c.ray(p, size: size)
        let spot = intersect(r, planeThrough: c.target, normal: c.forward)!
        c.zoom(0.5, toward: p, size: size)
        check(near(c.project(spot, size: size)!, p, 0.5), "zoom keeps the spot under the pointer")
        for (side, from) in [(Camera.Side.front, V3(0, -1, 0)), (.back, V3(0, 1, 0)), (.right, V3(1, 0, 0)), (.left, V3(-1, 0, 0)), (.top, V3(0, 0, 1))] {
            var c = Camera()
            (c.yaw, c.pitch) = side.angles(c.yaw)
            check(dot3(c.back, from) > 0.99, "\(side) looks from there")
        }
        sunk()
    }

    /// What lies below the floor is covered by it, with a trace left; from below it is all there.
    static func sunk() {
        guard let r = Renderer() else { print("note: no Metal here, the floor was not checked"); return }
        var scene = Editor.emptyScene()
        scene.env.grid = false
        let size = CGSize(width: 300, height: 300)
        func light(_ shown: Bool, _ p: V3, _ c: Camera) -> Float? {
            r.setMesh((shown ? PreviewMesh.build(scene, cells: 60, threads: 4) : nil) ?? PreviewMesh())
            guard let at = c.project(p, size: size), let i = r.image(Frame(camera: c, size: size, env: scene.env), width: 300, height: 300), let d = i.dataProvider?.data, let b = CFDataGetBytePtr(d) else { return nil }
            let k = Int(at.y) * i.bytesPerRow + Int(at.x) * 4
            return (Float(b[k]) + Float(b[k + 1]) + Float(b[k + 2])) / 765
        }
        scene.groups[0].shapes = [Shape(.Sphere, pos: V3(), material: Material(color: V3(0.1, 0.1, 0.1)))]
        let above = Camera(target: V3(), yaw: 0, pitch: 0.3), below = Camera(target: V3(), yaw: 0, pitch: -0.5)
        let low = norm(V3(0, -1, -0.45)) * 20, high = norm(V3(0, -1, 0.4)) * 20
        if let floor = light(false, low, above), let covered = light(true, low, above), let body = light(true, high, above), let under = light(true, low, below) {
            check(abs(covered - floor) < 0.16 && body < floor - 0.3, "the floor covers what has sunk into it (\(floor), \(covered), \(body))")
            check(under < floor - 0.3, "from below it can be seen (\(under))")
        } else { check(false, "the floor can be drawn") }
    }

    static func preview() {
        let p = Preview()
        let lock = NSLock()
        var got: [(Int, Bool)] = []
        p.onMesh = { m in lock.withLock { got.append((m.generation, m.refined)) } }
        var s = Editor.welcomeScene()
        let t0 = Date()
        for i in 0..<30 {
            s.melt.amount = Float(i) / 20
            p.submit(s)
            Thread.sleep(forTimeInterval: 0.008)
        }
        check(Date().timeIntervalSince(t0) < 2, "submitting does not block")
        let limit = Date().addingTimeInterval(20)
        while Date() < limit && !lock.withLock({ got.contains { $0 == (30, true) } }) { Thread.sleep(forTimeInterval: 0.02) }
        let all = lock.withLock { got }
        check(all.contains { $0 == (30, true) }, "the newest scene gets refined")
        check(all.filter { !$0.1 }.count >= 1, "rough results appear")
        check(all.filter(\.1).allSatisfy { $0.0 == 30 }, "stale refinements are not shown")
        check(zip(all, all.dropFirst()).allSatisfy { $0.0 <= $1.0 }, "results never go back in time")
        check(!p.meshedOnMain, "no meshing on the main thread")
        check(Preview.roughCells.contains(p.coarseCells), "rough cell stays in range")
        // a change while refining cancels that work
        p.submit(s)
        Thread.sleep(forTimeInterval: 0.25)
        let before = lock.withLock { got.filter(\.1).count }
        s.melt.amount = 0.5
        p.submit(s)
        let end = Date().addingTimeInterval(20)
        while Date() < end && !lock.withLock({ got.contains { $0 == (32, true) } }) { Thread.sleep(forTimeInterval: 0.02) }
        let finished = lock.withLock { got.filter { $0.1 && $0.0 == 31 }.count }
        print("preview: rough cells \(Int(p.coarseCells)), refines cancelled \(p.cancelledRefines), older refine finished first \(finished > 0), refined before \(before)")
    }
}
