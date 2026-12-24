// The whole scene as one signed distance (sdf.rs): shapes melt into their group, groups (and
// their instances) melt into the scene one after the other.
//
// Measured millions of times from several threads: everything is laid out at init in flat
// buffers that are only read afterwards, so a call takes no lock, allocates nothing and touches
// no reference count. The distance path and the material path are written out separately so the
// first never does colour work.
import Foundation
import simd
#if MELT_ENGINE
import CMeltEngine
#endif

public struct Sample {
    public var dist: Float, color: V3, roughness: Float, metallic: Float
    /// The (group, shape) that is nearest; shape is nil for a linked copy.
    public var nearest: (group: Int, shape: Int?)?
}

/// One prepared shape with what its skip test needs.
private struct Item {
    var bound: Bound
    var k: Float
    /// `reach_mult * k` and `paint_far(k)`.
    var reach: Float, paint: Float
    var op: Op
    var shape: Int, group: Int
    /// Kept alive by `Field.owned`. Unmanaged: a retain per measurement would have every thread
    /// fighting over the same reference count.
    var prep: Unmanaged<Prepared>
}

private struct Block {
    var bound: Bound
    var reach: Float, paint: Float
    var skippable: Bool
    var first: Int, end: Int
}

/// The shapes of one source group: its blocks.
private struct Source {
    var first: Int, end: Int
    var bound: Bound
}

/// Where one copy of a group stands.
private struct Place {
    /// The group's sphere, carried here.
    var bound: Bound
    /// Rows of the inverse rotation, the move and `1 / scale`.
    var r0: V3, r1: V3, r2: V3, t: V3
    var invS: Float, s: Float
    /// False = the group as it is, measured at the point itself.
    var moved: Bool
    @inline(__always) func back(_ p: V3) -> V3 {
        let d = p - t
        return V3(dot3(r0, d), dot3(r1, d), dot3(r2, d)) * invS
    }
}

private struct Member {
    var source: Int
    var first: Int, end: Int
    var op: Op
    var k: Float, reach: Float, paint: Float
    var gi: Int, depth: Int
    var linked: Bool
    /// Nothing is nested below in the scene.
    var leaf: Bool
    /// Folded at once: a leaf, and nothing deeper follows in the resolved order either.
    var direct: Bool
}

/// A group whose nested groups are still being collected.
private struct OpenDistance {
    var depth: Int, op: Op, k: Float
    var acc: Float?
}
private struct OpenSample {
    var depth: Int, op: Op, k: Float
    var acc: Sample?
}

private func flat<T>(_ a: [T]) -> UnsafeBufferPointer<T> {
    let p = UnsafeMutableBufferPointer<T>.allocate(capacity: a.count)
    _ = p.initialize(from: a)
    return UnsafeBufferPointer(p)
}

/// The whole scene as one signed distance.
public final class Field: @unchecked Sendable {
    /// Ray step factor (below 1 when a shape is twisted).
    public let rayStep: Float

    private let owned: [Prepared]
    private let items: UnsafeBufferPointer<Item>
    private let blocks: UnsafeBufferPointer<Block>
    private let sources: UnsafeBufferPointer<Source>
    private let places: UnsafeBufferPointer<Place>
    private let members: UnsafeBufferPointer<Member>
    private let mode: BlendMode
    /// `mode == .Round`, decided once: `==` on an enum with String raw values compares strings.
    private let round: Bool, gooey: Bool
    /// The number of a group's first shape when all shapes of the scene are counted through.
    private let ownerBase: [Int]
    private let drip: Float, ripple: Float, safety: Float

