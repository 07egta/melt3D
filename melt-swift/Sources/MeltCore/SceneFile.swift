// Reading and writing `.meltcad` files. The format is the Rust app's: one JSON object with
// `groups`, `melt`, `env`, ... Every record keeps the JSON it came from (`raw`), and saving only
// overwrites the fields this port understands.
import Foundation

public struct SceneFileError: Error, LocalizedError, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public let maxGroups = 96
public let maxShapes = 512
let maxOutline = 64
let maxPath = 48
let maxInstances = 256
/// The largest project file that is read.
let maxProjectBytes = 256 * 1024 * 1024

// MARK: - reading

/// Reads fields of one JSON object and names the field that is wrong or missing.
private struct Reader {
    let o: [String: JSONValue]
    let at: String
    init(_ v: JSONValue, _ at: String) throws {
        guard let o = v.object else { throw SceneFileError("\(at) is not an object") }
        self.o = o
        self.at = at
    }
    private func bad(_ key: String) -> SceneFileError { SceneFileError("\(at).\(key) is missing or has the wrong type") }
    func has(_ key: String) -> Bool { !(o[key] ?? .null).isNull }
    func need<T>(_ key: String, _ read: (JSONValue) -> T?) throws -> T {
        guard let v = o[key], let t = read(v) else { throw bad(key) }
        return t
    }
    /// A field that may be left out, but must be right when it is there.
    func opt<T>(_ key: String, _ d: T, _ read: (JSONValue) -> T?) throws -> T { o[key] == nil ? d : try need(key, read) }
}

private func f(_ v: JSONValue) -> Float? { v.float }
private func b(_ v: JSONValue) -> Bool? { v.bool }
private func s(_ v: JSONValue) -> String? { v.string }
private func i(_ v: JSONValue) -> Int? { v.int.flatMap { $0 >= 0 ? $0 : nil } }
private func u32(_ v: JSONValue) -> UInt32? { v.int.flatMap { UInt32(exactly: $0) } }
private func v2(_ v: JSONValue) -> V2? { v.floats.flatMap { $0.count == 2 ? V2($0[0], $0[1]) : nil } }
private func v3(_ v: JSONValue) -> V3? { v.floats.flatMap { $0.count == 3 ? V3($0[0], $0[1], $0[2]) : nil } }
private func v4(_ v: JSONValue) -> V4? { v.floats.flatMap { $0.count == 4 ? V4($0[0], $0[1], $0[2], $0[3]) : nil } }
private func list<T>(_ one: @escaping (JSONValue) -> T?) -> (JSONValue) -> [T]? {
    { v in
        guard let a = v.array else { return nil }
        let r = a.compactMap(one)
        return r.count == a.count ? r : nil
    }
}
private func named<T: RawRepresentable>(_ t: T.Type) -> (JSONValue) -> T? where T.RawValue == String {
    { $0.string.flatMap(T.init(rawValue:)) }
}

extension Material {
    init(json: JSONValue, at: String) throws {
        let r = try Reader(json, at)
        self.init()
        color = try r.opt("color", color, v3)
        roughness = try r.opt("roughness", roughness, f)
        metallic = try r.opt("metallic", metallic, f)
        glow = try r.opt("glow", glow, f)
        glass = try r.opt("glass", glass, f)
        iridescence = try r.opt("iridescence", iridescence, f)
        coat = try r.opt("coat", coat, f)
        translucency = try r.opt("translucency", translucency, f)
        color2 = try r.opt("color2", color2, v3)
        gradient = try r.opt("gradient", gradient, f)
        gradAxis = try r.opt("grad_axis", gradAxis, i)
        gradFlip = try r.opt("grad_flip", gradFlip, b)
        gradLocal = try r.opt("grad_local", gradLocal, b)
        gradSoft = try r.opt("grad_soft", gradSoft, f)
        gradFrom = try r.opt("grad_from", gradFrom, f)
        gradTo = try r.opt("grad_to", gradTo, f)
    }
    func json(over raw: JSONValue?) -> JSONValue {
        var o = raw?.object ?? [:]
        o["color"] = .v3(color); o["roughness"] = .f(roughness); o["metallic"] = .f(metallic)
        o["glow"] = .f(glow); o["glass"] = .f(glass); o["iridescence"] = .f(iridescence)
        o["coat"] = .f(coat); o["translucency"] = .f(translucency)
        o["color2"] = .v3(color2); o["gradient"] = .f(gradient); o["grad_axis"] = .number(Double(gradAxis))
        o["grad_flip"] = .bool(gradFlip); o["grad_local"] = .bool(gradLocal)
        o["grad_soft"] = .f(gradSoft); o["grad_from"] = .f(gradFrom); o["grad_to"] = .f(gradTo)
        return .object(o)
    }
}

