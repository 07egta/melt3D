// Model files (port of apps/meltcad/src/export_formats.rs): binary STL, OBJ, PLY and 3MF.
// Millimetres, Z up, as modelled.
import Foundation
import simd
import Compression

public enum ExportFormat: String, CaseIterable, Sendable {
    case stl, obj, ply, threeMF = "3mf"
    public var fileExtension: String { rawValue }
}

private func fin(_ x: Double) -> Double { x.isFinite ? x : 0 }

private func byte(_ v: Float) -> UInt8 { v.isFinite ? UInt8(clampf(v, 0, 1) * 255 + 0.5) : 0 }

private extension Data {
    mutating func le<T: FixedWidthInteger>(_ v: T) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    mutating func le(_ v: Float) { le(v.bitPattern) }
    mutating func text(_ s: String) { append(contentsOf: s.utf8) }
}

/// Text built as bytes: `String(format:)` per number is far too slow for big models.
private struct Writer {
    var bytes: [UInt8] = []
    let decimals: Int
    private let unit: Double

    init(_ mesh: TriMesh) {
        // more decimals for tiny models, so their corners stay apart
        var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
        for p in mesh.positions {
            for k in 0..<3 {
                let v = fin(p[k])
                lo[k] = min(lo[k], v)
                hi[k] = max(hi[k], v)
            }
        }
        let side = max(0, (hi - lo).max())
        decimals = side.isFinite && side > 0 ? 6 + Int(min(max((-log10(side)).rounded(.up), 0), 9)) : 6
        unit = pow(10, Double(decimals))
    }
    mutating func text(_ s: String) { bytes.append(contentsOf: s.utf8) }
    mutating func int(_ v: UInt64) {
        if v >= 10 { int(v / 10) }
        bytes.append(48 + UInt8(v % 10))
    }
    /// Up to `decimals` decimals, no trailing zeros.
    mutating func num(_ x: Double) {
        let s = (abs(fin(x)) * unit).rounded()
        guard s < 9e18 else { text(String(fin(x))); return }
        var v = UInt64(s)
        if x < 0 && v != 0 { bytes.append(45) }
        let u = UInt64(unit)
        int(v / u)
        v %= u
        if v == 0 { return }
        bytes.append(46)
        var place = u / 10
        while v > 0 {
            bytes.append(48 + UInt8(v / place))
            v %= place
            place /= 10
        }
    }
}

/// Text made safe for XML: markup escaped, characters XML cannot hold replaced.
private func xmlEscape(_ s: String) -> String {
    var out = ""
    for c in s.unicodeScalars {
        switch c {
        case "&": out += "&amp;"
        case "<": out += "&lt;"
        case ">": out += "&gt;"
        case "\"": out += "&quot;"
        case "'": out += "&apos;"
        default:
            if c.value < 0x20 || c.value == 0xFFFE || c.value == 0xFFFF { out += " " } else { out.unicodeScalars.append(c) }
        }
    }
    return out
}

public enum Exporter {
    /// The bytes of a model file. The mesh's colours, if it has any, go into the formats that can hold them.
    public static func data(_ mesh: TriMesh, format: ExportFormat, name: String) throws -> Data {
        guard !mesh.triangles.isEmpty, !mesh.positions.isEmpty else { throw SceneFileError("there is nothing to write") }
        let n = mesh.positions.count
        guard n < Int(Int32.max), mesh.triangles.count <= Int(UInt32.max / 4) else {
            throw SceneFileError("the model has too many triangles for this file")
        }
        guard mesh.triangles.allSatisfy({ Int($0.x) < n && Int($0.y) < n && Int($0.z) < n }) else {
            throw SceneFileError("the model has a triangle with an invalid vertex index")
        }
        let rgb: [SIMD3<UInt8>] = mesh.colors.count == n ? mesh.colors.map { SIMD3(byte($0.x), byte($0.y), byte($0.z)) } : []
        switch format {
        case .stl: return stl(mesh, name)
        case .obj: return obj(mesh, rgb, name)
        case .ply: return ply(mesh, rgb, name)
        case .threeMF: return try threeMF(mesh, rgb, name)
        }
    }

    private static func stl(_ mesh: TriMesh, _ name: String) -> Data {
        var out = Data(capacity: 84 + 50 * mesh.triangles.count)
        // the header must not start with "solid", or readers take the file for ASCII STL
        var header = Array("MELT3D \(name)".utf8.filter { $0 >= 0x20 && $0 < 0x7f }.prefix(80))
        header += [UInt8](repeating: 0, count: 80 - header.count)
        out.append(contentsOf: header)
        out.le(UInt32(mesh.triangles.count))
        for t in mesh.triangles {
            let a = mesh.positions[Int(t.x)], b = mesh.positions[Int(t.y)], c = mesh.positions[Int(t.z)]
            let cr = simd_cross(b - a, c - a)
            let l = simd_length(cr)
            let normal = l > 1e-30 ? cr / l : SIMD3<Double>(0, 0, 1)
            for p in [normal, a, b, c] {
                for k in 0..<3 { out.le(Float(fin(p[k]))) }
            }
            out.le(UInt16(0))
        }
        return out
    }

