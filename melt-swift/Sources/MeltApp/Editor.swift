// The model being edited: scene, selection and undo. Plain code with no UI, so it can be tested.
import Foundation
import MeltCore
import simd

final class Editor {
    struct State: Equatable { var scene: MeltCore.Scene; var selection: Set<UUID> }

    private(set) var scene: MeltCore.Scene
    private(set) var selection: Set<UUID> = []
    private(set) var undoStack: [State] = []
    private(set) var redoStack: [State] = []
    private var gestureStart: State?
    private var fieldCache: (scene: MeltCore.Scene, field: Field)?
    var onChange: (() -> Void)?
    /// Which handles the selection shows.
    var tool = GizmoTool.all { didSet { if tool != oldValue { onChange?() } } }

    static let palette: [V3] = [
        V3(0.98, 0.42, 0.34), V3(1.00, 0.67, 0.22), V3(1.00, 0.85, 0.32), V3(0.45, 0.78, 0.43), V3(0.16, 0.74, 0.70),
        V3(0.30, 0.57, 0.98), V3(0.59, 0.45, 0.93), V3(0.98, 0.53, 0.70), V3(0.95, 0.94, 0.92), V3(0.22, 0.21, 0.26),
    ]

    /// Something to lay the inspector out with while nothing is selected.
    static let sample = Shape(.Sphere, pos: V3(), material: Material(color: palette[0], roughness: 0.38))

    init(_ scene: MeltCore.Scene = MeltCore.Scene()) { self.scene = scene }

    /// Replaces everything (open, new): history starts again.
    func load(_ s: MeltCore.Scene) {
        scene = s; selection = []; undoStack = []; redoStack = []; gestureStart = nil
        onChange?()
    }

    // MARK: undo

    var inGesture: Bool { gestureStart != nil }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    private var state: State { State(scene: scene, selection: selection) }

    func beginGesture() { if gestureStart == nil { gestureStart = state } }
    func endGesture() {
        guard let start = gestureStart else { return }
        gestureStart = nil
        if start.scene != scene {
            undoStack.append(start)
            if undoStack.count > 200 { undoStack.removeFirst() }
            redoStack = []
        }
        onChange?()
    }
    func cancelGesture() {
        guard let start = gestureStart else { return }
        gestureStart = nil
        scene = start.scene; selection = start.selection
        onChange?()
    }
    /// One change of the scene: its own undo step, unless a gesture is running.
    func perform(_ body: (inout MeltCore.Scene) -> Void) {
        let own = !inGesture
        if own { beginGesture() }
        // a copy, so the body may still look things up in the editor while it changes the scene
        var next = scene
        body(&next)
        scene = next
        if own { endGesture() } else { onChange?() }
    }
    func undo() {
        endGesture()
        guard let s = undoStack.popLast() else { return }
        redoStack.append(state)
        scene = s.scene; selection = s.selection
        onChange?()
    }
    func redo() {
        endGesture()
        guard let s = redoStack.popLast() else { return }
        undoStack.append(state)
        scene = s.scene; selection = s.selection
        onChange?()
    }

    // MARK: finding

    var allShapes: [Shape] { scene.groups.flatMap(\.shapes) }
    var selectedShapes: [Shape] { allShapes.filter { selection.contains($0.id) } }
    func locate(_ id: UUID) -> (g: Int, s: Int)? {
        for (g, group) in scene.groups.enumerated() {
            if let s = group.shapes.firstIndex(where: { $0.id == id }) { return (g, s) }
        }
        return nil
    }
    func shape(_ id: UUID) -> Shape? { locate(id).map { scene.groups[$0.g].shapes[$0.s] } }