extension Pattern {
    /// `nil` for a pattern that cannot be read: it is dropped, as in the Rust app.
    init?(json: JSONValue) {
        guard let o = json.object, o.count == 1, let (name, body) = o.first, let r = try? Reader(body, "pattern") else { return nil }
        do {
            switch name {
            case "Mirror": self = .mirror(axes: try r.need("axes", list(b)), centre: try r.need("centre", b))
            case "Rect": self = .rect(counts: try r.need("counts", list(i)), spacing: try r.need("spacing", v3))
            case "Circular":
                self = .circular(count: try r.need("count", i), angle: try r.need("angle", f), axis: try r.need("axis", i),
                                 centre: try r.need("centre", v3), rotate: try r.need("rotate", b))
            case "Path":
                let mode = try r.need("mode", s)
                guard mode == "Even" || mode == "Step" else { return nil }
                self = .path(source: try r.need("source", u32), count: try r.need("count", i), even: mode == "Even",
                             step: try r.need("step", f), align: try r.need("align", b))
            case "Geometry":
                guard let src = r.o["source"]?.object, src.count == 1, let (k, v) = src.first, let id = u32(v), k == "Shape" || k == "Group" else { return nil }
                self = .geometry(source: k == "Shape" ? .shape(id) : .group(id), orient: try r.need("orient", b))
            default: return nil
            }
        } catch { return nil }
        if case .mirror(let axes, _) = self, axes.count != 3 { return nil }
        if case .rect(let counts, _) = self, counts.count != 3 { return nil }
    }
    var json: JSONValue {
        func n(_ v: Int) -> JSONValue { .number(Double(v)) }
        switch self {
        case .mirror(let axes, let centre): return .object(["Mirror": .object(["axes": .array(axes.map { .bool($0) }), "centre": .bool(centre)])])
        case .rect(let counts, let spacing): return .object(["Rect": .object(["counts": .array(counts.map(n)), "spacing": .v3(spacing)])])
        case .circular(let count, let angle, let axis, let centre, let rotate):
            return .object(["Circular": .object(["count": n(count), "angle": .f(angle), "axis": n(axis), "centre": .v3(centre), "rotate": .bool(rotate)])])
        case .path(let source, let count, let even, let step, let align):
            return .object(["Path": .object(["source": n(Int(source)), "count": n(count), "mode": .string(even ? "Even" : "Step"), "step": .f(step), "align": .bool(align)])])
        case .geometry(let source, let orient):
            let src: JSONValue
            switch source {
            case .shape(let u): src = .object(["Shape": n(Int(u))])
            case .group(let u): src = .object(["Group": n(Int(u))])
            }
            return .object(["Geometry": .object(["source": src, "orient": .bool(orient)])])
        }
    }
}