    public init(_ scene: Scene) {
        let melt = scene.melt
        let rm = Accel.reachMult(melt.mode)
        var owned: [Prepared] = []
        var items: [Item] = []
        var blocks: [Block] = []
        var sources: [Source] = []
        var places: [Place] = []
        var members: [Member] = []
        var made: [Int: Int] = [:]
        // depth is at most 1 (the loader sees to it); hold to that here too
        func depthOf(_ g: Int) -> Int { min(max(scene.groups[g].depth, 0), 1) }

        for rg in scene.resolved() {
            let src: Int
            if let known = made[rg.src] {
                src = known
            } else {
                let group = scene.groups[rg.src]
                var shapes: [Shape] = []
                let itemBase = items.count
                for si in group.foldOrder {
                    let s = group.shapes[si]
                    if !s.solid { continue }
                    var insts = si < rg.shapeInsts.count ? rg.shapeInsts[si] : []
                    if insts.isEmpty { insts = [.identity] }
                    for inst in insts {
                        let prep = inst == .identity ? Prepared(s) : Prepared(s, carriedBy: inst)
                        owned.append(prep)
                        let k = s.blend * melt.amount
                        items.append(Item(
                            bound: inst.bound(Accel.shapeBound(s)), k: k, reach: rm * k, paint: Accel.paintFar(k),
                            op: s.op, shape: si, group: rg.src, prep: .passUnretained(prep)))
                        var member = s
                        member.pos = inst.apply(s.pos)
                        member.scale = s.scale * inst.s
                        shapes.append(member)
                    }
                }
                let info = Accel.groupInfo(shapes, melt)
                let blockBase = blocks.count
                for b in info.blocks {
                    let k = b.kmax * melt.amount
                    blocks.append(Block(
                        bound: b.bound, reach: rm * k, paint: Accel.paintFar(k), skippable: b.skippable,
                        first: itemBase + b.first, end: itemBase + b.first + b.count))
                }
                src = sources.count
                sources.append(Source(first: blockBase, end: blocks.count, bound: info.bound))
                made[rg.src] = src
            }
            let sphere = sources[src].bound
            let placeBase = places.count
            if rg.insts.isEmpty {
                places.append(Place(bound: sphere, r0: V3(), r1: V3(), r2: V3(), t: V3(), invS: 1, s: 1, moved: false))
            }
            for i in rg.insts {
                let mt = i.m.transposed
                places.append(Place(bound: i.bound(sphere), r0: mt.r0, r1: mt.r1, r2: mt.r2, t: i.t, invS: 1 / fmax2(i.s, 1e-6), s: i.s, moved: true))
            }
            let depth = depthOf(rg.gi)
            let leaf = rg.gi + 1 >= scene.groups.count || depthOf(rg.gi + 1) <= depth
            let k = scene.groupMeltReach(rg.gi) * melt.amount
            members.append(Member(
                source: src, first: placeBase, end: places.count, op: scene.groups[rg.gi].op,
                k: k, reach: rm * k, paint: Accel.paintFar(k), gi: rg.gi, depth: depth,
                linked: rg.linked, leaf: leaf, direct: leaf))
        }
        for i in members.indices where i + 1 < members.count {
            members[i].direct = members[i].leaf && members[i + 1].depth <= members[i].depth
        }

        self.owned = owned
        self.items = flat(items)
        self.blocks = flat(blocks)
        self.sources = flat(sources)
        self.places = flat(places)
        self.members = flat(members)
        mode = melt.mode
        if case .Round = melt.mode { round = true } else { round = false }
        if case .Gooey = melt.mode { gooey = true } else { gooey = false }
        var base = 0
        ownerBase = scene.groups.map { g in defer { base += g.shapes.count }; return base }
        drip = melt.drip
        ripple = melt.ripple
        safety = Field.dripSafety(melt.drip, melt.ripple)
        var step: Float = 1
        for g in scene.groups {
            for s in g.shapes where s.visible { step = fmin2(step, s.rayStepSafety) }
        }
        rayStep = step
    }

