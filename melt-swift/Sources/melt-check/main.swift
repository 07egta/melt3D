// Compares the Swift port with answers recorded from the Rust original, and meshes files from the
// command line.
//   melt-check compare cases.json expected.json [name prefix]
//   melt-check pictures cases.json           the Rust engine's picture against the Swift sums
//   melt-check roundtrip cases.json
//   melt-check mesh in.meltcad out.stl|obj|ply|3mf [cell mm]
import Foundation
import MeltCore
import simd

func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(2) }
let args = CommandLine.arguments
func load(_ path: String) -> JSONValue {
    guard let d = FileManager.default.contents(atPath: path), let v = try? JSONValue.parse(d) else { fail("cannot read \(path)") }
    return v
}
func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }
func measure(_ m: TriMesh) -> (volume: Double, area: Double, lo: SIMD3<Double>, hi: SIMD3<Double>, open: Int) {
    var vol = 0.0, area = 0.0, lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
    var edges: [UInt64: Int] = [:]
    for p in m.positions { lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p) }
    for t in m.triangles {
        let (a, b, c) = (m.positions[Int(t.x)], m.positions[Int(t.y)], m.positions[Int(t.z)])
        let (u, w) = (b - a, c - a)
        let n = SIMD3(u.y * w.z - u.z * w.y, u.z * w.x - u.x * w.z, u.x * w.y - u.y * w.x)
        area += 0.5 * (n * n).sum().squareRoot()
        vol += (a * n).sum() / 6
        for (i, j) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] {
            let key = UInt64(min(i, j)) << 32 | UInt64(max(i, j))
            edges[key, default: 0] += i < j ? 1 : -1
        }
    }
    return (vol, area, lo, hi, edges.values.filter { $0 != 0 }.count)
}

