//! The distance to every kind of shape, eight points at a time. The formulas are those of melt3D
//! (sdf.rs, prims.rs, corner.rs, cad.rs, curve.rs, deform.rs, ripple.rs); what does not depend on
//! the point is worked out once, when the shape is made.

use crate::abi::{self, Scene};
use crate::lanes::{F, M, N, P, dot, dot2, len, less};
use std::f32::consts::{PI, TAU};

/// Half the square root of two: a bevel that leans at 45 degrees.
const S: f32 = 0.707_106_77;
/// 2 sqrt(2) / 3: the sideways part of a tetrahedron face normal.
const TET: f32 = 0.942_809_04;
const SQRT3_2: f32 = 0.866_025_4;

type V2 = [f32; 2];
type V3 = [f32; 3];

fn sub3(a: V3, b: V3) -> V3 {
    [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
}
fn dot3(a: V3, b: V3) -> f32 {
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}
fn cross(a: V3, b: V3) -> V3 {
    [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]
}
fn norm(a: V3) -> V3 {
    let l = dot3(a, a).sqrt();
    if l > 1e-12 { a.map(|v| v / l) } else { [0.0, 0.0, 1.0] }
}
fn unit(v: V2) -> V2 {
    let l = v[0].hypot(v[1]);
    if l < 1e-9 { [0.0; 2] } else { [v[0] / l, v[1] / l] }
}
fn xyz(p: [f32; 4]) -> V3 {
    [p[0], p[1], p[2]]
}
fn count(v: f32, lo: f32, hi: f32, d: f32) -> f32 {
    if v.is_finite() { (v + 0.5).floor().max(lo).min(hi) } else { d }
}

/// Two distances at right angles, their shared edge rounded by `r` (both already moved in by `r`).
#[inline(always)]
fn rounded(a: F, b: F, r: f32) -> F {
    a.max(b).min(F::all(0.0)) + a.pos().hypot(b.pos()) - r
}
/// The same with the edge cut off flat.
#[inline(always)]
fn cut_pair(a: F, b: F, c: f32) -> F {
    a.max(b).max((a + b + c) * S)
}

// ---------------------------------------------------------------- flat outlines

/// One side of an outline, from its corner `v` to the one before.
struct Side {
    v: V2,
    e: V2,
    /// 1 / |e|^2
    inv: f32,
    /// Height of the corner before.
    before: f32,
    /// False for a side on the axis of a turned profile: no surface there.
    solid: bool,
}

fn sides(v: &[V2], solid: impl Fn(usize, usize) -> bool) -> Vec<Side> {
    let n = v.len();
    (0..n)
        .map(|i| {
            let j = (i + n - 1) % n;
            let e = [v[j][0] - v[i][0], v[j][1] - v[i][1]];
            Side { v: v[i], e, inv: 1.0 / (e[0] * e[0] + e[1] * e[1]).max(1e-12), before: v[j][1], solid: solid(i, j) }
        })
        .collect()
}

/// Signed distance to a closed outline (negative inside).
#[inline(always)]
fn polygon(s: &[Side], x: F, y: F) -> F {
    if s.len() < 3 {
        return F::all(1e9);
    }
    let mut d = F::all(1e18);
    let mut inside = M::no();
    for s in s {
        let (wx, wy) = (x - s.v[0], y - s.v[1]);
        if s.solid {
            let t = ((wx * s.e[0] + wy * s.e[1]) * s.inv).clamp(0.0, 1.0);
            let (bx, by) = (wx - t * s.e[0], wy - t * s.e[1]);
            d = d.min(bx * bx + by * by);
        }
        let above = wy.ge(F::all(0.0));
        let below = y.lt(F::all(s.before));
        let left = (wy * s.e[0]).gt(wx * s.e[1]);
        // crossed when all three agree
        inside = inside.xor(above.xor(below).or(above.xor(left)).not());
    }
    let d = d.sqrt();
    inside.pick(-d, d)
}

/// A convex corner cut off flat.
struct Cut {
    at: V2,
    t1: V2,
    /// Points out of the cut.
    n: V2,
    /// Half the shorter side.
    most: f32,
}

fn cut_of(prev: V2, cur: V2, next: V2, orient: f32) -> Option<Cut> {
    let t1 = unit([cur[0] - prev[0], cur[1] - prev[1]]);
    let t2 = unit([next[0] - cur[0], next[1] - cur[1]]);
    if (t1[0] * t2[1] - t1[1] * t2[0]) * orient <= 1e-4 {
        return None;
    }
    let l1 = (cur[0] - prev[0]).hypot(cur[1] - prev[1]);
    let l2 = (next[0] - cur[0]).hypot(next[1] - cur[1]);
    let e = unit([t1[0] + t2[0], t1[1] + t2[1]]);
    Some(Cut { at: cur, t1, n: [e[1] * orient, -e[0] * orient], most: (l1 * 0.5).min(l2 * 0.5) })
}

/// Every convex corner of an outline. On the axis of a turned profile the other half mirrors it.
fn cuts(v: &[V2], orient: f32, axis: bool) -> Vec<Cut> {
    let n = v.len();
    if n < 3 {
        return Vec::new();
    }
    (0..n)
        .filter_map(|i| {
            let (a, b, e) = (v[(i + n - 1) % n], v[i], v[(i + 1) % n]);
            let (mut prev, mut next) = (a, e);
            if axis {
                let on = |p: V2| p[0] <= 1e-4;
                if on(b) && on(a) && on(e) {
                    return None;
                }
                if on(b) && on(a) {
                    prev = [-e[0], e[1]];
                } else if on(b) && on(e) {
                    next = [-a[0], a[1]];
                }
            }
            cut_of(prev, b, next, orient)
        })
        .collect()
}

#[inline(always)]
fn cut_corners(mut d: F, cuts: &[Cut], x: F, y: F, c: F) -> F {
    for k in cuts {
        let leg = c.min(F::all(k.most));
        // from the start of the cut
        let (px, py) = (x - k.at[0], y - k.at[1]);
        let g = (px + leg * k.t1[0]) * k.n[0] + (py + leg * k.t1[1]) * k.n[1];
        let cut = d.max(g.min(leg - px.hypot(py)));
        d = leg.gt(F::all(1e-6)).pick(cut, d);
    }
    d
}

/// Where each corner goes when every side moves in by 1.
fn inset_dirs(v: &[V2], orient: f32, axis: bool) -> Vec<V2> {
    let n = v.len();
    (0..n)
        .map(|i| {
            let (prev, cur, next) = (v[(i + n - 1) % n], v[i], v[(i + 1) % n]);
            let t1 = unit([cur[0] - prev[0], cur[1] - prev[1]]);
            let t2 = unit([next[0] - cur[0], next[1] - cur[1]]);
            let mut n1 = [-t1[1] * orient, t1[0] * orient];
            let mut n2 = [-t2[1] * orient, t2[0] * orient];
            if axis {
                let a = prev[0] <= 1e-4 && cur[0] <= 1e-4;
                let b = cur[0] <= 1e-4 && next[0] <= 1e-4;
                if a && !b {
                    n1 = [-n2[0], n2[1]];
                } else if !a && b {
                    n2 = [-n1[0], n1[1]];
                } else if a && b {
                    n1 = [0.0; 2];
                    n2 = [0.0; 2];
                }
            }
            let den = (1.0 + n1[0] * n2[0] + n1[1] * n2[1]).max(0.1);
            [(n1[0] + n2[0]) / den, (n1[1] + n2[1]) / den]
        })
        .collect()
}

/// An outline as extrusions and turned profiles use it: plain, rounded or with its corners cut.
struct Outline {
    sides: Vec<Side>,
    cuts: Vec<Cut>,
    cut: f32,
    /// Moved in by this much (and to be grown by it again).
    inset: f32,
}

impl Outline {
    fn new(v: &[V2], a: &abi::Shape, round: f32, inset: f32, axis: bool) -> Outline {
        let solid = |i: usize, j: usize| !(axis && v[i][0] <= 1e-4 && v[j][0] <= 1e-4);
        if a.chamfer != 0 && round > 0.0 {
            return Outline { sides: sides(v, solid), cuts: cuts(v, a.orient, axis), cut: round, inset: 0.0 };
        }
        if inset > 0.0 && v.len() >= 3 {
            let dirs = inset_dirs(v, a.orient, axis);
            let moved: Vec<V2> = v.iter().zip(&dirs).map(|(p, d)| [p[0] + d[0] * inset, p[1] + d[1] * inset]).collect();
            return Outline { sides: sides(&moved, solid), cuts: Vec::new(), cut: 0.0, inset };
        }
        Outline { sides: sides(v, solid), cuts: Vec::new(), cut: 0.0, inset: 0.0 }
    }
    #[inline(always)]
    fn distance(&self, x: F, y: F) -> F {
        let d = polygon(&self.sides, x, y);
        if self.cuts.is_empty() { d } else { cut_corners(d, &self.cuts, x, y, F::all(self.cut)) }
    }
}

/// A flat triangle, measured with its winding.
struct Tri {
    p: [V2; 3],
    e: [V2; 3],
    inv: [f32; 3],
    s: f32,
}

impl Tri {
    fn new(p: [V2; 3]) -> Tri {
        let e: [V2; 3] = std::array::from_fn(|i| [p[(i + 1) % 3][0] - p[i][0], p[(i + 1) % 3][1] - p[i][1]]);
        let s = if e[0][0] * e[2][1] - e[0][1] * e[2][0] < 0.0 { -1.0 } else { 1.0 };
        Tri { p, e, inv: e.map(|e| 1.0 / (e[0] * e[0] + e[1] * e[1]).max(1e-12)), s }
    }
    /// The triangle shrunk about its incentre `c`.
    fn shrunk(p: [V2; 3], c: V2, k: f32) -> Tri {
        Tri::new(p.map(|p| [c[0] + (p[0] - c[0]) * k, c[1] + (p[1] - c[1]) * k]))
    }
    #[inline(always)]
    fn distance(&self, x: F, y: F) -> F {
        let mut d = F::all(f32::MAX);
        let mut side = F::all(f32::MAX);
        for i in 0..3 {
            let (vx, vy) = (x - self.p[i][0], y - self.p[i][1]);
            let e = self.e[i];
            let t = ((vx * e[0] + vy * e[1]) * self.inv[i]).clamp(0.0, 1.0);
            let (qx, qy) = (vx - t * e[0], vy - t * e[1]);
            d = d.min(qx * qx + qy * qy);
            side = side.min((vx * e[1] - vy * e[0]) * self.s);
        }
        -d.sqrt() * side.sgn()
    }
}

// ---------------------------------------------------------------- regular outlines

/// Turning by whole steps of a regular n-gon.
struct Turns {
    n: f32,
    /// Cosine and sine of `k` steps.
    cs: Vec<V2>,
}

impl Turns {
    fn new(n: f32) -> Turns {
        let step = TAU / n;
        Turns { n, cs: (0..n as usize).map(|k| [(k as f32 * step).cos(), (k as f32 * step).sin()]).collect() }
    }
    /// The point turned to the corner (on +X) it is nearest to; with `half`, to the nearest face.
    #[inline(always)]
    fn fold(&self, x: F, y: F, half: bool) -> (F, F) {
        let n = self.cs.len();
        let a = y.atan2(x) * (self.n / TAU);
        let k = if half { a.floor() } else { (a + 0.5).floor() }.get();
        let pick: [V2; N] = std::array::from_fn(|i| self.cs[(k[i] as i32).rem_euclid(n as i32) as usize]);
        let (c, s) = (F::of(pick.map(|v| v[0])), F::of(pick.map(|v| v[1])));
        let (u, v) = (x * c + y * s, y * c - x * s);
        if half {
            // the face's middle lies half a step on
            let h = PI / self.n;
            (u * h.cos() + v * h.sin(), (v * h.cos() - u * h.sin()).abs())
        } else {
            (u, v)
        }
    }
}

/// Signed distance to a regular n-gon with circumradius `r`, from a point folded to a face.
#[inline(always)]
fn ngon(fx: F, fy: F, r: f32, an: f32) -> F {
    let px = fx - r * an.cos();
    let ky = r * an.sin();
    let py = fy - ky + (F::all(ky) - fy).clamp(0.0, ky);
    px.hypot(py) * px.sgn()
}

struct Star {
    r: f32,
    ex: f32,
    ey: f32,
    inv: f32,
}

impl Star {
    fn new(r: f32, n: f32, ratio: f32) -> Star {
        let an = PI / n;
        let (ex, ey) = (ratio * r * an.cos() - r, ratio * r * an.sin());
        Star { r, ex, ey, inv: 1.0 / (ex * ex + ey * ey).max(1e-12) }
    }
    /// From a point folded to a tip.
    #[inline(always)]
    fn distance(&self, px: F, py: F) -> F {
        let (px, py) = (px - self.r, py.abs());
        let t = ((px * self.ex + py * self.ey) * self.inv).clamp(0.0, 1.0);
        let d = (px - t * self.ex).hypot(py - t * self.ey);
        (py * self.ex - px * self.ey).gt(F::all(0.0)).pick(-d, d)
    }
}

/// Cuts the symmetric tip at `(r, 0)` with a line across X.
#[inline(always)]
fn cut_tip(d: F, px: F, py: F, r: f32, leg: f32, da: f32) -> F {
    let x = px - r;
    d.max((x - leg * da).min(-x.hypot(py) + leg))
}

// ---------------------------------------------------------------- triangles in space

struct Tri3 {
    p: [V3; 3],
    e: [V3; 3],
    inv: [f32; 3],
    side: [V3; 3],
    n: V3,
    inv_n: f32,
}

impl Tri3 {
    fn new(p: [V3; 3]) -> Tri3 {
        let e: [V3; 3] = std::array::from_fn(|i| sub3(p[(i + 1) % 3], p[i]));
        let n = cross(e[0], sub3(p[0], p[2]));
        Tri3 { p, e, inv: e.map(|e| 1.0 / dot3(e, e).max(1e-12)), side: e.map(|e| cross(e, n)), n, inv_n: 1.0 / dot3(n, n).max(1e-12) }
    }
    /// Distance without a sign.
    #[inline(always)]
    fn distance(&self, q: P) -> F {
        let w: [P; 3] = std::array::from_fn(|i| less(q, self.p[i]));
        let mut over = F::all(0.0);
        let mut edge = F::all(f32::MAX);
        for i in 0..3 {
            over = over + dot(w[i], self.side[i]).sgn();
            let t = (dot(w[i], self.e[i]) * self.inv[i]).clamp(0.0, 1.0);
            let r: P = std::array::from_fn(|a| t * self.e[i][a] - w[i][a]);
            edge = edge.min(dot2(r, r));
        }
        let h = dot(w[0], self.n);
        over.ge(F::all(2.0)).pick(h * h * self.inv_n, edge).sqrt()
    }
}

// ---------------------------------------------------------------- pipes

/// One span of a pipe: a ball at either end and the cone between them.
struct Span {
    a: V3,
    ra: f32,
    rb: f32,
    ba: V3,
    l2: f32,
    il2: f32,
    rr: f32,
    a2: f32,
    /// One end swallows the other: just this ball.
    ball: Option<(V3, f32)>,
    /// Along, sideways, up; for a section that is not round.
    frame: Option<[V3; 3]>,
    /// How far it melts into the span before.
    blend: f32,
}

impl Span {
    fn new(a: [f32; 4], b: [f32; 4], blend: f32, shaped: bool) -> Span {
        let ba = sub3(xyz(b), xyz(a));
        let l2 = dot3(ba, ba);
        let rr = a[3] - b[3];
        let a2 = l2 - rr * rr;
        let ball = (l2 < 1e-4 || a2 < 1e-4).then(|| if a[3] >= b[3] { (xyz(a), a[3]) } else { (xyz(b), b[3]) });
        let frame = (shaped && l2.sqrt() >= 1e-4).then(|| {
            let along = norm(ba);
            // near vertical the reference turns over slowly: a hard switch would twist the section
            let w = ((along[2].abs() - 0.80) / 0.18).clamp(0.0, 1.0);
            let w = w * w * (3.0 - 2.0 * w);
            let side = norm(cross([0.0, w, 1.0 - w], along));
            [along, side, cross(along, side)]
        });
        Span { a: xyz(a), ra: a[3], rb: b[3], ba, l2, il2: 1.0 / l2.max(1e-12), rr, a2, ball, frame, blend }
    }
    #[inline(always)]
    fn cone(&self, q: P) -> F {
        if let Some((c, r)) = self.ball {
            return len(less(q, c)) - r;
        }
        let pa = less(q, self.a);
        let y = dot(pa, self.ba);
        let z = y - self.l2;
        let w: P = std::array::from_fn(|i| pa[i] * self.l2 - y * self.ba[i]);
        let x2 = dot2(w, w);
        let (y2, z2) = (y * y * self.l2, z * z * self.l2);
        let k = x2 * (self.rr * self.rr).copysign(self.rr);
        let end = (x2 + z2).sqrt() * self.il2 - self.rb;
        let start = (x2 + y2).sqrt() * self.il2 - self.ra;
        let mid = ((x2 * (self.a2 * self.il2)).sqrt() + y * self.rr) * self.il2 - self.ra;
        let at_start = (y.sgn() * y2 * self.a2).lt(k);
        let at_end = (z.sgn() * z2 * self.a2).gt(k);
        at_end.pick(end, at_start.pick(start, mid))
    }
    #[inline(always)]
    fn distance(&self, q: P, aspect: f32, square: bool) -> F {
        let Some([along, side, up]) = self.frame else { return self.cone(q) };
        let v = less(q, self.a);
        let (x, y) = (dot(v, side) / aspect, dot(v, up));
        let out = if square { (x.sq().sq() + y.sq().sq()).sqrt().sqrt() } else { x.hypot(y) };
        let t = dot(v, along);
        let q2: P = std::array::from_fn(|i| t * along[i] + out * side[i] + self.a[i]);
        self.cone(q2) * aspect
    }
}

struct Pipe {
    spans: Vec<Span>,
    /// A sphere around every eight spans; empty when they do not help.
    runs: Vec<[f32; 4]>,
    kmax: f32,
    closed: Option<f32>,
    aspect: f32,
    square: bool,
    wall: f32,
    /// Flat ends: a point, the way out, how far beyond the point.
    ends: Option<[(V3, V3, f32); 2]>,
}

const RUN: usize = 8;

#[inline(always)]
fn joint(a: F, b: F, k: f32) -> F {
    if k <= 1e-6 {
        return a.min(b);
    }
    let h = ((b - a) * (0.5 / k) + 0.5).clamp(0.0, 1.0);
    b + (a - b) * h - h * k * (-h + 1.0)
}

impl Pipe {
    fn new(s: &Scene, a: &abi::Shape) -> Option<Pipe> {
        let path = s.items::<4>(a.path);
        if path.len() < 2 {
            return None;
        }
        let blends = s.items::<1>(a.blends);
        let aspect = if a.size[1].is_finite() { a.size[1].clamp(0.45, 1.0) } else { 1.0 };
        let square = a.size[2].is_finite() && a.size[2] >= 1.5;
        let closed = a.params[0].is_finite() && a.params[0] > 0.5;
        let flat = if a.params[2].is_finite() { a.params[2].clamp(0.0, 1.0) } else { 0.0 };
        let shaped = aspect < 0.9999 || square;
        let spans: Vec<Span> = path.windows(2).enumerate().map(|(i, w)| Span::new(w[0], w[1], blends.get(i).map_or(0.0, |b| b[0]), shaped)).collect();
        let runs = s.items::<4>(a.spheres);
        // a rounded square reaches out of the spheres' simple scaling
        let useful = !square && runs.len() >= 2 && runs.len() == spans.len().div_ceil(RUN) && a.curve_kmax.is_finite();
        let n = path.len();
        let ends = (!closed && flat > 0.0).then(|| {
            let end = |at: [f32; 4], from: [f32; 4]| (xyz(at), norm(sub3(xyz(at), xyz(from))), (1.0 - flat) * at[3]);
            [end(path[0], path[1]), end(path[n - 1], path[n - 2])]
        });
        Some(Pipe {
            spans,
            runs: if useful { runs } else { Vec::new() },
            kmax: a.curve_kmax,
            closed: closed.then_some(a.curve_closed),
            aspect,
            square,
            wall: if a.shell.is_finite() { a.shell.max(0.0) } else { 0.0 },
            ends,
        })
    }

    fn distance(&self, q: P) -> F {
        let mut d = F::all(1e6);
        let (mut first, mut last) = (F::all(0.0), F::all(0.0));
        // the span `last` belongs to
        let mut prev = usize::MAX;
        let mut has_first = false;
        let mut skip = [false; 16];
        if !self.runs.is_empty() && self.runs.len() <= skip.len() {
            // leave out the runs that are too far from all eight points
            let mut low = [F::all(0.0); 16];
            let mut known = F::all(1e6);
            for (g, s) in self.runs.iter().enumerate() {
                let dc = len(less(q, xyz(*s)));
                let l = dc - s[3];
                low[g] = l.gt(F::all(0.0)).pick(l * self.aspect, l);
                known = known.min(dc + s[3] + 0.01);
            }
            for g in 0..self.runs.len() {
                skip[g] = low[g].ge(known + self.kmax).every();
            }
        }
        for (i, s) in self.spans.iter().enumerate() {
            if skip[(i / RUN).min(15)] {
                continue;
            }
            let one = s.distance(q, self.aspect, self.square);
            d = d.min(one);
            if i > 0 && prev == i - 1 {
                d = d.min(joint(last, one, s.blend));
            }
            if i == 0 {
                first = one;
                has_first = true;
            }
            prev = i;
            last = one;
        }
        if let Some(k) = self.closed
            && has_first
            && prev + 1 == self.spans.len()
        {
            d = d.min(joint(last, first, k));
        }
        if self.wall > 0.0 {
            d = (d + self.wall * 0.5).abs() - self.wall * 0.5;
        }
        if let Some(ends) = &self.ends {
            for (at, out, more) in ends {
                d = d.max(dot(less(q, *at), *out) - *more);
            }
        }
        d
    }
}

// ---------------------------------------------------------------- sweeps

struct Leg {
    a: V3,
    ab: V3,
    inv: f32,
    r: V2,
    tan: V3,
    nrm: V3,
    bin: V3,
}

struct Sweep {
    legs: Vec<Leg>,
    outline: Vec<V2>,
    sides: Vec<Side>,
    dirs: Vec<V2>,
    cuts: Vec<Cut>,
    round: f32,
    limit: f32,
    chamfer: bool,
}

impl Sweep {
    fn distance(&self, q: P) -> F {
        // the nearest point on the line, point by point
        let mut best = F::all(f32::MAX);
        let (mut at, mut t) = (F::all(0.0), F::all(0.0));
        for (i, l) in self.legs.iter().enumerate() {
            let ap = less(q, l.a);
            let u = (dot(ap, l.ab) * l.inv).clamp(0.0, 1.0);
            let c: P = std::array::from_fn(|k| ap[k] - u * l.ab[k]);
            let d2 = dot2(c, c);
            let m = d2.lt(best);
            best = m.pick(d2, best);
            at = m.pick(F::all(i as f32), at);
            t = m.pick(u, t);
        }
        let at = at.get().map(|v| v as usize);
        let of = |f: &dyn Fn(&Leg) -> f32| F::of(at.map(|i| f(&self.legs[i])));
        let vec = |f: &dyn Fn(&Leg) -> V3| -> P { std::array::from_fn(|k| of(&|l| f(l)[k])) };
        let (a, ab, tan) = (vec(&|l| l.a), vec(&|l| l.ab), vec(&|l| l.tan));
        let r = (of(&|l| l.r[0]) + of(&|l| l.r[1]) * t).abs().max(F::all(1e-3));
        let from: P = std::array::from_fn(|k| q[k] - a[k]);
        let d: P = std::array::from_fn(|k| from[k] - ab[k] * t);
        let (u, v) = (dot2(d, vec(&|l| l.nrm)) / r, dot2(d, vec(&|l| l.bin)) / r);
        let d2 = if self.chamfer && self.round > 0.0 {
            cut_corners(polygon(&self.sides, u, v), &self.cuts, u, v, F::all(self.round) / r) * r
        } else if self.round > 0.0 && self.limit > 0.0 {
            let rr = (F::all(self.round) / r).min(F::all(self.limit));
            (self.inset(u, v, rr) - rr) * r
        } else {
            polygon(&self.sides, u, v) * r
        };
        // flat end caps
        let first = F::of(at.map(|i| if i == 0 { 0.0 } else { 1.0 }));
        let last = F::of(at.map(|i| if i + 1 == self.legs.len() { 1.0 } else { 0.0 }));
        let mut axial = first.lt(F::all(0.5)).and(t.le(F::all(0.0))).pick(-dot2(from, tan), F::all(-1e5));
        let past: P = std::array::from_fn(|k| from[k] - ab[k]);
        axial = last.gt(F::all(0.5)).and(t.ge(F::all(1.0))).pick(axial.max(dot2(past, tan)), axial);
        rounded(d2, axial, 0.0) * SWEEP_SAFETY
    }

    /// The outline with every side moved in by its own `rr` per point.
    fn inset(&self, x: F, y: F, rr: F) -> F {
        let n = self.outline.len();
        let corner = |i: usize| [rr * self.dirs[i][0] + self.outline[i][0], rr * self.dirs[i][1] + self.outline[i][1]];
        let mut d = F::all(1e18);
        let mut inside = M::no();
        let mut vj = corner(n - 1);
        for i in 0..n {
            let vi = corner(i);
            let (ex, ey) = (vj[0] - vi[0], vj[1] - vi[1]);
            let (wx, wy) = (x - vi[0], y - vi[1]);
            let t = ((wx * ex + wy * ey) / (ex * ex + ey * ey).max(F::all(1e-12))).clamp(0.0, 1.0);
            let (bx, by) = (wx - ex * t, wy - ey * t);
            d = d.min(bx * bx + by * by);
            let above = y.ge(vi[1]);
            let below = y.lt(vj[1]);
            let left = (ex * wy).gt(ey * wx);
            inside = inside.xor(above.xor(below).or(above.xor(left)).not());
            vj = vi;
        }
        let d = d.sqrt();
        inside.pick(-d, d)
    }
}

/// Bends and twists of a sweep's frame make its distance overshoot.
const SWEEP_SAFETY: f32 = 0.7;

// ---------------------------------------------------------------- every kind

struct Vase {
    n: f32,
    amp: f32,
    h: f32,
    safety: f32,
}

impl Vase {
    /// The radius after the waves.
    #[inline(always)]
    fn warp(&self, r: F, q: P) -> F {
        let t = (q[2] / self.h + 0.5).clamp(0.0, 1.0);
        let g = (r / 5.0).clamp(0.0, 1.0);
        let gate = g * g * (-g * 2.0 + 3.0);
        let u = (t / 0.12).clamp(0.0, 1.0);
        let eased = u * u * (-u * 2.0 + 3.0);
        let s = (t * PI).sin();
        let envelope = eased * (s * s * 0.5 + 0.5);
        let phase = q[1].atan2(q[0]) * self.n + t * (TAU * 0.4);
        r - envelope * self.amp * gate * phase.sin()
    }
}

// a scene has a few hundred of these at most, and they are read far more often than they are moved
#[allow(clippy::large_enum_variant)]
enum Body {
    Sphere(f32),
    Box {
        b: V3,
        r: f32,
    },
    CutBox {
        b: V3,
        c: f32,
    },
    /// A profile of radius and height: cylinders.
    Rod {
        r: f32,
        h: f32,
        round: f32,
        cut: bool,
    },
    Torus {
        r: f32,
        tube: f32,
    },
    Cone {
        r: f32,
        h: f32,
        inv: f32,
    },
    ConeTri {
        t: Tri,
        cuts: Vec<Cut>,
        c: f32,
        grow: f32,
    },
    Extrude {
        o: Outline,
        hh: f32,
        r: f32,
        puff: f32,
        cut: bool,
    },
    Prism {
        turns: Turns,
        r: f32,
        an: f32,
        hh: f32,
        round: f32,
        tip: Option<(f32, f32, f32)>,
    },
    Octa {
        s: f32,
        grow: f32,
    },
    CutOcta {
        s: f32,
        c: f32,
    },
    Tetra {
        off: f32,
        faces: [Tri3; 4],
        grow: f32,
    },
    CutTetra {
        off: f32,
        c: f32,
    },
    Pyramid {
        turns: Turns,
        a: f32,
        e: f32,
        zb: f32,
        zt: f32,
        l: f32,
        tri: Tri3,
        grow: f32,
    },
    CutPyramid {
        turns: Turns,
        a: f32,
        h: f32,
        l: f32,
        an: f32,
        c: f32,
    },
    Capsule {
        hl: f32,
        r: f32,
    },
    Hemi {
        r: f32,
        rad: f32,
        lift: f32,
        rim: f32,
    },
    CutHemi {
        r: f32,
        c: f32,
    },
    /// Middle radius of the wall and half its width (or the whole rod).
    Tube {
        mid: f32,
        hw: f32,
        solid: Option<f32>,
        hh: f32,
        round: f32,
        cut: bool,
    },
    Wedge {
        t: Tri,
        cuts: Vec<Cut>,
        c: f32,
        d: f32,
        round: f32,
    },
    Star {
        turns: Turns,
        star: Star,
        hh: f32,
        round: f32,
        tip: Option<(f32, f32, f32)>,
    },
    Revolve {
        o: Outline,
        vase: Option<Vase>,
        wedge: Option<(f32, f32, bool)>,
    },
    Loft {
        a: Vec<Side>,
        b: Vec<Side>,
        h: f32,
        r: f32,
        cut: bool,
    },
    Sweep(Sweep),
    Pipe(Pipe),
    /// Nothing that can be measured: this far away.
    None(f32),
}

fn vase_of(a: &abi::Shape) -> Option<Vase> {
    let n = if a.params[1].is_finite() { a.params[1].round().clamp(0.0, 16.0) } else { 0.0 };
    let amp = if a.params[2].is_finite() { a.params[2].clamp(0.0, 6.0) } else { 0.0 };
    if n < 1.0 || amp <= 0.0 {
        return None;
    }
    let h = if a.params[3].is_finite() { a.params[3].clamp(1.0, 380.0) } else { 100.0 };
    Some(Vase { n, amp, h, safety: 1.0 / (1.0 + amp * (n / 5.0 + 17.0 / h + 0.30)) })
}

fn body(scene: &Scene, a: &abi::Shape) -> Body {
    let s = a.size;
    let round = if a.round.is_finite() { a.round.max(0.0) } else { 0.0 };
    let cut = a.chamfer != 0;
    let ch = cut && round > 0.0;
    match a.kind {
        0 => Body::Sphere(s[0]),
        1 => {
            let b = s.map(|v| v * 0.5);
            let r = round.min(b[0]).min(b[1]).min(b[2]);
            if cut { Body::CutBox { b, c: r } } else { Body::Box { b, r } }
        }
        2 => Body::Rod { r: s[0], h: s[1] * 0.5, round: round.min(s[0]).min(s[1] * 0.5), cut },
        3 => Body::Torus { r: s[0], tube: s[1] },
        4 if round > 0.0 => {
            let (rad, hh) = (s[0], s[1] * 0.5);
            let p = [[-rad, -hh], [rad, -hh], [0.0, hh]];
            if ch {
                let cuts = [cut_of(p[0], p[1], p[2], 1.0), cut_of(p[1], p[2], p[0], 1.0)].into_iter().flatten().collect();
                return Body::ConeTri { t: Tri::new(p), cuts, c: round, grow: 0.0 };
            }
            let slant = rad.hypot(s[1]);
            let rin = (rad * s[1] / (rad + slant).max(1e-6)).max(1e-6);
            let rr = round.min(rin * 0.98);
            Body::ConeTri { t: Tri::shrunk(p, [0.0, -hh + rin], (rin - rr) / rin), cuts: Vec::new(), c: 0.0, grow: rr }
        }
        4 => Body::Cone { r: s[0], h: s[1] * 0.5, inv: 1.0 / (s[0] * s[0] + s[1] * s[1]).max(1e-9) },
        5 => {
            let hh = s[0] * 0.5;
            let v = scene.items::<2>(a.outline);
            let r = if ch {
                round.min(hh)
            } else if round > 0.0 {
                round.min(hh).min(a.limit)
            } else {
                0.0
            };
            let puff = a.params[0].clamp(-40.0, 40.0);
            Body::Extrude { o: Outline::new(&v, a, round, if ch { 0.0 } else { r }, false), hh, r, puff, cut: ch }
        }
        6 | 7 => {
            let n = if a.kind == 6 { 3.0 } else { count(a.params[0], 3.0, 32.0, 6.0) };
            let (an, hh) = (PI / n, s[1] * 0.5);
            let turns = Turns::new(n);
            if ch {
                let tip = Some((s[0], round.min(s[0] * an.sin()), -an.sin()));
                return Body::Prism { turns, r: s[0], an, hh, round: round.min(hh), tip };
            }
            let rr = round.min(hh).min(s[0] * an.cos() * 0.98);
            Body::Prism { turns, r: s[0] - rr / an.cos(), an, hh, round: rr, tip: None }
        }
        8 => {
            let c = round.min(s[0] * 0.3);
            if ch { Body::CutOcta { s: s[0], c } } else { Body::Octa { s: s[0] - c * 1.732_050_8, grow: c } }
        }
        9 => {
            let c = round.min(s[0] * 0.3);
            if ch {
                return Body::CutTetra { off: s[0] / 3.0, c };
            }
            let rc = s[0] - 3.0 * c;
            let (off, rho) = (rc / 3.0, rc * TET);
            let t = [0.0, 0.0, rc];
            let b = [[rho, 0.0, -off], [-0.5 * rho, SQRT3_2 * rho, -off], [-0.5 * rho, -SQRT3_2 * rho, -off]];
            let faces = [Tri3::new([t, b[0], b[1]]), Tri3::new([t, b[1], b[2]]), Tri3::new([t, b[2], b[0]]), Tri3::new(b)];
            Body::Tetra { off, faces, grow: c }
        }
        10 => {
            let n = count(a.params[0], 3.0, 16.0, 4.0);
            let an = PI / n;
            let (ap, h) = (s[0] * an.cos(), s[1]);
            let l = h.hypot(ap).max(1e-6);
            let rr = round.min(ap * h / (l + ap) * 0.98);
            let turns = Turns::new(n);
            if ch {
                return Body::CutPyramid { turns, a: ap, h, l, an, c: rr };
            }
            let hh = h * 0.5;
            let base = ap - rr * (l + ap) / h.max(1e-6);
            let (zb, zt) = (-hh + rr, hh - rr * l / ap.max(1e-6));
            let e = base * an.tan();
            let tri = Tri3::new([[0.0, 0.0, zt], [base, e, zb], [base, -e, zb]]);
            Body::Pyramid { turns, a: base, e, zb, zt, l: (zt - zb).hypot(base).max(1e-6), tri, grow: rr }
        }
        11 => Body::Capsule { hl: s[1] * 0.5, r: s[0] },
        12 => {
            let c = round.min(s[0] * 0.5);
            if ch {
                return Body::CutHemi { r: s[0], c };
            }
            let rad = s[0] - c;
            Body::Hemi { r: s[0], rad, lift: c, rim: (rad * rad - c * c).max(0.0).sqrt() }
        }
        13 => {
            let t = s[1].max(0.0).min(s[0]);
            let (hw, hh) = (t * 0.5, s[2] * 0.5);
            let solid = (t >= s[0]).then_some(s[0]);
            Body::Tube { mid: s[0] - hw, hw, solid, hh, round: round.min(hw).min(hh), cut: ch }
        }
        14 => {
            let (w, d, h) = (s[0] * 0.5, s[1] * 0.5, s[2] * 0.5);
            let p = [[-w, -h], [w, -h], [-w, h]];
            if ch {
                let cuts =
                    [cut_of(p[2], p[0], p[1], 1.0), cut_of(p[0], p[1], p[2], 1.0), cut_of(p[1], p[2], p[0], 1.0)].into_iter().flatten().collect();
                return Body::Wedge { t: Tri::new(p), cuts, c: round, d, round: round.min(d) };
            }
            let rin = ((s[0] + s[2] - s[0].hypot(s[2])) * 0.5).max(1e-6);
            let rr = round.min(d).min(rin * 0.98);
            Body::Wedge { t: Tri::shrunk(p, [-w + rin, -h + rin], (rin - rr) / rin), cuts: Vec::new(), c: 0.0, d, round: rr }
        }
        15 => {
            let n = count(a.params[0], 3.0, 16.0, 5.0);
            let ratio = if a.params[1].is_finite() { a.params[1].clamp(0.1, 0.9) } else { 0.45 };
            let (an, hh) = (PI / n, s[1] * 0.5);
            let (ex, ey) = (ratio * s[0] * an.cos() - s[0], ratio * s[0] * an.sin());
            let el = ex.hypot(ey).max(1e-6);
            let turns = Turns::new(n);
            if ch {
                let tip = Some((s[0], round.min(el * 0.5), ex / el));
                return Body::Star { turns, star: Star::new(s[0], n, ratio), hh, round: round.min(hh), tip };
            }
            // shrink the star so that every side moves in by `rr`
            let rr = round.min(hh).min(ey * s[0] / el * 0.5);
            let c2 = (ey * s[0] - rr * el) / el;
            let r2 = c2 * el / ey.max(1e-6);
            let w2 = c2 * el / (ey * an.cos() - ex * an.sin()).max(1e-6);
            Body::Star { turns, star: Star::new(r2, n, w2 / r2.max(1e-6)), hh, round: rr, tip: None }
        }
        16 => {
            let v = scene.items::<2>(a.outline);
            let turn = if a.params[0].is_finite() { a.params[0].clamp(1.0, 360.0) } else { 360.0 };
            let wedge = (turn < 359.99).then(|| (turn.to_radians().cos(), turn.to_radians().sin(), turn <= 180.0));
            Body::Revolve { o: Outline::new(&v, a, round, round.min(a.limit), true), vase: vase_of(a), wedge }
        }
        17 => {
            let h = s[0].max(1e-3);
            let r = round.min(h * 0.5);
            let of = |l| sides(&scene.items::<2>(l), |_, _| true);
            Body::Loft { a: of(a.outline), b: of(a.outline2), h, r, cut: cut && r > 0.0 }
        }
        18 => {
            let (path, outline) = (scene.items::<4>(a.path), scene.items::<2>(a.outline));
            if path.len() < 2 || outline.len() < 3 {
                return Body::None(1e5);
            }
            let legs = path
                .windows(2)
                .map(|w| {
                    let ab = sub3(xyz(w[1]), xyz(w[0]));
                    let tan = norm(ab);
                    let up = if tan[2].abs() > 0.99 { [0.0, 1.0, 0.0] } else { [0.0, 0.0, 1.0] };
                    let nrm = norm(cross(up, tan));
                    let r = [w[0][3], w[1][3] - w[0][3]];
                    Leg { a: xyz(w[0]), ab, inv: 1.0 / dot3(ab, ab).max(1e-12), r, tan, nrm, bin: cross(tan, nrm) }
                })
                .collect();
            Body::Sweep(Sweep {
                legs,
                sides: sides(&outline, |_, _| true),
                dirs: inset_dirs(&outline, a.orient, false),
                cuts: cuts(&outline, a.orient, false),
                outline,
                round,
                limit: a.limit,
                chamfer: cut,
            })
        }
        19 => Pipe::new(scene, a).map_or(Body::None(1e6), Body::Pipe),
        _ => Body::None(1e4),
    }
}

impl Body {
    #[inline(never)]
    fn distance(&self, q: P) -> F {
        let [x, y, z] = q;
        let zero = F::all(0.0);
        match self {
            Body::Sphere(r) => len(q) - *r,
            Body::Box { b, r } => {
                let d: P = std::array::from_fn(|i| q[i].abs() - (b[i] - r));
                len(d.map(F::pos)) + d[0].max(d[1]).max(d[2]).min(zero) - *r
            }
            Body::CutBox { b, c } => {
                let d: P = std::array::from_fn(|i| q[i].abs() - b[i]);
                let bevel = (d[0] + d[1]).max(d[0] + d[2]).max(d[1] + d[2]);
                d[0].max(d[1]).max(d[2]).max((bevel + *c) * S)
            }
            Body::Rod { r, h, round, cut } => {
                let (a, b) = (x.hypot(y) - *r, z.abs() - *h);
                if *cut { cut_pair(a, b, *round) } else { rounded(a + *round, b + *round, *round) }
            }
            Body::Torus { r, tube } => (x.hypot(y) - *r).hypot(z) - *tube,
            Body::Cone { r, h, inv } => {
                let qx = x.hypot(y);
                let cax = qx - qx.min(z.lt(zero).pick(F::all(*r), zero));
                let cay = z.abs() - *h;
                let t = ((qx * *r + (-z + *h) * (2.0 * h)) * *inv).clamp(0.0, 1.0);
                let (cbx, cby) = (qx - t * *r, z - *h + t * (2.0 * h));
                let d = (cax * cax + cay * cay).min(cbx * cbx + cby * cby).sqrt();
                cbx.lt(zero).and(cay.lt(zero)).pick(-d, d)
            }
            Body::ConeTri { t, cuts, c, grow } => {
                let rho = x.hypot(y);
                cut_corners(t.distance(rho, z), cuts, rho, z, F::all(*c)) - *grow
            }
            Body::Extrude { o, hh, r, puff, cut } => {
                let d = o.distance(x, y);
                let w = z.abs() - *hh;
                if *cut { cut_pair(d, w, *r) } else { rounded(d, w + *r, *r) - *puff }
            }
            Body::Prism { turns, r, an, hh, round, tip } => {
                let (fx, fy) = turns.fold(x, y, true);
                let d = ngon(fx, fy, *r, *an);
                match tip {
                    Some((r, leg, da)) => {
                        let (px, py) = turns.fold(x, y, false);
                        cut_pair(cut_tip(d, px, py, *r, *leg, *da), z.abs() - *hh, *round)
                    }
                    None => rounded(d, z.abs() - *hh + *round, *round),
                }
            }
            Body::Octa { s, grow } => {
                let p = q.map(F::abs);
                let m = p[0] + p[1] + p[2] - *s;
                let on = [(p[0] * 3.0).lt(m), (p[1] * 3.0).lt(m), (p[2] * 3.0).lt(m)];
                let r: P = std::array::from_fn(|i| on[0].pick(p[i], on[1].pick(p[(i + 1) % 3], p[(i + 2) % 3])));
                let k = ((r[2] - r[1] + *s) * 0.5).clamp(0.0, *s);
                let edge = len([r[0], r[1] - *s + k, r[2] - k]);
                on[0].or(on[1]).or(on[2]).pick(edge, m * 0.577_350_26) - *grow
            }
            Body::CutOcta { s, c } => {
                let p = q.map(F::abs);
                let e = (p[0] + p[1]).max(p[0] + p[2]).max(p[1] + p[2]);
                ((p[0] + p[1] + p[2] - *s) * 0.577_350_26).max((e - *s) * S + c * S)
            }
            Body::Tetra { off, faces, grow } => {
                let f = tetra_planes(q, *off);
                let inside = f[0].max(f[1]).max(f[2]).max(f[3]);
                let out = faces.iter().fold(F::all(f32::MAX), |d, t| d.min(t.distance(q)));
                inside.le(zero).pick(inside, out) - *grow
            }
            Body::CutTetra { off, c } => {
                let f = tetra_planes(q, *off);
                let mut d = f[0].max(f[1]).max(f[2]).max(f[3]);
                let k = 1.0 / (2.0_f32 - 2.0 / 3.0).sqrt();
                for i in 0..4 {
                    for j in i + 1..4 {
                        d = d.max((f[i] + f[j]) * k + c * S);
                    }
                }
                d
            }
            Body::Pyramid { turns, a, e, zb, zt, l, tri, grow } => {
                let (fx, fy) = turns.fold(x, y, true);
                let din = ((fx * (zt - zb) + z * *a - a * zt) / *l).max(-z + *zb);
                let base = len([(fx - *a).pos(), (fy - *e).pos(), z - *zb]);
                din.le(zero).pick(din, tri.distance([fx, fy, z]).min(base)) - *grow
            }
            Body::CutPyramid { turns, a, h, l, an, c } => {
                let (fx, fy) = turns.fold(x, y, true);
                let (kx, kz, zt) = (h / l, a / l, h * 0.5);
                let din = (fx * *h + z * *a - a * zt) / *l;
                let next = ((fx * (2.0 * an).cos() + fy * (2.0 * an).sin()) * *h + z * *a - a * zt) / *l;
                let floor = -z - h * 0.5;
                let bevel = |p: F, q: F, nn: f32| (p + q) / (2.0 + 2.0 * nn).max(0.05).sqrt() + c * S;
                din.max(floor).max(bevel(din, floor, -kz)).max(bevel(din, next, kx * kx * (2.0 * an).cos() + kz * kz))
            }
            Body::Capsule { hl, r } => len([x, y, z - z.clamp(-hl, *hl)]) - *r,
            Body::Hemi { r, rad, lift, rim } => {
                // the cap of a ball above the plane zc = lift
                let (rho, zc) = (x.hypot(y), z + r * 0.5);
                let from = rho.hypot(zc);
                let (dome, floor) = (from - *rad, -zc + *lift);
                let edge = (rho - *rim).hypot(zc - *lift);
                let above = (zc * *rad).ge(from * *lift).pick(dome, edge);
                let under = rho.le(F::all(*rim)).pick(floor, edge);
                let out = zc.ge(F::all(*lift)).pick(above, under);
                dome.le(zero).and(floor.le(zero)).pick(dome.max(floor), out) - *lift
            }
            Body::CutHemi { r, c } => {
                let (rho, zp) = (x.hypot(y), z + r * 0.5);
                (rho.hypot(zp) - *r).max(-zp).max((rho - zp - (r - c)) * S)
            }
            Body::Tube { mid, hw, solid, hh, round, cut } => {
                let rho = x.hypot(y);
                let d = match solid {
                    Some(r) => rho - *r,
                    None => (rho - *mid).abs() - *hw,
                };
                let w = z.abs() - *hh;
                if *cut { cut_pair(d, w, *round) } else { rounded(d + *round, w + *round, *round) }
            }
            Body::Wedge { t, cuts, c, d, round } => {
                let w = y.abs() - *d;
                let f = t.distance(x, z);
                if cuts.is_empty() { rounded(f, w + *round, *round) } else { cut_pair(cut_corners(f, cuts, x, z, F::all(*c)), w, *round) }
            }
            Body::Star { turns, star, hh, round, tip } => {
                let (px, py) = turns.fold(x, y, false);
                let d = star.distance(px, py);
                match tip {
                    Some((r, leg, da)) => cut_pair(cut_tip(d, px, py, *r, *leg, *da), z.abs() - *hh, *round),
                    None => rounded(d, z.abs() - *hh + *round, *round),
                }
            }
            Body::Revolve { o, vase, wedge } => {
                let mut r = x.hypot(y);
                if let Some(v) = vase {
                    r = v.warp(r, q);
                }
                let mut d = o.distance(r, z) - o.inset;
                if let Some(v) = vase {
                    d = d * v.safety;
                }
                if let Some((c, s, half)) = wedge {
                    let far = x.hypot(y);
                    let ray = |ex: f32, ey: f32| (x * ex + y * ey).gt(zero).pick((y * ex - x * ey).abs(), far);
                    let w = ray(1.0, 0.0).min(ray(*c, *s));
                    let (a, b) = (y.ge(zero), (y * *c - x * *s).le(zero));
                    let inside = if *half { a.and(b) } else { a.or(b) };
                    d = d.max(inside.pick(-w, w));
                }
                d
            }
            Body::Loft { a, b, h, r, cut } => {
                let (d1, d2) = (polygon(a, x, y), polygon(b, x, y));
                let d = d1 + (d2 - d1) * (z / *h + 0.5).clamp(0.0, 1.0);
                let w = z.abs() - h * 0.5;
                let d = if *cut { cut_pair(d, w, *r) } else { rounded(d + *r, w + *r, *r) };
                d / ((d2 - d1).abs() / *h + 1.0)
            }
            Body::Sweep(s) => s.distance(q),
            Body::Pipe(p) => p.distance(q),
            Body::None(d) => F::all(*d),
        }
    }

    /// How much shorter than the truth the distance comes out here.
    fn shortening(&self, q: P) -> F {
        match self {
            Body::Sweep(_) => F::all(SWEEP_SAFETY),
            Body::Loft { a, b, h, .. } => F::all(1.0) / ((polygon(b, q[0], q[1]) - polygon(a, q[0], q[1])).abs() / *h + 1.0),
            Body::Revolve { vase: Some(v), .. } => F::all(v.safety),
            _ => F::all(1.0),
        }
    }

    /// The distance never changes faster than the point moves.
    fn honest(&self) -> bool {
        match self {
            Body::Loft { .. } | Body::Sweep(_) | Body::None(_) | Body::Revolve { vase: Some(_), .. } => false,
            Body::Pipe(p) => !p.square,
            _ => true,
        }
    }
}

#[inline(always)]
fn tetra_planes(q: P, off: f32) -> [F; 4] {
    let (nx, ny) = (TET * 0.5, TET * SQRT3_2);
    let up = q[2] / 3.0 - off;
    [-q[2] - off, q[0] * nx + q[1] * ny + up, up - q[0] * TET, q[0] * nx - q[1] * ny + up]
}

// ---------------------------------------------------------------- what is done to a shape

struct Twist {
    ax: usize,
    /// The other two axes, right-handed.
    a: usize,
    b: usize,
    /// Fraction along = q * k + c
    k: f32,
    c: f32,
    lower: f32,
    span: f32,
    turn: f32,
}

impl Twist {
    #[inline(always)]
    fn undo(&self, q: P) -> P {
        let t = (q[self.ax] * self.k + self.c).clamp(0.0, 1.0);
        let smooth = t * t * (-t * 2.0 + 3.0);
        let (s, c) = ((smooth * self.span + self.lower) * self.turn).sin_cos();
        let mut o = q;
        o[self.a] = c * q[self.a] - s * q[self.b];
        o[self.b] = s * q[self.a] + c * q[self.b];
        o
    }
}

struct Face {
    ax: usize,
    side: f32,
    amount: f32,
    k: f32,
    half: f32,
    f: f32,
    shorten: f32,
}

impl Face {
    #[inline(always)]
    fn near(&self, q: P) -> F {
        (-((q[self.ax] * self.side - self.half).abs() * self.k) + 1.0).clamp(0.0, 1.0)
    }
    #[inline(always)]
    fn melt(&self, d: F, q: P) -> F {
        let w = self.near(q);
        let on = w.gt(F::all(0.0));
        let w = w * w * (-w * 2.0 + 3.0);
        let (u, v) = (q[(self.ax + 1) % 3] * self.f, q[(self.ax + 2) % 3] * self.f);
        let wave = (u + (v * 1.3).sin()).sin() * (v * 0.8 + (u * 0.6).cos()).cos() * 0.5 + 0.5;
        on.pick((d - w * wave * self.amount) * self.shorten, d)
    }
}

struct Ripple {
    mode: i32,
    detail: u32,
    keep: bool,
    height: f32,
    cs: V2,
    k: f32,
    fade_from: f32,
    fade: f32,
    edge: V2,
    scale: f32,
    slope: f32,
}

#[inline(always)]
fn ease(t: F) -> F {
    let t = t.clamp(0.0, 1.0);
    t * t * (-t * 2.0 + 3.0)
}

impl Ripple {
    #[inline(always)]
    fn adjust(&self, base: F, q: P) -> F {
        let amp = self.height * self.scale;
        let u = q[0] * self.cs[0] + q[1] * self.cs[1];
        let v = q[1] * self.cs[0] - q[0] * self.cs[1];
        let radius = q[0].hypot(q[1]);
        let linear = self.mode == 1;
        let random = self.mode == 2;
        let away = if linear { u.abs() } else { radius };
        let mut envelope = -ease((away - self.fade_from) / self.fade) + 1.0;
        if self.keep {
            let edge = (q[0].abs() * self.edge[0]).max(q[1].abs() * self.edge[1]);
            envelope = envelope * (-ease((edge - 0.68) / 0.32) + 1.0);
        }
        let k = self.k;
        let along = if linear { u } else { radius } * k;
        let mix = |a: f32, b: f32, c: f32| (u * a + v * b) * k + c;
        let mut wave = if random { mix(0.84, 0.34, 0.0) } else { along }.sin();
        let mut weight = 1.0;
        if self.detail >= 2 {
            wave = wave + if random { mix(-0.31, 1.23, 0.8) } else { along * 2.0 + 0.3 }.sin() * 0.15;
            weight += 0.15;
        }
        if self.detail >= 3 {
            wave = wave + if random { mix(1.37, -0.71, 1.1) } else { along * 3.0 + 1.1 }.sin() * 0.07;
            weight += 0.07;
        }
        if self.detail >= 4 {
            wave = wave + if random { mix(-1.73, -0.48, 2.0) } else { along * 4.0 + 2.0 }.sin() * 0.035;
            weight += 0.035;
        }
        let w = wave / weight;
        let delta = envelope * self.height * if self.keep { (-w + 1.0) * 0.5 } else { -w };
        let near = (base + delta * self.scale) / self.slope;
        let far = if self.keep { base } else { base.gt(F::all(0.0)).pick(base - amp, base) };
        base.abs().gt(F::all(amp * 2.0)).pick(far, near)
    }
}

/// Which way a colour runs over a shape.
pub struct Fade {
    /// Along the shape's own axis, or `row . p + at` in the world.
    local: Option<usize>,
    row: V3,
    at: f32,
    scale: f32,
    from: f32,
    span: f32,
    w: f32,
    strength: f32,
}

/// One shape where one copy of it stands.
pub struct Placed {
    body: Body,
    a: [V3; 3],
    c: V3,
    /// Local distance to mm.
    scale: f32,
    twist: Option<Twist>,
    face: Option<Face>,
    ripple: Option<Ripple>,
    shell: f32,
    /// Its distance changes no faster than the point moves.
    pub honest: bool,
    /// A sphere that holds it.
    pub bound: [f32; 4],
    pub owner: i32,
    /// Colours in linear light.
    pub color: V3,
    pub color2: V3,
    pub rough: f32,
    pub metal: f32,
    pub fade: Option<Fade>,
}

pub fn linear(c: V3) -> V3 {
    c.map(|v| v.max(0.0).powf(2.2))
}

impl Placed {
    /// `linked`: what is hit counts as the copy, not as this shape.
    pub fn new(scene: &Scene, a: &abi::Shape, inst: Option<&abi::Inst>, linked: bool) -> Placed {
        let row = |m: &[f32; 9], i: usize| [m[i * 3], m[i * 3 + 1], m[i * 3 + 2]];
        let mut inv: [V3; 3] = std::array::from_fn(|i| row(&a.inv, i));
        let mut c = a.pos;
        let mut s = 1.0;
        let mut bound = a.bound;
        let to_group = |i: &abi::Inst| {
            let m: [V3; 3] = std::array::from_fn(|k| row(&i.m, k));
            (m, 1.0 / i.s.max(1e-6))
        };
        if let Some(i) = inst {
            let (m, is) = to_group(i);
            let go = |p: V3| -> V3 { std::array::from_fn(|k| dot3(m[k], p) * i.s + i.t[k]) };
            // inv * M^T / s
            inv = inv.map(|r| std::array::from_fn(|k| dot3(r, m[k]) * is));
            c = go(c);
            let b = go([bound[0], bound[1], bound[2]]);
            bound = [b[0], b[1], b[2], bound[3] * i.s];
            s = i.s;
        }
        let k: [V3; 3] = std::array::from_fn(|i| inv[i].map(|v| v * a.inv_scale[i]));
        let body = body(scene, a);
        let twist = (0..3).contains(&a.twist_axis).then(|| {
            let ax = a.twist_axis as usize;
            let (p, q) = [(1, 2), (2, 0), (0, 1)][ax];
            let [begin, end, lower, upper, degrees] = a.twist;
            let len = (end - begin).max(0.02);
            let h = a.base_half[ax].max(0.01);
            // undone, so the other way round
            Twist { ax, a: p, b: q, k: 1.0 / (2.0 * h * len), c: (0.5 - begin) / len, lower, span: upper - lower, turn: -degrees.to_radians() }
        });
        let face = (0..3).contains(&a.face_axis).then(|| {
            let [side, amount, reach] = a.face;
            // the literal is the original's; TAU would change the shape
            #[allow(clippy::approx_constant)]
            let f = 6.2832 / (reach * 1.6);
            let k = 1.0 / reach;
            let slope = amount.abs() * (1.6 * k + 1.32 * f);
            Face { ax: a.face_axis as usize, side, amount, k, half: a.half[a.face_axis as usize], f, shorten: 1.0 / (1.0 + slope * slope).sqrt() }
        });
        let ripple = (a.ripple_mode >= 0 && a.ripple[0] > 0.0).then(|| {
            let [height, spacing, direction, fade] = a.ripple;
            let k = TAU / spacing;
            let support = a.ripple_count * spacing * if a.ripple_mode == 1 { 0.5 } else { 1.0 };
            let width = (support * fade).max(0.001);
            let keep = a.ripple_keep != 0;
            let edge = if keep { 6.0 / a.half[0].min(a.half[1]).max(0.01) } else { 0.0 };
            let (sn, cs) = direction.to_radians().sin_cos();
            Ripple {
                mode: a.ripple_mode,
                detail: a.ripple_detail,
                keep,
                height,
                cs: [cs, sn],
                k,
                fade_from: support - width,
                fade: width,
                edge: [1.0 / a.half[0].max(0.01), 1.0 / a.half[1].max(0.01)],
                scale: a.min_scale * s,
                slope: 1.0 + height * (3.0 * k + 2.0 / width + edge),
            }
        });
        let honest = body.honest() && twist.is_none() && face.is_none() && ripple.is_none();
        let fade = (0..3).contains(&a.grad_axis).then(|| {
            let ax = a.grad_axis as usize;
            let [from, to, soft, strength, half] = a.grad;
            // in the world the colour runs along the group's axis
            let (dir, at) = match inst {
                Some(i) => {
                    let (m, is) = to_group(i);
                    let r: V3 = std::array::from_fn(|k| m[k][ax] * is);
                    (r, -dot3(r, i.t) - a.pos[ax])
                }
                None => (std::array::from_fn(|k| if k == ax { 1.0 } else { 0.0 }), -a.pos[ax]),
            };
            Fade {
                local: (a.grad_local != 0).then_some(ax),
                row: dir,
                at,
                scale: if a.grad_flip != 0 { -0.5 } else { 0.5 } / half.max(1e-3),
                from,
                span: (to - from).max(0.02),
                w: (soft * 0.5).max(0.001),
                strength,
            }
        });
        Placed {
            shell: if matches!(body, Body::Pipe(_)) { 0.0 } else { a.shell },
            body,
            a: k,
            c,
            scale: a.min_scale * s,
            twist,
            face,
            ripple,
            honest,
            bound,
            owner: if linked { -1 } else { a.owner },
            color: linear(a.color),
            color2: linear(a.color2),
            rough: a.rough,
            metal: a.metal,
            fade,
        }
    }

    #[inline(always)]
    fn local(&self, p: P) -> P {
        let d = less(p, self.c);
        let q: P = std::array::from_fn(|i| dot(d, self.a[i]));
        match &self.twist {
            Some(t) => t.undo(q),
            None => q,
        }
    }

    /// The distance to this one shape (negative inside).
    #[inline(always)]
    pub fn distance(&self, p: P) -> F {
        let q = self.local(p);
        let mut d = self.body.distance(q);
        if self.face.is_none() && self.ripple.is_none() && self.shell <= 0.0 {
            return d * self.scale;
        }
        if let Some(f) = &self.face {
            d = f.melt(d, q);
        }
        d = d * self.scale;
        let plain = d;
        if let Some(r) = &self.ripple {
            d = r.adjust(d, q);
        }
        if self.shell > 0.0 {
            let mut shorten = self.body.shortening(q);
            if let Some(f) = &self.face {
                shorten = f.near(q).gt(F::all(0.0)).pick(shorten * f.shorten, shorten);
            }
            if let Some(r) = &self.ripple
                && r.slope.is_finite()
                && r.slope > 1.0
            {
                let near = plain.abs().le(F::all(r.height * r.scale * 2.0));
                shorten = near.pick(shorten / r.slope, shorten);
            }
            let wall = shorten * (self.shell * self.scale * 0.5);
            d = (d + wall).abs() - wall;
        }
        d
    }

    /// How much of the second colour shows at a point.
    #[inline(always)]
    pub fn fade_at(&self, f: &Fade, p: P) -> F {
        let c = match f.local {
            Some(ax) => self.local(p)[ax],
            None => dot(p, f.row) + f.at,
        };
        let t = (c * f.scale + 0.5).clamp(0.0, 1.0);
        let u = ((t - f.from) / f.span).clamp(0.0, 1.0);
        ease((u - (0.5 - f.w)) / (2.0 * f.w)) * f.strength
    }
}