    #if MELT_ENGINE
    /// The same scene laid out for the Rust engine, for as long as `body` runs.
    func withEngineScene<R>(_ zones: [MeltZone], _ body: (UnsafePointer<MeltScene>) -> R) -> R {
        var numbers: [Float] = []
        var shapes: [MeltShape] = []
        shapes.reserveCapacity(items.count)
        for i in items { shapes.append(i.prep.takeUnretainedValue().engineShape(owner: 0, blend: i.k, bound: i.bound, numbers: &numbers)) }
        for n in shapes.indices { shapes[n].owner = Int32(ownerBase[items[n].group] + items[n].shape) }
        var insts: [MeltInst] = [], groups: [MeltGroup] = []
        for m in members {
            let from = insts.count
            for p in places[m.first..<m.end] where p.moved {
                let r = Mat3(p.r0, p.r1, p.r2).transposed
                insts.append(MeltInst(m: (r.r0.x, r.r0.y, r.r0.z, r.r1.x, r.r1.y, r.r1.z, r.r2.x, r.r2.y, r.r2.z), t: (p.t.x, p.t.y, p.t.z), s: p.s))
            }
            let own = sources[m.source]
            let first = own.first < own.end ? blocks[own.first].first : 0, end = own.first < own.end ? blocks[own.end - 1].end : 0
            groups.append(MeltGroup(first: UInt32(first), count: UInt32(end - first), inst_first: UInt32(from), inst_count: UInt32(insts.count - from),
                                    op: m.op.engineCode, blend: m.k, depth: Int32(m.depth), linked: m.linked ? 1 : 0, direct: m.direct ? 1 : 0))
        }
        let code: UInt32 = round ? 1 : (gooey ? (Field.hardSeams ? 3 : 2) : 0)
        return shapes.withUnsafeBufferPointer { s in groups.withUnsafeBufferPointer { g in insts.withUnsafeBufferPointer { i in
            zones.withUnsafeBufferPointer { z in numbers.withUnsafeBufferPointer { n in
                var scene = MeltScene(shapes: s.baseAddress, shape_count: s.count, groups: g.baseAddress, group_count: g.count,
                                      insts: i.baseAddress, inst_count: i.count, zones: z.baseAddress, zone_count: z.count,
                                      numbers: n.baseAddress, number_count: n.count, mode: code, drip: drip, ripple: ripple)
                return body(&scene)
            } }
        } } }
    }
    #endif

    deinit {
        items.deallocate()
        blocks.deallocate()
        sources.deallocate()
        places.deallocate()
        members.deallocate()
    }

    // MARK: the maths

    /// A soft minimum over a reach `k`, and how much of `a` it keeps (1 = all `a`).
    @inline(__always) public static func smin(_ a: Float, _ b: Float, _ k: Float, _ mode: BlendMode) -> (d: Float, keep: Float) {
        if k <= 1e-6 { return a < b ? (a, 1) : (b, 0) }
        switch mode {
        case .Smooth:
            let h = clampf(0.5 + 0.5 * (b - a) / k, 0, 1)
            return (b + (a - b) * h - k * h * (1 - h), h)
        case .Round:
            // a true circular fillet of radius r between the two surfaces
            let r = k * 1.3
            let d = fmax2(r, fmin2(a, b)) - hypotf(fmax2(r - a, 0), fmax2(r - b, 0))
            return (d, clampf(0.5 + 0.5 * (b - a) / r, 0, 1))
        case .Gooey:
            let kk = k * 6
            let h = fmax2(kk - abs(a - b), 0) / kk
            let m = h * h * h * 0.5
            let s = m * kk / 3
            return a < b ? (a - s, 1 - m * 0.5) : (b - s, m * 0.5)
        }
    }

    /// Frequency of the drip warp.
    static let dripFreq: Float = 0.12

    /// Shortens steps so the warped field is still safe to march.
    static func dripSafety(_ drip: Float, _ ripple: Float) -> Float {
        if drip <= 0 { return 1 }
        let slope = drip * 1.32 * dripFreq * ripple
        return 1 / (1 + slope * slope).squareRoot()
    }