    /// The shape under a ray. A surface made by a cut belongs to the cutter.
    func pick(_ ray: Ray) -> (id: UUID, point: V3)? {
        if fieldCache?.scene != scene { fieldCache = (scene, Field(scene)) }
        guard let hit = fieldCache!.field.ray(ray.origin, ray.dir, max: 20000),
              let near = hit.sample.nearest, scene.groups.indices.contains(near.group) else { return nil }
        let point = ray.origin + ray.dir * hit.t
        let shapes = scene.groups[near.group].shapes
        guard let si = near.shape, shapes.indices.contains(si) else { return shapes.first.map { ($0.id, point) } }
        var found = shapes[si]
        if found.op != .Subtract {
            // A sharp cut lies exactly on its cutter: prefer the cutter when its surface is the closer one.
            var best = max(abs(Prepared(found).distance(point)), 0.05)
            for c in allShapes where c.solid && c.op == .Subtract {
                let d = abs(Prepared(c).distance(point))
                if d < 0.3 && d < best { best = d; found = c }
            }
        }
        return (found.id, point)
    }

    // MARK: selection

    func select(_ ids: Set<UUID>) {
        if ids == selection { return }
        selection = ids
        onChange?()
    }
    /// A ready-made model (a named group) is picked up whole; the numbered groups are loose shapes.
    func isModel(_ g: Group) -> Bool {
        if g.shapes.count < 2 { return false }
        return Str.number(g) == nil
    }
    /// What a click on a shape takes. `part`: the shape itself (double click). Once inside a model, its
    /// other parts are one click away.
    func target(_ id: UUID, part: Bool = false) -> Set<UUID> {
        guard let at = locate(id) else { return [] }
        let g = scene.groups[at.g]
        let all = Set(g.shapes.filter(\.visible).map(\.id))
        let inside = selection.count == 1 && selection.isSubset(of: all)
        return part || inside || !isModel(g) ? [id] : all
    }
    func click(_ id: UUID?, extend: Bool, part: Bool = false) {
        guard let id else { if !extend { select([]) }; return }
        let ids = target(id, part: part)
        if !extend { select(ids) } else if ids.isSubset(of: selection) { select(selection.subtracting(ids)) } else { select(selection.union(ids)) }
    }
    func selectGroup(_ id: UUID) {
        guard let g = scene.groups.first(where: { $0.id == id }) else { return }
        select(Set(g.shapes.map(\.id)))
    }
    func toggleGroup(_ id: UUID) {
        perform { scene in
            if let i = scene.groups.firstIndex(where: { $0.id == id }) { scene.groups[i].visible.toggle() }
        }
    }
    func selectAll() { select(Set(allShapes.filter(\.visible).map(\.id))) }

    // MARK: editing

    func update(_ ids: Set<UUID>, _ body: (inout Shape) -> Void) {
        perform { scene in
            for g in scene.groups.indices {
                for s in scene.groups[g].shapes.indices where ids.contains(scene.groups[g].shapes[s].id) {
                    body(&scene.groups[g].shapes[s])
                }
            }
        }
    }
    func updateSelected(_ body: (inout Shape) -> Void) { update(selection, body) }

    /// The colour a kind has on its tile.
    static func tileColor(_ k: Kind) -> V3 { palette[(Kind.allCases.firstIndex(of: k) ?? 0) * 3 % 8] }
    /// The tile's colour the first time, then the palette colour used least, so neighbours differ.
    private func nextColor(_ kind: Kind) -> V3 {
        let own = Editor.tileColor(kind)
        if !allShapes.contains(where: { len($0.material.color - own) < 0.02 }) { return own }
        let used = allShapes.map(\.material.color)
        let candidates = Editor.palette.prefix(8)
        return candidates.min { a, b in used.filter { len($0 - a) < 0.02 }.count < used.filter { len($0 - b) < 0.02 }.count } ?? candidates[0]
    }
    /// The group new shapes go into; makes one when there is none.
    private func homeGroup(_ scene: inout MeltCore.Scene) -> Int {
        if let id = selection.first, let at = locate(id) { return at.g }
        if let g = scene.groups.lastIndex(where: { $0.instanceOf == nil && $0.visible && $0.pattern == nil && !isModel($0) }) { return g }
        scene.groups.append(Group(name: "Group \(scene.groups.count + 1)"))
        return scene.groups.count - 1
    }

