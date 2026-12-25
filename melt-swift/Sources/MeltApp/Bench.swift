// Times what a drag feels like: from a change of the scene to the new picture data.
import Foundation
import MeltCore

enum Bench {
    static func run(_ files: [String]) -> Int32 {
        var scenes: [(String, MeltCore.Scene)] = [("welcome", Editor.welcomeScene())]
        for f in files {
            if let d = try? Data(contentsOf: URL(fileURLWithPath: f)), let s = try? MeltCore.Scene(data: d) {
                scenes.append((URL(fileURLWithPath: f).lastPathComponent, s))
            }
        }
        let threads = max(ProcessInfo.processInfo.activeProcessorCount - 2, 2)
        print("scene, shapes, cells, vertices, mesh ms, looks ms, whole ms")
        for (name, scene) in scenes {
            for cells in [48.0, 72.0, Preview.fineCells, 300.0] {
                func median(_ body: () -> Void) -> Double {
                    var t: [Double] = []
                    for _ in 0..<9 {
                        let a = DispatchTime.now().uptimeNanoseconds
                        body()
                        t.append(Double(DispatchTime.now().uptimeNanoseconds - a) / 1e6)
                    }
                    return t.sorted()[4]
                }
                guard let b = try? SceneMesher.bounds(scene) else { continue }
                let cell = max((b.hi - b.lo).max(), 1) / cells
                let field = Field(scene)
                guard let m = try? SceneMesher.mesh(scene, field: field, cell: cell, threads: threads).mesh else { continue }
                let mesh = median { _ = try? SceneMesher.mesh(scene, field: field, cell: cell, threads: threads) }
                let looks = median { _ = SceneMesher.looks(m, field: field, threads: threads) }
                let whole = median { _ = PreviewMesh.build(scene, cells: cells, threads: threads) }
                print("\(name), \(scene.groups.reduce(0) { $0 + $1.shapes.count }), \(Int(cells)), \(m.positions.count), "
                    + [mesh, looks, whole].map { String(format: "%.1f", $0) }.joined(separator: ", "))
            }
        }
        return 0
    }
}