    /// Moves a sample point down by an uneven amount, so melted edges hang in drips.
    @inline(__always) private func warp(_ p: V3) -> V3 {
        if drip <= 0 { return p }
        let f = Field.dripFreq * ripple
        let w = 0.5 + 0.5 * sinf(p.x * f + sinf(p.y * f * 1.3)) * cosf(p.y * f * 0.8 + cosf(p.x * f * 0.6))
        return V3(p.x, p.y, p.z + drip * w)
    }

    /// Colours are display-space: mix in linear light so bright ones have no dark seam.
    static func mix3(_ a: V3, _ b: V3, _ t: Float) -> V3 {
        if t <= 0 { return a }
        if t >= 1 { return b }
        func mix(_ a: Float, _ b: Float) -> Float {
            let a = powf(fmax2(a, 0), 2.2)
            let b = powf(fmax2(b, 0), 2.2)
            return powf(fmax2(a + (b - a) * t, 0), 1.0 / 2.2)
        }
        return V3(mix(a.x, b.x), mix(a.y, b.y), mix(a.z, b.z))
    }

    /// Whether something at least `lb` away cannot change the running distance `a`.
    @inline(__always) private func far(_ lb: Float, _ a: Float, _ op: Op, _ reach: Float, _ paint: Float) -> Bool {
        switch op {
        case .Intersect: return false
        case .Add:
            let need = reach + a + 0.02
            return lb >= (round ? fmax2(need, reach + 0.02) : need)
        case .Subtract:
            let need = reach + -a + 0.02
            return lb >= (round ? fmax2(need, reach + 0.02) : need)
        case .Paint: return lb >= paint
        }
    }

    // MARK: distance only

    @inline(__always) private func combine(_ a: Float, _ b: Float, _ op: Op, _ k: Float) -> Float {
        switch op {
        case .Add: return Field.smin(a, b, k, mode).d
        case .Subtract: return -Field.smin(-a, b, k, mode).d
        case .Intersect: return -Field.smin(-a, -b, k, mode).d
        case .Paint: return a
        }
    }

    /// The shapes of one group melted together.
    private func groupDistance(_ source: Int, _ p: V3) -> Float? {
        let first = sources[source].first, end = sources[source].end
        let multi = end - first > 1
        var acc: Float = 0
        var has = false
        for b in first..<end {
            let blk = blocks[b]
            if multi && blk.skippable && has && blk.bound.lower(p) >= fmax2(blk.reach + abs(acc) + 0.02, blk.paint) { continue }
            for i in blk.first..<blk.end {
                let op = items[i].op
                // stains have no geometry
                if case .Paint = op { continue }
                if has {
                    if far(items[i].bound.lower(p), acc, op, items[i].reach, items[i].paint) { continue }
                    let d = items[i].prep._withUnsafeGuaranteedRef { $0.distance(p) }
                    acc = combine(acc, d, op, items[i].k)
                } else if case .Add = op {
                    acc = items[i].prep._withUnsafeGuaranteedRef { $0.distance(p) }
                    has = true
                }
            }
        }
        return has ? acc : nil
    }

    @inline(__always) private func fold(_ target: inout Float?, _ value: Float, _ op: Op, _ k: Float) {
        if let a = target {
            target = combine(a, value, op, k)
        } else if case .Add = op {
            target = value
        }
    }

    private func close(_ outer: inout OpenDistance?, _ inner: inout OpenDistance?, _ root: inout Float?) {
        if let done = inner {
            inner = nil
            if let v = done.acc { fold(&outer!.acc, v, done.op, done.k) }
        } else if let done = outer {
            outer = nil
            if let v = done.acc { fold(&root, v, done.op, done.k) }
        }
    }

