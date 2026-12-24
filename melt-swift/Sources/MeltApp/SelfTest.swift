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
        files()
        picking(size)
        camera(size)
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
                drag.update(from, DragModifiers(shift: shift, command: true))
                check(len(e.shape(id)!.pos - before) < 0.01, "no jump at start (yaw \(yaw) pitch \(pitch) shift \(shift))")
                drag.update(to, DragModifiers(shift: shift, command: true))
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
                drag.update(to, DragModifiers(shift: shift))
                let p = e.shape(id)!.pos
                if shift { check(p.z == p.z.rounded(), "height snaps to whole mm") }
                else { check(p.x == p.x.rounded() && p.y == p.y.rounded(), "position snaps to whole mm") }
                drag.end()
                check(e.undoStack.count <= 1, "one drag is one undo step")
            }
        }
    }

    static func gizmoDrags(_ size: CGSize) {
        let cam = Camera(yaw: 0.7, pitch: 0.55)
        for i in 0..<3 {
            let (e, id) = box()
            let g = Gizmo(editor: e, camera: cam, size: size)!
            guard let h = g.stretch(i) else { check(false, "stretch handle \(i) visible"); continue }
            check(g.hit(h.at) == .stretch(i), "stretch handle \(i) is hit (\(String(describing: g.hit(h.at))))")
            let drag = DragSession(editor: e, camera: cam, size: size, start: h.at, mode: .part(.stretch(i)))!
            drag.update(h.at, DragModifiers())
            check(len(e.shape(id)!.size - V3(30, 30, 30)) < 0.001, "no jump when a side is grabbed")
            drag.update(CGPoint(x: h.at.x + h.dir.x * 40, y: h.at.y + h.dir.y * 40), DragModifiers())
            drag.end()
            let s = e.shape(id)!, long = s.size[i]
            check(long > 34 && long == long.rounded() && s.size[(i + 1) % 3] == 30 && s.size[(i + 2) % 3] == 30, "side \(i) grows alone (\(s.size))")
            let still = V3(0, 0, 15) - g.axes[i] * (g.side(i) * 15), now = s.pos - g.axes[i] * (g.side(i) * long / 2)
            check(len(still - now) < 0.001, "the opposite side stays (\(now))")
            check(e.undoStack.count == 1, "stretching is one step")

            let (r, rid) = box()
            let rg = Gizmo(editor: r, camera: cam, size: size)!
            func on(_ deg: Float) -> CGPoint {
                let a = radians(deg)
                let p = rg.hub(i) + (Gizmo.axis((i + 1) % 3) * cos(a) + Gizmo.axis((i + 2) % 3) * sin(a)) * rg.radius(i)
                return cam.project(p, size: size)!
            }
            let turn = DragSession(editor: r, camera: cam, size: size, start: on(10), mode: .part(.ring(i)))!
            turn.update(on(30), DragModifiers())
            turn.update(on(57), DragModifiers())
            turn.end()
            var expected = V3(); expected[i] = 45
            let m = rotation(r.shape(rid)!.rot), want = rotation(expected)
            check(len(m.r0 - want.r0) + len(m.r1 - want.r1) + len(m.r2 - want.r2) < 0.01, "ring \(i) turns in steps of 15 (\(r.shape(rid)!.rot))")
            check(r.undoStack.count == 1, "ring drag is one step")
        }
        for rot in [V3(30, 40, 50), V3(10, 90, 0), V3(-120, -90, 33), V3(170, 5, -170)] {
            let a = rotation(rot), b = rotation(eulerAngles(a))
            check(len(a.r0 - b.r0) + len(a.r1 - b.r1) + len(a.r2 - b.r2) < 0.01, "angles survive the round trip \(rot)")
        }
        // a turned shape is stretched in its own direction, a model of several parts as a whole
        do {
            let (e, id) = box()
            e.update([id]) { $0.rot = V3(0, 0, 45) }
            let g = Gizmo(editor: e, camera: cam, size: size)!
            check(abs(abs(g.axes[0].x) - 0.7071) < 0.001, "handles follow a turned shape")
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
        for i in 0..<3 {
            let (e, _) = box()
            let g = Gizmo(editor: e, camera: cam, size: size)!, arc = g.arc(i)
            check(arc.count == 13 && g.hit(arc[6]) == .ring(i), "the turning arrow \(i) is hit")
            // pulled along itself by its own length it turns by the angle it spans
            let spans = degrees(min(g.unit * 24 / g.radius(i), 0.6)) * 2
            let turn = DragSession(editor: e, camera: cam, size: size, start: arc[0], mode: .part(.ring(i)))!
            var free = DragModifiers(); free.command = true
            for p in arc.dropFirst() { turn.update(p, free) }
            turn.end()
            let r = e.allShapes[0].rot
            check(abs(abs(r[i]) - spans) < 1.5, "arrow \(i) follows the pointer (\(r), \(spans) wanted)")
        }
        do {
            let (e, id) = box()
            let g = Gizmo(editor: e, camera: cam, size: size)!, l = g.lift!
            let mid = CGPoint(x: (l.from.x + l.to.x) / 2, y: (l.from.y + l.to.y) / 2)
            check(g.hit(mid) == .lift, "the lifting arrow is hit")
            let drag = DragSession(editor: e, camera: cam, size: size, start: mid, mode: .part(.lift))!
            drag.update(CGPoint(x: mid.x, y: mid.y - 40), DragModifiers())
            drag.end()
            let p = e.shape(id)!.pos
            check(p.x == 0 && p.y == 0 && p.z > 20 && p.z == p.z.rounded(), "it lifts straight up (\(p))")
        }
        let (e, id) = box()
        let g = Gizmo(editor: e, camera: cam, size: size)!
        let h = g.scaleHandle!, c = cam.project(g.center, size: size)!
        check(g.hit(h) == .scale, "square handle is hit")
        let drag = DragSession(editor: e, camera: cam, size: size, start: h, mode: .part(.scale))!
        drag.update(CGPoint(x: c.x + (h.x - c.x) * 2, y: c.y + (h.y - c.y) * 2), DragModifiers())
        drag.end()
        check(e.shape(id)!.size == V3(60, 60, 60), "square handle doubles the box (\(e.shape(id)!.size))")
        check(abs(e.shape(id)!.pos.z - 30) < 0.001, "and it stays on the floor")
        check(g.hit(c) == nil, "the middle is free for dragging the shape")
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
