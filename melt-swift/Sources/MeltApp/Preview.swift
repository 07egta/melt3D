// Turns the newest scene into triangles on a background thread: rough while it changes, fine when it rests.
import Foundation
import MeltCore
import simd

struct Vertex {
    /// xyz + owner index, normal + roughness, colour + metal, smooth normal + how open it lies.
    var p: V4, n: V4, c: V4, e: V4
}

struct PreviewMesh {
    var vertices: [Vertex] = []
    var indices: [UInt32] = []
    /// Shape ids by owner index, for tinting the selection.
    var owners: [UUID] = []
    var box = Box3()
    var cell: Double = 1
    var refined = false
    var generation = 0

    var points: [V3] { vertices.map { V3($0.p.x, $0.p.y, $0.p.z) } }

    /// Meshes a scene; nil when cancelled.
    static func build(_ scene: MeltCore.Scene, cells: Double, threads: Int, cancelled: @escaping @Sendable () -> Bool = { false }) -> PreviewMesh? {
        var out = PreviewMesh()
        out.owners = scene.groups.flatMap(\.shapes).map(\.id)
        guard scene.groups.contains(where: { $0.visible && ($0.instanceOf != nil || $0.shapes.contains { $0.solid && $0.op != .Subtract }) }),
              let b = try? SceneMesher.bounds(scene) else { return out }
        let extent = max((b.hi - b.lo).max(), 1)
        out.cell = extent / cells
        let field = Field(scene)
        let reach = Float(extent) * 0.09
        #if MELT_ENGINE
        if Engine.isOn {
            do {
                guard let m = try SceneMesher.picture(scene, field: field, cell: out.cell, threads: threads, reach: reach, cancelled: cancelled) else { return out }
                out.indices = [UInt32](unsafeUninitializedCapacity: m.triangleCount * 3) { i, filled in
                    out.vertices = [Vertex](unsafeUninitializedCapacity: m.vertexCount) { v, filled in
                        m.copy(vertices: UnsafeMutableRawPointer(v.baseAddress!), indices: i.baseAddress!)
                        filled = m.vertexCount
                    }
                    filled = m.triangleCount * 3
                }
                out.box.add(m.low); out.box.add(m.high)
                return out
            } catch { return nil }
        }
        #endif
        guard let result = try? SceneMesher.mesh(scene, field: field, cell: out.cell, threads: threads, cancelled: cancelled),
              !cancelled() else { return nil }
        let looks = SceneMesher.looks(result.mesh, field: field, threads: threads)
        if cancelled() { return nil }
        let open = SceneMesher.openness(result.mesh, normals: looks.normals, field: field, reach: reach, threads: threads)
        var starts = [0]
        for g in scene.groups { starts.append(starts.last! + g.shapes.count) }
        out.assemble(result.mesh, looks.normals, looks.samples, open, starts: starts)
        return out
    }

    /// Splits vertices along edges sharper than about 35 degrees so boxes stay crisp. Up to 60 degrees the two
    /// sides come apart little by little, or a crease around the limit looks torn.
    private mutating func assemble(_ mesh: TriMesh, _ normals: [V3], _ samples: [Sample], _ open: [Float], starts: [Int]) {
        let count = mesh.positions.count
        guard normals.count == count, samples.count == count, open.count == count else { return }
        let pos = mesh.positions.map { V3(Float($0.x), Float($0.y), Float($0.z)) }
        // corner lists per vertex, packed
        var first = [Int](repeating: 0, count: count + 1)
        for t in mesh.triangles { for k in 0..<3 { first[Int(t[k]) + 1] += 1 } }
        for i in 0..<count { first[i + 1] += first[i] }
        var fill = first
        var corners = [Int](repeating: 0, count: mesh.triangles.count * 3)
        var faces = [V3](repeating: V3(), count: mesh.triangles.count)
        for (f, t) in mesh.triangles.enumerated() {
            faces[f] = cross3(pos[Int(t.y)] - pos[Int(t.x)], pos[Int(t.z)] - pos[Int(t.x)])
            for k in 0..<3 { corners[fill[Int(t[k])]] = f * 3 + k; fill[Int(t[k])] += 1 }
        }
        indices = [UInt32](repeating: 0, count: mesh.triangles.count * 3)
        vertices.reserveCapacity(count + count / 4)
        let limit = cos(radians(35))
        var seeds: [V3] = [], sums: [V3] = [], member: [Int] = []
        for v in 0..<count {
            box.add(pos[v])
            let s = samples[v]
            var owner = -1
            if let n = s.nearest, let si = n.shape, n.group + 1 < starts.count { owner = starts[n.group] + si }
            seeds.removeAll(keepingCapacity: true); sums.removeAll(keepingCapacity: true); member.removeAll(keepingCapacity: true)
            for c in first[v]..<first[v + 1] {
                let n = faces[corners[c] / 3], u = norm(n)
                var k = seeds.firstIndex { dot3($0, u) > limit }
                if k == nil { k = seeds.count; seeds.append(u); sums.append(V3()) }
                sums[k!] += n
                member.append(k!)
            }
            let start = vertices.count
            for k in 0..<seeds.count {
                var n = normals[v]
                if seeds.count > 1 {
                    let side = norm(sums[k]), t = min(max((0.954 - dot3(side, n)) / (0.954 - 0.866), 0), 1)
                    n = norm(n + (side - n) * (t * t * (3 - 2 * t)))
                }
                vertices.append(Vertex(p: V4(pos[v].x, pos[v].y, pos[v].z, Float(owner)),
                                       n: V4(n.x, n.y, n.z, s.roughness), c: V4(s.color.x, s.color.y, s.color.z, s.metallic),
                                       e: V4(normals[v].x, normals[v].y, normals[v].z, open[v])))
            }
            for (j, c) in (first[v]..<first[v + 1]).enumerated() { indices[corners[c]] = UInt32(start + member[j]) }
        }
    }
}