    public func distance(_ p: V3) -> Float {
        let p = warp(p)
        var root: Float?
        // the open groups (depth is at most 1)
        var outer: OpenDistance?, inner: OpenDistance?
        for m in 0..<members.count {
            let fg = members[m]
            for j in fg.first..<fg.end {
                while let top = inner ?? outer, top.depth >= fg.depth { close(&outer, &inner, &root) }
                if fg.leaf {
                    let parent: Float? = inner != nil ? inner!.acc : (outer != nil ? outer!.acc : root)
                    if let a = parent, far(places[j].bound.lower(p), a, fg.op, fg.reach, fg.paint) { continue }
                    // a stain over a whole group moves nothing
                    if fg.direct, case .Paint = fg.op { continue }
                }
                var own = places[j].moved ? groupDistance(fg.source, places[j].back(p)) : groupDistance(fg.source, p)
                if own != nil { own! *= places[j].s }
                if fg.direct {
                    if let v = own {
                        if inner != nil { fold(&inner!.acc, v, fg.op, fg.k) }
                        else if outer != nil { fold(&outer!.acc, v, fg.op, fg.k) }
                        else { fold(&root, v, fg.op, fg.k) }
                    }
                } else {
                    let open = OpenDistance(depth: fg.depth, op: fg.op, k: fg.k, acc: own)
                    if outer == nil { outer = open } else { inner = open }
                }
            }
        }
        while outer != nil { close(&outer, &inner, &root) }
        var out = root ?? 1e6
        if drip > 0 { out *= safety }
        return out
    }

    // MARK: distance and material

    /// The original's gooey style jumps from one colour to the other in the middle of a joint, which shows as a
    /// ragged line on a mesh. Here the colours meet halfway. On for comparing with the original's answers.
    nonisolated(unsafe) public static var hardSeams = false
    @inline(__always) private func soften(_ h: Float) -> Float {
        !gooey || Field.hardSeams ? h : h >= 0.5 ? 2 * h - 1 : 2 * h
    }

    /// Add `b` to `a`, carve it out, stain with it or keep the overlap.
    private func combine(_ a: Sample, _ b: Sample, _ op: Op, _ k: Float) -> Sample {
        switch op {
        case .Add:
            let (d, kept) = Field.smin(a.dist, b.dist, k, mode), h = soften(kept)
            return Sample(
                dist: d, color: Field.mix3(b.color, a.color, h),
                roughness: b.roughness + (a.roughness - b.roughness) * h,
                metallic: b.metallic + (a.metallic - b.metallic) * h,
                nearest: kept >= 0.5 ? a.nearest : b.nearest)
        case .Paint:
            // never changes the shape; inside the stain the surface takes its material
            let soft = fmax2(k * 0.35, 0.3)
            let w = clampf(0.5 - b.dist / soft, 0, 1)
            return Sample(
                dist: a.dist, color: Field.mix3(a.color, b.color, w),
                roughness: a.roughness + (b.roughness - a.roughness) * w,
                metallic: a.metallic + (b.metallic - a.metallic) * w,
                nearest: a.nearest)
        case .Intersect:
            let (d, kept) = Field.smin(-a.dist, -b.dist, k, mode), h = soften(kept)
            return Sample(
                dist: -d, color: Field.mix3(b.color, a.color, h),
                roughness: b.roughness + (a.roughness - b.roughness) * h,
                metallic: b.metallic + (a.metallic - b.metallic) * h,
                nearest: kept >= 0.5 ? a.nearest : b.nearest)
        case .Subtract:
            // where the cut is, the surface takes the colour of the cutter
            let (d, kept) = Field.smin(-a.dist, b.dist, k, mode), h = soften(kept)
            return Sample(
                dist: -d, color: Field.mix3(b.color, a.color, 1 - clampf(1 - h, 0, 1) * (1 - h)),
                roughness: a.roughness, metallic: a.metallic,
                nearest: kept > 0.5 ? a.nearest : b.nearest)
        }
    }