    /// Stands a new shape on the ground at the camera's target, beside the selection so they melt at once.
    @discardableResult
    func add(_ kind: Kind, target: V3, right: V3) -> UUID? {
        guard allShapes.count < maxShapes else { return nil }
        var shape = Shape(kind, pos: V3(), material: Material(color: nextColor(kind), roughness: 0.38))
        shape.name = Str.kind(kind)
        if kind == .Torus { shape.rot = V3(90, 0, 0) }
        let box = ShapeGeometry.bounds(shape)
        let h = box.size * 0.5
        var p = V3(target.x.rounded(), target.y.rounded(), -box.lo.z)
        let side = mainAxis(right)
        let beside = ShapeGeometry.bounds(selectedShapes.filter(\.visible))
        if !beside.isEmpty {
            let c = beside.center
            let reach = abs(dot3(beside.size, side)) * 0.5 + abs(dot3(h, side))
            p.x = (c.x + side.x * reach * 0.8).rounded()
            p.y = (c.y + side.y * reach * 0.8).rounded()
        }
        // never bury a new shape inside one that already stands there
        let step = max(abs(dot3(h, side)), 4)
        for _ in 0..<24 where allShapes.contains(where: { len(V3($0.pos.x - p.x, $0.pos.y - p.y, 0)) < step * 0.6 }) {
            p += side * step.rounded()
        }
        shape.pos = p
        perform { scene in
            let g = homeGroup(&scene)
            scene.groups[g].shapes.append(shape)
            selection = [shape.id]
        }
        return shape.id
    }

    /// Puts a ready-made group into the scene, standing on the ground at the target.
    func insert(_ group: Group, target: V3) {
        guard scene.groups.count < maxGroups, allShapes.count + group.shapes.count <= maxShapes else { return }
        var g = group
        g.id = UUID(); g.depth = 0
        let box = surface([g])
        var move = box.isEmpty ? V3() : V3(target.x - box.center.x, target.y - box.center.y, -box.lo.z)
        let others = ShapeGeometry.bounds(allShapes.filter(\.visible))
        if !box.isEmpty && !others.isEmpty && abs(target.x - others.center.x) < (box.size.x + others.size.x) * 0.5
            && abs(target.y - others.center.y) < (box.size.y + others.size.y) * 0.5 {
            move.x = others.hi.x + 4 - box.lo.x
        }
        move = V3(move.x.rounded(), move.y.rounded(), move.z)
        for i in g.shapes.indices {
            g.shapes[i].id = UUID()
            g.shapes[i].pos += move
        }
        perform { scene in
            renumber(&g, in: scene)
            scene.groups.append(g)
            selection = Set(g.shapes.map(\.id))
        }
    }
    /// Ids saved in the file must stay unique, or copies of the same model would share them.
    private func renumber(_ g: inout Group, in scene: MeltCore.Scene) {
        var next = (scene.groups.flatMap { $0.shapes.map(\.uid) } + scene.groups.map(\.uid)).max() ?? 0
        if g.uid != 0 { next += 1; g.uid = next }
        var map: [UInt32: UInt32] = [:]
        for i in g.shapes.indices where g.shapes[i].uid != 0 {
            next += 1; map[g.shapes[i].uid] = next; g.shapes[i].uid = next
        }
        for i in g.shapes.indices {
            if case .path(let src, let c, let e, let st, let al) = g.shapes[i].pattern, let n = map[src] {
                g.shapes[i].pattern = .path(source: n, count: c, even: e, step: st, align: al)
            }
        }
    }

    func delete() {
        guard !selection.isEmpty else { return }
        perform { scene in
            for g in scene.groups.indices.reversed() {
                let before = scene.groups[g].shapes.count
                scene.groups[g].shapes.removeAll { selection.contains($0.id) }
                if before > 0 && scene.groups[g].shapes.isEmpty && scene.groups.count > 1 && scene.groups[g].depth == 0
                    && !(g + 1 < scene.groups.count && scene.groups[g + 1].depth > 0) { scene.groups.remove(at: g) }
            }
            selection = []
        }
    }