extension Shape {
    init(json: JSONValue, at: String) throws {
        let r = try Reader(json, at)
        self.init()
        raw = r.o
        name = try r.need("name", s)
        kind = try r.need("kind", named(Kind.self))
        size = try r.need("size", v3)
        round = try r.need("round", f)
        pos = try r.need("pos", v3)
        rot = try r.need("rot", v3)
        scale = try r.need("scale", v3)
        op = try r.need("op", named(Op.self))
        blend = try r.need("blend", f)
        material = try Material(json: try r.need("material") { $0 }, at: "\(at).material")
        visible = try r.need("visible", b)
        guide = try r.opt("guide", false, b)
        outline = try r.need("outline", list(v2))
        params = try r.opt("params", params, v4)
        path = try r.opt("path", [], list(v4))
        outline2 = try r.opt("outline2", [], list(v2))
        shell = try r.opt("shell", 0, f)
        // an unknown corner style is a round one
        corner = Corner(rawValue: try r.opt("corner", "Round", s)) ?? .Round
        uid = try r.opt("uid", 0, u32)
        if r.has("deformation") {
            let d = try Reader(try r.need("deformation") { $0 }, "\(at).deformation")
            let t = try Reader(try d.need("twist") { $0 }, "\(at).deformation.twist")
            var w = Twist()
            let axis = try t.opt("axis", "Z", s)
            guard let k = ["X", "Y", "Z"].firstIndex(of: axis) else { throw SceneFileError("\(at).deformation.twist.axis is unknown") }
            w.axis = k
            w.reverse = try t.opt("reverse", w.reverse, b)
            w.degrees = try t.opt("degrees", w.degrees, f)
            w.begin = try t.opt("begin", w.begin, f)
            w.end = try t.opt("end", w.end, f)
            w.lower = try t.opt("lower", w.lower, f)
            w.upper = try t.opt("upper", w.upper, f)
            twist = w
        }
        if r.has("ripple") {
            let t = try Reader(try r.need("ripple") { $0 }, "\(at).ripple")
            var w = Ripple()
            w.mode = try t.opt("mode", w.mode, named(RippleMode.self))
            w.height = try t.opt("height", w.height, f)
            w.spacing = try t.opt("spacing", w.spacing, f)
            w.count = try t.opt("count", w.count, i)
            w.direction = try t.opt("direction", w.direction, f)
            w.edgeFade = try t.opt("edge_fade", w.edgeFade, f)
            w.preserveOutline = try t.opt("preserve_outline", w.preserveOutline, b)
            w.detail = try t.opt("detail", w.detail, i)
            ripple = w
        }
        if r.has("face_melt") {
            let t = try Reader(try r.need("face_melt") { $0 }, "\(at).face_melt")
            faceMelt.face = try t.opt("face", 0, i)
            faceMelt.amount = try t.opt("amount", 0, f)
            faceMelt.reach = try t.opt("reach", 0, f)
        }
        curveHandles = try r.opt("curve_handles", [], list { v in
            guard let h = try? Reader(v, "handle") else { return nil }
            var c = CurveHandles()
            guard let mode = try? h.opt("mode", c.mode, named(CurveNodeMode.self)), let a = try? h.opt("incoming", c.incoming, v3),
                  let z = try? h.opt("outgoing", c.outgoing, v3) else { return nil }
            c.mode = mode; c.incoming = a; c.outgoing = z
            return c
        })
        pattern = r.o["pattern"].flatMap(Pattern.init(json:))
    }

    var json: JSONValue {
        var o = raw
        func set(_ key: String, _ v: JSONValue?) { o[key] = v }
        o["name"] = .string(name); o["kind"] = .string(kind.rawValue); o["size"] = .v3(size); o["round"] = .f(round)
        o["pos"] = .v3(pos); o["rot"] = .v3(rot); o["scale"] = .v3(scale); o["op"] = .string(op.rawValue); o["blend"] = .f(blend)
        o["material"] = material.json(over: raw["material"])
        o["visible"] = .bool(visible)
        set("guide", guide ? .bool(true) : nil)
        o["outline"] = .array(outline.map { .v2($0) }); o["params"] = .v4(params)
        o["path"] = .array(path.map { .v4($0) }); o["outline2"] = .array(outline2.map { .v2($0) })
        o["shell"] = .f(shell); o["corner"] = .string(corner.rawValue)
        set("uid", uid == 0 ? nil : .number(Double(uid)))
        set("deformation", twist.map { w in
            .object(["twist": .object(["axis": .string(["X", "Y", "Z"][min(max(w.axis, 0), 2)]), "reverse": .bool(w.reverse), "degrees": .f(w.degrees),
                                       "begin": .f(w.begin), "end": .f(w.end), "lower": .f(w.lower), "upper": .f(w.upper)])])
        })
        set("ripple", ripple.map { w in
            .object(["mode": .string(w.mode.rawValue), "height": .f(w.height), "spacing": .f(w.spacing), "count": .number(Double(w.count)),
                     "direction": .f(w.direction), "edge_fade": .f(w.edgeFade), "preserve_outline": .bool(w.preserveOutline), "detail": .number(Double(w.detail))])
        })
        set("face_melt", faceMelt.isOff ? nil : .object(["face": .number(Double(faceMelt.face)), "amount": .f(faceMelt.amount), "reach": .f(faceMelt.reach)]))
        set("curve_handles", curveHandles.isEmpty ? nil : .array(curveHandles.map {
            .object(["mode": .string($0.mode.rawValue), "incoming": .v3($0.incoming), "outgoing": .v3($0.outgoing)])
        }))
        set("pattern", pattern?.json)
        return .object(o)
    }
}