    private static func obj(_ mesh: TriMesh, _ rgb: [SIMD3<UInt8>], _ name: String) -> Data {
        var w = Writer(mesh)
        let object = String(name.map { $0.isWhitespace || $0.isNewline ? "_" : $0 })
        w.text("# Melt 3D\n# \(mesh.positions.count) vertices, \(mesh.triangles.count) triangles\no \(object.isEmpty ? "model" : object)\n")
        for (i, p) in mesh.positions.enumerated() {
            w.text("v ")
            w.num(p.x); w.text(" "); w.num(p.y); w.text(" "); w.num(p.z)
            if !rgb.isEmpty {
                for k in 0..<3 { w.text(" "); w.num((Double(rgb[i][k]) / 255 * 10000).rounded() / 10000) }
            }
            w.text("\n")
        }
        for t in mesh.triangles {
            w.text("f ")
            w.int(UInt64(t.x) + 1); w.text(" "); w.int(UInt64(t.y) + 1); w.text(" "); w.int(UInt64(t.z) + 1)
            w.text("\n")
        }
        return Data(w.bytes)
    }

    private static func ply(_ mesh: TriMesh, _ rgb: [SIMD3<UInt8>], _ name: String) -> Data {
        var out = Data(capacity: 300 + mesh.positions.count * 15 + mesh.triangles.count * 13)
        let comment = String(name.map { $0.isNewline ? " " : $0 })
        out.text("ply\nformat binary_little_endian 1.0\ncomment Melt 3D \(comment)\nelement vertex \(mesh.positions.count)\n")
        out.text("property float x\nproperty float y\nproperty float z\n")
        if !rgb.isEmpty { out.text("property uchar red\nproperty uchar green\nproperty uchar blue\n") }
        out.text("element face \(mesh.triangles.count)\nproperty list uchar int vertex_indices\nend_header\n")
        for (i, p) in mesh.positions.enumerated() {
            for k in 0..<3 { out.le(Float(fin(p[k]))) }
            if !rgb.isEmpty { out.append(contentsOf: [rgb[i].x, rgb[i].y, rgb[i].z]) }
        }
        for t in mesh.triangles {
            out.append(3)
            out.le(t.x); out.le(t.y); out.le(t.z)
        }
        return out
    }

    /// At most 16 base colours that stand for the vertex colours, and each vertex's index among them.
    private static func palette(_ rgb: [SIMD3<UInt8>]) -> (colors: [SIMD3<UInt8>], index: [Int]) {
        if rgb.isEmpty { return ([], []) }
        // group near-equal colours first (5 bits a channel), keeping each group's true average
        var bins: [Int: (sum: SIMD3<Int>, n: Int)] = [:]
        let key = rgb.map { Int($0.x >> 3) << 10 | Int($0.y >> 3) << 5 | Int($0.z >> 3) }
        for (c, k) in zip(rgb, key) {
            var b = bins[k] ?? (SIMD3<Int>(), 0)
            b.sum &+= SIMD3<Int>(truncatingIfNeeded: c)
            b.n += 1
            bins[k] = b
        }
        let list = bins.sorted { $0.value.n != $1.value.n ? $0.value.n > $1.value.n : $0.key < $1.key }
        let mean = list.map { $0.value.sum / $0.value.n }
        func dist(_ a: SIMD3<Int>, _ b: SIMD3<Int>) -> Int { let d = a &- b; return d.x * d.x + d.y * d.y + d.z * d.z }
        // the commonest colour, then whichever is farthest from those picked so far
        var picked = [mean[0]]
        var far = mean.map { dist($0, mean[0]) }
        while picked.count < 16 {
            var best = 0
            for i in far.indices where far[i] > far[best] { best = i }
            if far[best] < 24 * 24 { break }
            picked.append(mean[best])
            for i in far.indices { far[i] = min(far[i], dist(mean[i], mean[best])) }
        }
        var of: [Int: Int] = [:]
        for (i, e) in list.enumerated() {
            of[e.key] = picked.indices.min { dist(picked[$0], mean[i]) < dist(picked[$1], mean[i]) }!
        }
        return (picked.map { SIMD3<UInt8>(truncatingIfNeeded: $0) }, key.map { of[$0]! })
    }