    func duplicate(right: V3) {
        let offset = mainAxis(right) * 10
        addCopies { $0.pos += offset }
    }
    /// A mirrored copy on the other side of the biggest other shape: ears, arms and eyes come in pairs.
    func mirror(right: V3) {
        guard !selection.isEmpty else { return }
        let i = mainAxis(right).x != 0 ? 0 : 1
        func bulk(_ s: Shape) -> Float { let b = ShapeGeometry.bounds(s).size; return b.x * b.y * b.z }
        let body = allShapes.filter { !selection.contains($0.id) && $0.solid && $0.op == .Add }.max { bulk($0) < bulk($1) }
        let own = ShapeGeometry.bounds(selectedShapes)
        var plane = body.map { ShapeGeometry.bounds($0).center[i] } ?? 0
        // right in the middle the copy would lie on top of it: then side by side
        if abs(own.center[i] - plane) < 0.5 { plane = own.hi[i] }
        addCopies { $0 = ShapeGeometry.mirrored($0, across: i, at: plane) }
    }
    /// Copies of what is selected. A whole model becomes a model of its own; anything else stays in its group.
    private func addCopies(_ change: (inout Shape) -> Void) {
        guard !selection.isEmpty, allShapes.count + selection.count <= maxShapes else { return }
        perform { scene in
            var copies: Set<UUID> = [], g = 0
            func copy(_ s: Shape) -> Shape {
                var c = s
                change(&c)
                c.id = UUID()
                if selection.contains(s.id) { copies.insert(c.id) }
                return c
            }
            while g < scene.groups.count {
                let group = scene.groups[g], next = g + 1 < scene.groups.count ? scene.groups[g + 1].depth : 0
                if stands(group), next == 0, scene.groups.count < maxGroups, scene.groups.reduce(group.shapes.count, { $0 + $1.shapes.count }) <= maxShapes {
                    var twin = group
                    twin.id = UUID()
                    twin.shapes = group.shapes.map(copy)
                    renumber(&twin, in: scene)
                    scene.groups.insert(twin, at: g + 1)
                    g += 1
                } else {
                    scene.groups[g].shapes += group.shapes.filter { selection.contains($0.id) }.map { var c = copy($0); c.uid = 0; return c }
                }
                g += 1
            }
            selection = copies
        }
    }
    /// The model that is selected, when it is one and all of it.
    var chosenModel: Group? {
        guard let id = selection.first, let at = locate(id) else { return nil }
        let g = scene.groups[at.g]
        return isModel(g) && selection == Set(g.shapes.filter(\.visible).map(\.id)) ? g : nil
    }
    /// Is this a model that is selected as a whole and not tied to another group?
    private func stands(_ g: Group) -> Bool {
        let seen = g.shapes.filter(\.visible)
        return isModel(g) && g.depth == 0 && g.instanceOf == nil && !seen.isEmpty && seen.allSatisfy { selection.contains($0.id) }
    }

    // MARK: copy and paste

    /// What is selected, as a scene of its own.
    func clipping() -> Data? {
        guard !selection.isEmpty else { return nil }
        var s = MeltCore.Scene()
        s.groups = scene.groups.compactMap { g in
            var g = g
            g.shapes.removeAll { !selection.contains($0.id) }
            g.depth = 0; g.instanceOf = nil
            return g.shapes.isEmpty ? nil : g
        }
        return try? s.fileData()
    }
    /// Puts a clipping into the scene, moved by `offset`. False when there is nothing in it or no room.
    @discardableResult
    func paste(_ data: Data, offset: V3) -> Bool {
        guard let clip = try? MeltCore.Scene(data: data) else { return false }
        let count = clip.groups.reduce(0) { $0 + $1.shapes.count }
        guard count > 0, allShapes.count + count <= maxShapes, scene.groups.count + clip.groups.count <= maxGroups else { return false }
        perform { scene in
            var pasted: Set<UUID> = []
            for var g in clip.groups {
                g.id = UUID(); g.depth = 0; g.instanceOf = nil
                for i in g.shapes.indices { g.shapes[i].id = UUID(); g.shapes[i].pos += offset; pasted.insert(g.shapes[i].id) }
                if isModel(g) {
                    renumber(&g, in: scene)
                    scene.groups.append(g)
                } else {
                    let home = homeGroup(&scene)
                    scene.groups[home].shapes += g.shapes.map { s in
                        var s = s
                        s.uid = 0
                        // the path it followed stayed behind
                        if case .path = s.pattern { s.pattern = nil }
                        return s
                    }
                }
            }
            selection = pasted
        }
        return true
    }