extension Group {
    /// A group record, as in a scene file or in the shape library.
    public init(json: JSONValue, at: String = "group") throws {
        let r = try Reader(json, at)
        self.init()
        raw = r.o
        raw["shapes"] = nil
        name = try r.need("name", s)
        op = try r.need("op", named(Op.self))
        blend = try r.need("blend", f)
        visible = try r.need("visible", b)
        shapes = try r.need("shapes", \.array).enumerated().map { try Shape(json: $1, at: "\(at).shapes[\($0)]") }
        depth = try r.opt("depth", 0, i)
        uid = try r.opt("uid", 0, u32)
        if r.has("instance_of") { instanceOf = try r.need("instance_of", u32) }
        if r.has("xform") {
            let t = try Reader(try r.need("xform") { $0 }, "\(at).xform")
            xform.pos = try t.opt("pos", xform.pos, v3)
            xform.rot = try t.opt("rot", xform.rot, v3)
            xform.scale = try t.opt("scale", xform.scale, f)
        }
        pattern = r.o["pattern"].flatMap(Pattern.init(json:))
    }
    public var json: JSONValue {
        var o = raw
        o["name"] = .string(name); o["op"] = .string(op.rawValue); o["blend"] = .f(blend); o["visible"] = .bool(visible)
        o["shapes"] = .array(shapes.map(\.json))
        o["depth"] = depth == 0 ? nil : .number(Double(depth))
        o["uid"] = uid == 0 ? nil : .number(Double(uid))
        o["instance_of"] = instanceOf.map { .number(Double($0)) }
        o["xform"] = xform == Xform() ? nil : .object(["pos": .v3(xform.pos), "rot": .v3(xform.rot), "scale": .f(xform.scale)])
        o["pattern"] = pattern?.json
        return .object(o)
    }
}

extension Scene {
    /// A scene from the text of a file, with every number made safe. A file that breaks the limits
    /// is refused whole, so nothing is lost by saving over it.
    public init(data: Data) throws {
        guard data.count <= maxProjectBytes else { throw SceneFileError("The file is too big") }
        let top: JSONValue
        do { top = try JSONValue.parse(data) } catch { throw SceneFileError("This is not a Melt 3D file (it is not valid JSON)") }
        try self.init(json: top)
    }
    public init(json: JSONValue) throws {
        let r = try Reader(json, "scene")
        self.init()
        raw = r.o
        raw["groups"] = nil
        groups = try r.need("groups", \.array).enumerated().map { try Group(json: $1, at: "groups[\($0)]") }
        if let m = r.o["melt"] {
            let t = try Reader(m, "melt")
            melt.mode = try t.need("mode", named(BlendMode.self))
            melt.amount = try t.need("amount", f)
            melt.drip = try t.need("drip", f)
            melt.ripple = try t.need("ripple", f)
        }
        if let e = r.o["env"] {
            let t = try Reader(e, "env")
            env.skyTop = try t.opt("sky_top", env.skyTop, v3)
            env.skyHorizon = try t.opt("sky_horizon", env.skyHorizon, v3)
            env.skyBottom = try t.opt("sky_bottom", env.skyBottom, v3)
            env.backdrop = try t.opt("backdrop", env.backdrop, v3)
            env.exposure = try t.opt("exposure", env.exposure, f)
            env.grid = try t.opt("grid", env.grid, b)
            env.floor = try t.opt("floor", env.floor, b)
            env.shadow = try t.opt("shadow", env.shadow, f)
            env.ambient = try t.opt("ambient", env.ambient, f)
            env.lights = try t.opt("lights", env.lights, list { v in
                guard let l = try? Reader(v, "light"), let yaw = l.o["yaw"]?.float, let pitch = l.o["pitch"]?.float,
                      let power = l.o["power"]?.float, let color = l.o["color"].flatMap(v3) else { return nil }
                return Light(yaw: yaw, pitch: pitch, power: power, color: color)
            })
        }
        guard groups.count <= maxGroups else { throw SceneFileError("This project has \(groups.count) groups (maximum \(maxGroups)). Nothing was loaded.") }
        let count = groups.reduce(0) { $0 + $1.shapes.count }
        guard count <= maxShapes else { throw SceneFileError("This project has \(count) shapes (maximum \(maxShapes)). Nothing was loaded.") }
        sanitize()
    }
    public var json: JSONValue {
        var o = raw
        o["groups"] = .array(groups.map(\.json))
        var m = raw["melt"]?.object ?? [:]
        m["mode"] = .string(melt.mode.rawValue); m["amount"] = .f(melt.amount); m["drip"] = .f(melt.drip); m["ripple"] = .f(melt.ripple)
        o["melt"] = .object(m)
        var e = raw["env"]?.object ?? [:]
        e["sky_top"] = .v3(env.skyTop); e["sky_horizon"] = .v3(env.skyHorizon); e["sky_bottom"] = .v3(env.skyBottom); e["backdrop"] = .v3(env.backdrop)
        e["exposure"] = .f(env.exposure); e["grid"] = .bool(env.grid); e["floor"] = .bool(env.floor)
        e["shadow"] = .f(env.shadow); e["ambient"] = .f(env.ambient)
        e["lights"] = .array(env.lights.map { .object(["yaw": .f($0.yaw), "pitch": .f($0.pitch), "power": .f($0.power), "color": .v3($0.color)]) })
        o["env"] = .object(e)
        return .object(o)
    }
    public func fileData() throws -> Data { try json.data() }