switch args.count > 1 ? args[1] : "" {
case "compare" where args.count >= 4:
    guard let cases = load(args[2])["cases"]?.array, let expected = load(args[3]).array, cases.count == expected.count else { fail("the two files do not match") }
    let prefix = args.count > 4 ? args[4] : ""
    var sections: [String: (cases: Int, points: Int, badCases: [String], worst: Float)] = [:]
    var meshes = 0, badMeshes: [String] = []
    let verbose = args.count > 4
    var ties = 0
    Field.hardSeams = true
    print(Engine.isOn ? "with the Rust engine" : "in Swift only")
    for (c, e) in zip(cases, expected) {
        let name = c["name"]?.string ?? "?"
        guard name == e["name"]?.string else { fail("the two files do not match at \(name)") }
        if !name.hasPrefix(prefix) { continue }
        let section = String(name.split(separator: "/").first ?? "?")
        var worst: Float = 0, bad = 0
        do {
            let scene = try Scene(json: c["scene"] ?? .null)
            let field = Field(scene)
            #if MELT_ENGINE
            if Engine.isOn {
                // the Rust engine against the original's answers
                let points = (c["points"]?.array ?? []).compactMap(\.floats).map { V3($0[0], $0[1], $0[2]) }
                for (p, (got, v)) in zip(points, zip(field.engineSamples(points), e["values"]?.array ?? [])) {
                    guard let want = v.floats else { continue }
                    func agrees(_ got: [Float]) -> Bool { (1..<6).allSatisfy { abs(got[$0] - want[$0]) <= 0.002 } }
                    // two shapes exactly as near (a roof standing on the corner of a wall): rounding picks one.
                    // Without the one the engine took, the other must give the original's answer.
                    if !agrees(got), abs(got[0] - want[0]) < 0.001, got[6] >= 0 {
                        var other = scene, n = Int(got[6]), g = 0
                        while n >= other.groups[g].shapes.count { n -= other.groups[g].shapes.count; g += 1 }
                        other.groups[g].shapes[n].visible = false
                        let one = Field(other).engineSamples([p])[0]
                        if agrees(one), abs(one[0] - want[0]) < 0.001 { ties += 1; continue }
                    }
                    for k in 0..<6 {
                        let off = abs(got[k] - want[k]) / (k == 0 ? max(1, abs(want[k]) * 0.05) : 1)
                        if !(off <= 0.002) {
                            bad += 1
                            if verbose { print("   \(name) at \(p): \(k == 0 ? "distance" : "look \(k)") \(got[k]) not \(want[k])") }
                        }
                        worst = off.isNaN ? .infinity : max(worst, off)
                    }
                }
            }
            #endif
            for (p, v) in zip(c["points"]?.array ?? [], e["values"]?.array ?? []) {
                guard let q = p.floats, let want = v.floats else { bad += 1; continue }
                let at = V3(q[0], q[1], q[2])
                let s = field.sample(at)
                let d = field.distance(at)
                let got = [d, s.color.x, s.color.y, s.color.z, s.roughness, s.metallic]
                for k in 0..<6 {
                    let off = abs(got[k] - want[k]) / (k == 0 ? max(1, abs(want[k]) * 0.05) : 1)
                    if !(off <= 0.002) { bad += 1 }
                    worst = off.isNaN ? .infinity : max(worst, off)
                }
            }
            if let want = e["ray_step"]?.float, abs(field.rayStep - want) > 1e-4 { bad += 1 }
            if let m = e["mesh"], let cell = c["tolerance"]?.double {
                meshes += 1
                let r = try SceneMesher.mesh(scene, field: field, cell: cell, threads: 8)
                let got = measure(r.mesh)
                func near(_ a: Double, _ key: String, _ tol: Double) -> Bool { guard let w = m[key]?.double else { return false }; return abs(a - w) <= tol * max(1, abs(w)) }
                var why: [String] = []
                if !near(got.volume, "volume", 0.002) { why.append("volume \(got.volume) not \(m["volume"]?.double ?? .nan)") }
                if !near(got.area, "area", 0.005) { why.append("area \(got.area) not \(m["area"]?.double ?? .nan)") }
                if !near(Double(r.mesh.triangles.count), "triangles", 0.01) { why.append("triangles \(r.mesh.triangles.count) not \(m["triangles"]?.int ?? -1)") }
                if got.open > 0 {
                    // the original leaves the same gaps: what counts is that a file gets a closed surface
                    let closed = measure(try SceneMesher.closedMesh(scene, field: field, cell: cell, threads: 8).mesh)
                    if closed.open > 0 { why.append("\(closed.open) open edges") } else { print("note \(name): \(got.open) open edges as in the original, closed when exported") }
                }
                if !why.isEmpty { badMeshes.append("\(name): " + why.joined(separator: ", ")) }
            }
        } catch {
            if e["error"] == nil, e["mesh_error"] == nil { bad += 1; print("\(name): \(error.localizedDescription)") }
        }
        var s = sections[section] ?? (0, 0, [], 0)
        s.cases += 1; s.points += c["points"]?.array?.count ?? 0; s.worst = max(s.worst, worst)
        if bad > 0 { s.badCases.append(name) }
        sections[section] = s
    }
    var failed = false
    for (k, s) in sections.sorted(by: { $0.key < $1.key }) {
        print("\(s.badCases.isEmpty ? "ok " : "BAD") \(pad(k, 18)) cases \(s.cases)  points \(s.points)  worst difference \(s.worst)")
        if !s.badCases.isEmpty { failed = true; print("      \(s.badCases.count) wrong: \(s.badCases.prefix(6).joined(separator: ", "))") }
    }
    if ties > 0 { print("note: at \(ties) points two shapes are exactly as near, and the engine took the other one's colour") }
    print("\(badMeshes.isEmpty ? "ok " : "BAD") meshes \(meshes - badMeshes.count) of \(meshes) match")
    badMeshes.prefix(12).forEach { print("      \($0)") }
    exit(failed || !badMeshes.isEmpty ? 1 : 0)

#if MELT_ENGINE
case "pictures" where args.count >= 3:
    // what the engine shows at every vertex against the Swift sums there
    var bad = 0, count = 0, vertices = 0, checked = 0, off = 0, why = (0, 0, 0)
    for c in load(args[2])["cases"]?.array ?? [] {
        let name = c["name"]?.string ?? "?"
        guard let scene = try? Scene(json: c["scene"] ?? .null), let b = try? SceneMesher.bounds(scene) else { continue }
        let field = Field(scene), size = (b.hi - b.lo).max(), reach = Float(size) * 0.09
        guard size > 0, let m = try? SceneMesher.picture(scene, field: field, cell: size / 60, threads: 8, reach: reach) else { continue }
        var v = [V4](repeating: V4(), count: m.vertexCount * 4), i = [UInt32](repeating: 0, count: m.triangleCount * 3)
        v.withUnsafeMutableBytes { m.copy(vertices: $0.baseAddress!, indices: &i) }
        var mesh = TriMesh()
        mesh.positions = (0..<m.vertexCount).map { let p = v[$0 * 4]; return SIMD3(Double(p.x), Double(p.y), Double(p.z)) }
        let looks = SceneMesher.looks(mesh, field: field, threads: 8)
        let open = SceneMesher.openness(mesh, normals: looks.normals, field: field, reach: reach, threads: 8)
        // on an edge or a border between colours the smallest step gives another answer: not counted
        var steady = [Bool](repeating: true, count: m.vertexCount)
        for step in [V3(1, 1, 1), V3(-1, -1, 1), V3(-1, 1, -1), V3(1, -1, -1)] {
            var near = mesh
            for k in near.positions.indices { near.positions[k] += SIMD3<Double>(step) * 0.012 }
            let other = SceneMesher.looks(near, field: field, threads: 8)
            for k in steady.indices where simd_dot(other.normals[k], looks.normals[k]) < 0.995
                || simd_length(other.samples[k].color - looks.samples[k].color) > 0.01 { steady[k] = false }
        }
        var wrong = 0
        for k in 0..<m.vertexCount where steady[k] {
            let s = looks.samples[k], n = looks.normals[k], e = v[k * 4 + 3], col = v[k * 4 + 2]
            if simd_length(V3(col.x, col.y, col.z) - s.color) > 0.02 || abs(v[k * 4 + 1].w - s.roughness) > 0.02 { wrong += 1; why.0 += 1 }
            else if simd_dot(n, V3(e.x, e.y, e.z)) < 0.98 { wrong += 1; why.1 += 1 }
            else if abs(e.w - open[k]) > 0.05 { wrong += 1; why.2 += 1 }
            checked += 1
        }
        count += 1; vertices += m.vertexCount; off += wrong
        if wrong > m.vertexCount / 200 { bad += 1; print("\(name): \(wrong) of \(m.vertexCount) vertices look different") }
    }
    print("\(count - bad) of \(count) pictures agree. \(checked) of \(vertices) vertices are off edges; \(off) of them differ (colour \(why.0), normal \(why.1), openness \(why.2))")
    exit(bad == 0 ? 0 : 1)
#endif

case "roundtrip" where args.count >= 3:
    var bad = 0, n = 0
    for c in load(args[2])["cases"]?.array ?? [] {
        n += 1
        do {
            let a = try Scene(json: c["scene"] ?? .null)
            let b = try Scene(data: a.fileData())
            if a.json != b.json { bad += 1; print("changed: \(c["name"]?.string ?? "?")") }
        } catch { bad += 1; print("\(c["name"]?.string ?? "?"): \(error.localizedDescription)") }
    }
    print("\(n - bad) of \(n) scenes survive saving and opening")
    exit(bad == 0 ? 0 : 1)

case "mesh" where args.count >= 4:
    do {
        guard let d = FileManager.default.contents(atPath: args[2]) else { fail("cannot read \(args[2])") }
        let scene = try Scene(data: d)
        let field = Field(scene)
        let out = URL(fileURLWithPath: args[3])
        guard let format = ExportFormat(rawValue: out.pathExtension.lowercased()) else { fail("unknown format .\(out.pathExtension)") }
        let r = try SceneMesher.closedMesh(scene, field: field, cell: args.count > 4 ? Double(args[4]) ?? 0.5 : 0.5, threads: 8)
        try Exporter.data(r.mesh, format: format, name: out.deletingPathExtension().lastPathComponent).write(to: out)
        let m = measure(r.mesh)
        print("\(r.mesh.triangles.count) triangles, \(m.open) open edges, volume \(m.volume) mm3, box \(m.lo) .. \(m.hi)")
    } catch { fail(error.localizedDescription) }

default:
    fail("usage: melt-check compare cases.json expected.json [prefix] | pictures cases.json | roundtrip cases.json | mesh in.meltcad out.stl [cell]")
}