    func nudge(_ delta: V3) {
        guard !selection.isEmpty else { return }
        updateSelected { $0.pos += delta }
    }
    /// The box of the surface these groups make: what is cut away does not count.
    private func surface(_ groups: [Group]) -> Box3 {
        var s = scene
        s.groups = groups
        if let m = PreviewMesh.build(s, cells: 64, threads: 4), !m.box.isEmpty { return m.box }
        return ShapeGeometry.solid(groups.flatMap(\.shapes))
    }
    /// Lets the selection down (or up) until it stands on the floor.
    func toFloor() {
        let box = surface(scene.groups.compactMap { g in
            var g = g
            g.shapes.removeAll { !selection.contains($0.id) }
            return g.shapes.isEmpty ? nil : g
        })
        if !box.isEmpty && abs(box.lo.z) > 0.001 { nudge(V3(0, 0, -box.lo.z)) }
    }
    func toggleHidden() {
        let show = selectedShapes.allSatisfy { !$0.visible }
        updateSelected { $0.visible = show }
    }
    /// Moves a shape to where another one of the same group is in the list.
    func reorder(_ id: UUID, before other: UUID) {
        guard id != other, let a = locate(id), let b = locate(other), a.g == b.g else { return }
        perform { scene in
            let s = scene.groups[a.g].shapes.remove(at: a.s)
            scene.groups[a.g].shapes.insert(s, at: min(b.s, scene.groups[a.g].shapes.count))
        }
    }

    // MARK: starting scenes

    /// A bright studio: the look of new models.
    static let daylight = V3(0.900, 0.908, 0.940), night = V3(0.150, 0.146, 0.186)
    static func emptyScene() -> MeltCore.Scene {
        var s = MeltCore.Scene()
        s.env.backdrop = daylight
        s.env.skyTop = V3(0.93, 0.95, 1.00)
        s.env.skyHorizon = V3(0.86, 0.86, 0.90)
        s.env.skyBottom = V3(0.56, 0.52, 0.60)
        s.groups = [Group(name: "Group 1")]
        return s
    }
    /// What the tutorial starts with: one box, waiting for a partner.
    static func practiceScene() -> MeltCore.Scene {
        var s = welcomeScene()
        s.groups[0].shapes.removeFirst()
        return s
    }
    /// Everything about the open document, to put it aside for a while.
    struct Shelf { var scene: MeltCore.Scene, selection: Set<UUID>, undo: [State], redo: [State] }
    func shelve() -> Shelf { endGesture(); return Shelf(scene: scene, selection: selection, undo: undoStack, redo: redoStack) }
    func unshelve(_ s: Shelf) {
        gestureStart = nil
        scene = s.scene; selection = s.selection; undoStack = s.undo; redoStack = s.redo
        onChange?()
    }
    static func welcomeScene() -> MeltCore.Scene {
        var s = emptyScene()
        var a = Shape(.Sphere, pos: V3(-10, 0, 20), material: Material(color: palette[0], roughness: 0.38))
        a.name = Str.kind(.Sphere); a.blend = 10
        var b = Shape(.Box, pos: V3(15, 0, 14), material: Material(color: palette[1], roughness: 0.38))
        b.name = Str.kind(.Box); b.size = V3(28, 28, 28); b.round = 5; b.blend = 10
        s.groups[0].shapes = [a, b]
        return s
    }
}

/// The world axis on the floor closest to a direction.
func mainAxis(_ v: V3) -> V3 {
    abs(v.x) >= abs(v.y) ? V3(v.x >= 0 ? 1 : -1, 0, 0) : V3(0, v.y >= 0 ? 1 : -1, 0)
}