    private func groupSample(_ source: Int, _ p: V3) -> Sample? {
        let first = sources[source].first, end = sources[source].end
        let multi = end - first > 1
        var acc: Sample?
        for b in first..<end {
            let blk = blocks[b]
            if multi, blk.skippable, let a = acc, blk.bound.lower(p) >= fmax2(blk.reach + abs(a.dist) + 0.02, blk.paint) { continue }
            for i in blk.first..<blk.end {
                let op = items[i].op
                if let a = acc {
                    if far(items[i].bound.lower(p), a.dist, op, items[i].reach, items[i].paint) { continue }
                } else {
                    guard case .Add = op else { continue }
                }
                let me = items[i].prep._withUnsafeGuaranteedRef { s in
                    Sample(
                        dist: s.distance(p), color: s.color(at: p), roughness: s.material.roughness, metallic: s.material.metallic,
                        nearest: (items[i].group, items[i].shape))
                }
                if let a = acc { acc = combine(a, me, op, items[i].k) } else { acc = me }
            }
        }
        return acc
    }

    private func fold(_ target: inout Sample?, _ value: Sample, _ op: Op, _ k: Float) {
        if let a = target {
            target = combine(a, value, op, k)
        } else if case .Add = op {
            target = value
        }
    }

    private func close(_ outer: inout OpenSample?, _ inner: inout OpenSample?, _ root: inout Sample?) {
        if let done = inner {
            inner = nil
            if let v = done.acc { fold(&outer!.acc, v, done.op, done.k) }
        } else if let done = outer {
            outer = nil
            if let v = done.acc { fold(&root, v, done.op, done.k) }
        }
    }

    /// The distance, material and nearest shape at `p`.
    public func sample(_ p: V3) -> Sample {
        let p = warp(p)
        var root: Sample?
        var outer: OpenSample?, inner: OpenSample?
        for m in 0..<members.count {
            let fg = members[m]
            for j in fg.first..<fg.end {
                while let top = inner ?? outer, top.depth >= fg.depth { close(&outer, &inner, &root) }
                if fg.leaf {
                    let parent: Sample? = inner != nil ? inner!.acc : (outer != nil ? outer!.acc : root)
                    if let a = parent, far(places[j].bound.lower(p), a.dist, fg.op, fg.reach, fg.paint) { continue }
                }
                var own = groupSample(fg.source, places[j].moved ? places[j].back(p) : p)
                if own != nil {
                    own!.dist *= places[j].s
                    // a hit on a linked copy counts as the copy, not as the source's shapes
                    if fg.linked && own!.nearest != nil { own!.nearest = (fg.gi, nil) }
                }
                if fg.direct {
                    if let v = own {
                        if inner != nil { fold(&inner!.acc, v, fg.op, fg.k) }
                        else if outer != nil { fold(&outer!.acc, v, fg.op, fg.k) }
                        else { fold(&root, v, fg.op, fg.k) }
                    }
                } else {
                    let open = OpenSample(depth: fg.depth, op: fg.op, k: fg.k, acc: own)
                    if outer == nil { outer = open } else { inner = open }
                }
            }
        }
        while outer != nil { close(&outer, &inner, &root) }
        var out = root ?? Sample(dist: 1e6, color: V3(repeating: 0.8), roughness: 0.5, metallic: 0, nearest: nil)
        if drip > 0 { out.dist *= safety }
        return out
    }

    /// The first hit along a ray (sphere tracing), for picking.
    public func ray(_ origin: V3, _ dir: V3, max: Float) -> (t: Float, sample: Sample)? {
        var t: Float = 0
        // a twisted field may overstate the distance: shorter steps, more of them
        let twisted = rayStep < 0.999
        let minStep: Float = twisted ? 0.005 : 0.01
        for _ in 0..<(twisted ? 512 : 256) {
            let p = origin + dir * t
            let d = distance(p)
            if d < 0.02 * (1 + t * 0.002) { return (t, sample(p)) }
            t += fmax2(d * rayStep, minStep)
            if t > max { return nil }
        }
        return nil
    }
}