    // MARK: - making every number safe

    /// Clamp every number to a range the renderer and the mesher cope with (`Scene::sanitize`).
    public mutating func sanitize() {
        func fix(_ v: inout Float, _ lo: Float, _ hi: Float, _ d: Float) { v = v.isFinite ? clampf(v, lo, hi) : d }
        func fix3(_ v: inout V3, _ lo: Float, _ hi: Float, _ d: Float) { for k in 0..<3 { fix(&v[k], lo, hi, d) } }
        func fixPattern(_ p: inout Pattern?) {
            switch p {
            case .rect(var counts, var spacing):
                counts = counts.map { min(max($0, 1), 64) }
                fix3(&spacing, -5000, 5000, 40)
                p = .rect(counts: counts, spacing: spacing)
            case .circular(let count, var angle, let axis, var centre, let rotate):
                fix(&angle, -3600, 3600, 360)
                fix3(&centre, -5000, 5000, 0)
                p = .circular(count: min(max(count, 1), maxInstances), angle: angle, axis: min(axis, 2), centre: centre, rotate: rotate)
            case .path(let source, let count, let even, var step, let align):
                fix(&step, 0.1, 5000, 20)
                p = .path(source: source, count: min(max(count, 1), maxInstances), even: even, step: step, align: align)
            default: break
            }
        }
        var prev = -1
        for g in groups.indices {
            groups[g].depth = max(0, min(groups[g].depth, prev + 1, 1))
            prev = groups[g].depth
        }
        fix(&melt.amount, 0, 10, 1)
        fix(&melt.drip, 0, 40, 0)
        fix(&melt.ripple, 0.3, 4, 1)
        fix3(&env.skyTop, 0, 1, 0.5); fix3(&env.skyHorizon, 0, 1, 0.5); fix3(&env.skyBottom, 0, 1, 0.5); fix3(&env.backdrop, 0, 1, 0.5)
        fix(&env.exposure, 0.2, 4, 1); fix(&env.shadow, 0, 1, 1); fix(&env.ambient, 0, 3, 1)
        env.lights = Array(env.lights.prefix(3))
        for l in env.lights.indices {
            fix(&env.lights[l].yaw, -3600, 3600, 0); fix(&env.lights[l].pitch, -89, 89, 45); fix(&env.lights[l].power, 0, 4, 1)
            fix3(&env.lights[l].color, 0, 1, 1)
        }
        // a copied group or shape carries its original's uid: the first one in the list keeps it
        var groupUids = Set<UInt32>(), shapeUids = Set<UInt32>()
        for g in groups.indices {
            if groups[g].uid != 0, !groupUids.insert(groups[g].uid).inserted { groups[g].uid = 0 }
            fix(&groups[g].blend, 0, 200, 0)
            fixPattern(&groups[g].pattern)
            fix3(&groups[g].xform.pos, -5000, 5000, 0); fix3(&groups[g].xform.rot, -3600, 3600, 0); fix(&groups[g].xform.scale, 0.01, 100, 1)
            if groups[g].instanceOf != nil { groups[g].shapes = [] }
            for k in groups[g].shapes.indices {
                var s = groups[g].shapes[k]
                if s.uid != 0, !shapeUids.insert(s.uid).inserted { s.uid = 0 }
                fix3(&s.size, 0.01, 2000, 10)
                fix(&s.round, 0, 500, 0); fix(&s.blend, 0, 200, 0)
                fix3(&s.pos, -5000, 5000, 0); fix3(&s.rot, -3600, 3600, 0); fix3(&s.scale, 0.01, 100, 1)
                fix3(&s.material.color, 0, 1, 0.8); fix3(&s.material.color2, 0, 1, 0.8)
                fix(&s.material.roughness, 0, 1, 0.5); fix(&s.material.metallic, 0, 1, 0); fix(&s.material.glow, 0, 4, 0)
                fix(&s.material.glass, 0, 1, 0); fix(&s.material.iridescence, 0, 1, 0); fix(&s.material.coat, 0, 1, 0)
                fix(&s.material.translucency, 0, 1, 0); fix(&s.material.gradient, 0, 1, 0)
                s.material.gradAxis = min(s.material.gradAxis, 2)
                fix(&s.material.gradSoft, 0, 1, 0.7); fix(&s.material.gradFrom, 0, 1, 0); fix(&s.material.gradTo, 0, 1, 1)
                if var t = s.twist {
                    fix(&t.degrees, 0, 1440, 90); fix(&t.begin, 0, 0.98, 0); fix(&t.end, t.begin + 0.02, 1, 1)
                    fix(&t.lower, 0, 2, 0); fix(&t.upper, 0, 2, 1)
                    s.twist = t
                }
                if var r = s.ripple {
                    fix(&r.height, 0, 40, 2); fix(&r.spacing, 0.5, 200, 12)
                    r.count = min(max(r.count, 1), 32); r.detail = min(max(r.detail, 1), 4)
                    if r.direction.isFinite {
                        let m = fmodf(r.direction, 360)
                        r.direction = m < 0 ? m + 360 : m
                    } else { r.direction = 0 }
                    fix(&r.edgeFade, 0.05, 1, 0.35)
                    s.ripple = r
                }
                func fixOutline(_ o: inout [V2]) {
                    o = Array(o.prefix(maxOutline))
                    for q in o.indices { fix(&o[q].x, -2000, 2000, 0); fix(&o[q].y, -2000, 2000, 0) }
                }
                fixOutline(&s.outline)
                if s.outline.count < 3 { s.outline = [V2(-15, -15), V2(15, -15), V2(0, 15)] }
                for q in 0..<4 { fix(&s.params[q], -5000, 5000, 0) }
                if s.kind == .Curve {
                    fix(&s.size.y, 0.45, 1, 1); fix(&s.size.z, 1, 2, 1); fix(&s.params.z, 0, 1, 0)
                }
                fix(&s.shell, 0, 500, 0)
                fixPattern(&s.pattern)
                fixOutline(&s.outline2)
                if s.kind.usesOutline2, s.outline2.count < 3 { s.outline2 = s.kind.defaultOutline2 }
                s.path = Array(s.path.prefix(s.guide ? maxOutline : maxPath))
                for q in s.path.indices {
                    for a in 0..<3 { fix(&s.path[q][a], -5000, 5000, 0) }
                    fix(&s.path[q].w, 0.1, 500, 5)
                }
                if s.kind.usesPath, s.path.count < 2 { s.path = s.kind.defaultPath }
                s.curveHandles = Array(s.curveHandles.prefix(s.path.count))
                for q in s.curveHandles.indices {
                    fix3(&s.curveHandles[q].incoming, -5000, 5000, 0); fix3(&s.curveHandles[q].outgoing, -5000, 5000, 0)
                }
                groups[g].shapes[k] = s
            }
        }
    }
}