final class Preview: @unchecked Sendable {
    static let fineCells = Engine.isOn ? 280.0 : 200.0
    /// Cells along the longest side while something is being dragged.
    static let roughCells = 24.0...(Engine.isOn ? 200.0 : 120.0)
    /// What one picture may take, so a drag stays at 60 pictures a second.
    private static let budget = 13.0
    private let queue = DispatchQueue(label: "melt.preview", qos: .userInitiated)
    private let fineQueue = DispatchQueue(label: "melt.preview.fine", qos: .userInitiated)
    private let lock = NSLock()
    private var latest: (scene: MeltCore.Scene, generation: Int)?
    private var generation = 0
    private var running = false
    /// When each scene was handed in, to time how long its picture takes (only while testing).
    var clock: (@Sendable (Int, Bool) -> Void)?
    private var cells = 72.0
    private let threads = max(ProcessInfo.processInfo.activeProcessorCount - 2, 2)
    /// Called on the worker thread with every finished mesh.
    var onMesh: ((PreviewMesh) -> Void)?
    /// For the self test: stays false as long as no mesh was made on the main thread.
    private(set) var meshedOnMain = false
    private(set) var cancelledRefines = 0

    var coarseCells: Double { lock.withLock { cells } }
    private func isStale(_ g: Int) -> Bool { lock.withLock { generation != g } }

    func submit(_ scene: MeltCore.Scene) {
        lock.lock()
        generation += 1
        latest = (scene, generation)
        clock?(generation, false)
        let start = !running
        running = true
        lock.unlock()
        if start { queue.async { [weak self] in self?.work() } }
    }

    private func work() {
        while true {
            lock.lock()
            guard let job = latest else { running = false; lock.unlock(); return }
            latest = nil
            let n = cells
            lock.unlock()
            if Thread.isMainThread { meshedOnMain = true }
            // the rough pass always finishes, so something newer keeps appearing during a long drag
            let t0 = DispatchTime.now().uptimeNanoseconds
            if var m = PreviewMesh.build(job.scene, cells: n, threads: threads) {
                let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
                let next = n * min(max((Preview.budget / max(ms, 1)).squareRoot(), 0.7), 1.2)
                lock.withLock { cells = min(max(next, Preview.roughCells.lowerBound), Preview.roughCells.upperBound) }
                m.generation = job.generation
                clock?(job.generation, true)
                onMesh?(m)
            }
            let generation = job.generation
            fineQueue.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.refine(job.scene, generation) }
            lock.lock()
            if latest == nil { running = false; lock.unlock(); return }
            lock.unlock()
        }
    }

    private func refine(_ scene: MeltCore.Scene, _ generation: Int) {
        if isStale(generation) { return }
        if Thread.isMainThread { meshedOnMain = true }
        let m = PreviewMesh.build(scene, cells: Preview.fineCells, threads: threads) { [weak self] in self?.isStale(generation) ?? true }
        guard var mesh = m, !isStale(generation) else { lock.withLock { cancelledRefines += 1 }; return }
        mesh.generation = generation
        mesh.refined = true
        onMesh?(mesh)
    }
}