    private static func threeMF(_ mesh: TriMesh, _ rgb: [SIMD3<UInt8>], _ name: String) throws -> Data {
        let (colors, index) = palette(rgb)
        // a triangle takes the colour two of its corners share, else its first corner's
        let classes: [Int] = colors.isEmpty ? [] : mesh.triangles.map { t in
            let a = index[Int(t.x)], b = index[Int(t.y)], c = index[Int(t.z)]
            return b == c ? b : a
        }
        // the commonest colour is the object's default, so its triangles need no attribute
        var main = 0
        if colors.count > 1 {
            var count = [Int](repeating: 0, count: colors.count)
            for c in classes { count[c] += 1 }
            for i in count.indices where count[i] > count[main] { main = i }
        }
        var w = Writer(mesh)
        let title = xmlEscape(name)
        w.text("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<model unit=\"millimeter\" xml:lang=\"en-US\" xmlns=\"http://schemas.microsoft.com/3dmanufacturing/core/2015/02\">\n<metadata name=\"Title\">\(title)</metadata>\n<metadata name=\"Application\">Melt 3D</metadata>\n<resources>\n")
        if !colors.isEmpty {
            w.text("<basematerials id=\"1\">\n")
            for (i, c) in colors.enumerated() {
                w.text("<base name=\"melt_\(i)\" displaycolor=\"#\(String(format: "%02X%02X%02X", c.x, c.y, c.z))\"/>\n")
            }
            w.text("</basematerials>\n<object id=\"2\" type=\"model\" name=\"\(title)\" pid=\"1\" pindex=\"\(main)\">\n")
        } else {
            w.text("<object id=\"2\" type=\"model\" name=\"\(title)\">\n")
        }
        w.text("<mesh>\n<vertices>\n")
        for p in mesh.positions {
            w.text("<vertex x=\""); w.num(p.x)
            w.text("\" y=\""); w.num(p.y)
            w.text("\" z=\""); w.num(p.z)
            w.text("\"/>\n")
        }
        w.text("</vertices>\n<triangles>\n")
        for (i, t) in mesh.triangles.enumerated() {
            w.text("<triangle v1=\""); w.int(UInt64(t.x))
            w.text("\" v2=\""); w.int(UInt64(t.y))
            w.text("\" v3=\""); w.int(UInt64(t.z))
            if !colors.isEmpty && classes[i] != main { w.text("\" pid=\"1\" p1=\""); w.int(UInt64(classes[i])) }
            w.text("\"/>\n")
        }
        w.text("</triangles>\n</mesh>\n</object>\n</resources>\n<build>\n<item objectid=\"2\"/>\n</build>\n</model>\n")
        let types = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"model\" ContentType=\"application/vnd.ms-package.3dmanufacturing-3dmodel+xml\"/></Types>"
        let rels = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Target=\"/3D/3dmodel.model\" Id=\"rel0\" Type=\"http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel\"/></Relationships>"
        return try archive([("[Content_Types].xml", Data(types.utf8)), ("_rels/.rels", Data(rels.utf8)), ("3D/3dmodel.model", Data(w.bytes))])
    }

    private static let crcTable: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? (c >> 1) ^ 0xEDB8_8320 : c >> 1 }
        return c
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        crcTable.withUnsafeBufferPointer { t in
            data.withUnsafeBytes { for b in $0 { crc = t[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) } }
        }
        return ~crc
    }

    /// Raw deflate (what ZIP wants), or nil when it would not be smaller.
    private static func deflate(_ data: Data) -> Data? {
        var out = Data(count: data.count)
        let n = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, dst.count,
                                          src.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n > 0 && n < data.count ? out.prefix(n) : nil
    }

    /// A ZIP archive: small files stored, big ones deflated. Names are ASCII.
    private static func archive(_ files: [(String, Data)]) throws -> Data {
        var out = Data(), central = Data()
        func u32(_ v: Int) throws -> UInt32 {
            guard let u = UInt32(exactly: v) else { throw SceneFileError("the model is too big for a 3MF file") }
            return u
        }
        for (name, data) in files {
            let offset = try u32(out.count)
            let packed = data.count > 4096 ? deflate(data) : nil
            let body = packed ?? data
            var head = Data()
            head.le(UInt16(20)); head.le(UInt16(0)) // version, flags
            head.le(UInt16(packed == nil ? 0 : 8))
            head.le(UInt16(0)); head.le(UInt16(0x21)) // time, date (1980-01-01)
            head.le(crc32(data))
            head.le(try u32(body.count)); head.le(try u32(data.count))
            head.le(UInt16(name.utf8.count)); head.le(UInt16(0))
            out.le(UInt32(0x0403_4b50))
            out.append(head)
            out.text(name)
            out.append(body)
            central.le(UInt32(0x0201_4b50))
            central.le(UInt16(20))
            central.append(head)
            central.append(contentsOf: [UInt8](repeating: 0, count: 10)) // comment, disk, attributes
            central.le(offset)
            central.text(name)
        }
        let cdOffset = try u32(out.count), cdSize = try u32(central.count)
        out.append(central)
        out.le(UInt32(0x0605_4b50)); out.le(UInt32(0))
        out.le(UInt16(files.count)); out.le(UInt16(files.count))
        out.le(cdSize); out.le(cdOffset)
        out.le(UInt16(0))
        return out
    }
}
