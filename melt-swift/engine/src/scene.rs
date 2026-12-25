//! The whole scene as a short program: measure a shape, melt it into what is there, open and close
//! groups. For a region of space the program is cut down to the shapes that can matter in it, by
//! the range each distance can take there. That is what makes meshing quick: most regions near a
//! surface see one or two shapes, however many the scene has.

use crate::abi;
use crate::lanes::{F, M, N, P, len, less};
use crate::shapes::Placed;

pub const ADD: u32 = 0;
pub const SUBTRACT: u32 = 1;
pub const INTERSECT: u32 = 2;
pub const PAINT: u32 = 3;

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    Smooth,
    Round,
    Gooey,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Code {
    /// The first thing in a group (or in the scene).
    Set,
    /// Melt a shape into what is there.
    Fold,
    /// Start a group inside.
    Open,
    /// Melt the group into what was there before it.
    Close,
}

#[derive(Clone, Copy, Debug)]
pub struct Ins {
    code: Code,
    op: u32,
    pub shape: u32,
    k: f32,
    /// How softly a stain fades out.
    soft: f32,
}

#[derive(Clone, Copy)]
struct Range {
    lo: f32,
    hi: f32,
}

pub struct Field {
    pub shapes: Vec<Placed>,
    /// Everything, in order.
    pub all: Vec<Ins>,
    pub mode: Mode,
    /// Gooey joints change colour in one jump, as in the original; otherwise the colours meet halfway.
    hard_seams: bool,
    pub drip: f32,
    warp: f32,
    safety: f32,
    /// How much farther apart two points can be after the drip.
    stretch: f32,
    pub stains: bool,
}

/// How far a distance can be trusted to be a lower bound of the way to the surface.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Trust {
    Sure,
    /// Up to 1.5 times too long.
    Circles,
    Guess,
}

/// What `Field::measure` finds for one shape: its distance, and one that is safe to go by.
#[derive(Clone, Copy)]
pub struct Found {
    d: F,
    sure: F,
}

impl Found {
    pub fn far() -> Found {
        Found { d: F::all(1e6), sure: F::all(1e6) }
    }
}

/// What a point of the surface looks like. Colours in linear light.
#[derive(Clone, Copy)]
pub struct Look {
    pub d: F,
    pub color: P,
    pub rough: F,
    pub metal: F,
    /// Index of the nearest shape, -1 for none.
    pub near: F,
}

/// Groups nest at most this deep here (the file format allows one level).
const DEEP: usize = 8;

/// The soft minimum, and how much of `a` it keeps.
#[inline(always)]
fn smin(a: F, b: F, k: f32, mode: Mode) -> (F, F) {
    if k <= 1e-6 {
        let m = a.lt(b);
        return (m.pick(a, b), m.pick(F::all(1.0), F::all(0.0)));
    }
    match mode {
        Mode::Smooth => {
            let h = ((b - a) * (0.5 / k) + 0.5).clamp(0.0, 1.0);
            (b + (a - b) * h - h * k * (-h + 1.0), h)
        }
        Mode::Round => {
            // a true circular fillet of radius r between the two surfaces
            let r = k * 1.3;
            let d = a.min(b).max(F::all(r)) - (-a + r).pos().hypot((-b + r).pos());
            (d, ((b - a) * (0.5 / r) + 0.5).clamp(0.0, 1.0))
        }
        Mode::Gooey => {
            let kk = k * 6.0;
            let h = (-(a - b).abs() + kk).pos() / kk;
            let m = h * h * h * 0.5;
            let s = m * (kk / 3.0);
            let near = a.lt(b);
            (near.pick(a, b) - s, near.pick(-m * 0.5 + 1.0, m * 0.5))
        }
    }
}

/// The same for one pair of numbers.
fn smin1(a: f32, b: f32, k: f32, mode: Mode) -> f32 {
    if a.is_infinite() || b.is_infinite() {
        // infinitely far from the other: nothing softens
        return a.min(b);
    }
    smin(F::all(a), F::all(b), k, mode).0.get()[0]
}

/// How far apart two distances must be for the soft minimum to be just the smaller one.
fn reach(k: f32, mode: Mode) -> f32 {
    match mode {
        Mode::Smooth => k,
        Mode::Round => 1.3 * k,
        Mode::Gooey => 6.0 * k,
    }
}

/// Everywhere in these ranges the soft minimum of `a` and `b` is exactly `a`, colours included.
fn leaves(a: Range, b: Range, k: f32, mode: Mode) -> bool {
    let r = reach(k, mode);
    // a true circle also needs `b` out of its own radius
    if mode == Mode::Round { b.lo > a.hi.max(0.0) + r } else { b.lo > a.hi + r }
}

fn flip(r: Range) -> Range {
    Range { lo: -r.hi, hi: -r.lo }
}

/// One group while its program is being cut down.
#[derive(Clone, Copy)]
struct Level {
    /// The range so far, once there is something.
    acc: Option<Range>,
    /// Where its own instructions start.
    start: usize,
    /// Whether an `Open` was written just before `start`.
    opened: bool,
}

impl Field {
    pub fn new(s: &abi::Scene) -> Field {
        let mode = match s.mode {
            0 => Mode::Smooth,
            1 => Mode::Round,
            _ => Mode::Gooey,
        };
        let hard_seams = s.mode != 2;
        let mut shapes = Vec::new();
        let mut all = Vec::new();
        let mut stains = false;
        // groups still open, by nesting depth
        let mut open: Vec<(i32, Ins)> = Vec::new();
        let ins = |code, op, shape, k: f32, unit: f32| Ins { code, op, shape, k, soft: (k / unit * 0.35).max(0.3) * unit };
        for g in s.groups() {
            let own = s.shapes().get(g.first as usize..(g.first + g.count) as usize).unwrap_or(&[]);
            let copies = s.insts().get(g.inst_first as usize..(g.inst_first + g.inst_count) as usize).unwrap_or(&[]);
            for j in 0..copies.len().max(1) {
                let inst = copies.get(j);
                let unit = inst.map_or(1.0, |i| i.s);
                while let Some((_, close)) = open.pop_if(|o| o.0 >= g.depth) {
                    all.push(close);
                }
                all.push(ins(Code::Open, g.op, 0, 0.0, 1.0));
                for a in own {
                    all.push(ins(Code::Fold, a.op, shapes.len() as u32, a.blend * unit, unit));
                    stains |= a.op == PAINT;
                    shapes.push(Placed::new(s, a, inst, g.linked != 0));
                }
                stains |= g.op == PAINT;
                let close = ins(Code::Close, g.op, 0, g.blend, 1.0);
                if g.direct != 0 || open.len() + 2 >= DEEP { all.push(close) } else { open.push((g.depth, close)) }
            }
        }
        while let Some((_, close)) = open.pop() {
            all.push(close);
        }
        let drip = if s.drip > 0.0 { s.drip } else { 0.0 };
        let warp = 0.12 * s.ripple;
        let slope = drip * 1.32 * warp;
        let mut f = Field {
            shapes,
            all: Vec::new(),
            mode,
            hard_seams,
            drip,
            warp,
            safety: if drip > 0.0 { 1.0 / (1.0 + slope * slope).sqrt() } else { 1.0 },
            stretch: 1.0 + 1.2 * slope.abs(),
            stains,
        };
        // tidies the program: what comes before the first added shape has nothing to act on
        let mut tidy = Vec::new();
        f.shorten(&all, |_| Range { lo: f32::NEG_INFINITY, hi: f32::INFINITY }, &mut tidy);
        f.all = tidy;
        f
    }

    /// Moves the points down in drips.
    #[inline(always)]
    fn dripped(&self, p: P) -> P {
        if self.drip <= 0.0 {
            return p;
        }
        let (x, y) = (p[0] * self.warp, p[1] * self.warp);
        let w = (x + (y * 1.3).sin()).sin() * (y * 0.8 + (x * 0.6).cos()).cos() * 0.5 + 0.5;
        [p[0], p[1], p[2] + w * self.drip]
    }

    /// The distance at eight points, by a program that holds where they are.
    #[inline]
    pub fn distance(&self, tape: &[Ins], p: P) -> F {
        let q = self.dripped(p);
        self.run(tape, |i| self.shapes[i as usize].distance(q), |i| self.sphere(i, q))
    }

    /// The same from what `measure` found.
    pub fn folded(&self, tape: &[Ins], found: &[Found]) -> F {
        self.run(tape, |i| found[i as usize].d, |i| found[i as usize].sure)
    }

    /// How far the sphere around a shape is.
    #[inline(always)]
    fn sphere(&self, i: u32, q: P) -> F {
        let b = self.shapes[i as usize].bound;
        len(less(q, [b[0], b[1], b[2]])) - b[3]
    }

    /// Some kinds read far too near from a distance: where the sphere around the shape is too far
    /// to matter to `a`, the shape is left out.
    #[inline(always)]
    fn unless_far(&self, a: F, d: F, sphere: F, i: &Ins) -> F {
        let a = match i.op {
            ADD => a,
            SUBTRACT => -a,
            _ => return d,
        };
        let r = reach(i.k, self.mode);
        let need = a + (r + 0.02);
        let need = if self.mode == Mode::Round { need.max(F::all(r + 0.02)) } else { need };
        sphere.ge(need).pick(a.max(F::all(0.0)) + (1e6 + r), d)
    }

    #[inline(always)]
    fn run(&self, tape: &[Ins], of: impl Fn(u32) -> F, sphere: impl Fn(u32) -> F) -> F {
        let mut stack = [F::all(1e6); DEEP];
        let mut top = 0;
        for i in tape {
            match i.code {
                Code::Open => top += 1,
                Code::Set => stack[top] = of(i.shape),
                Code::Fold => {
                    if i.op != PAINT {
                        let mut d = of(i.shape);
                        if !self.shapes[i.shape as usize].honest {
                            d = self.unless_far(stack[top], d, sphere(i.shape), i);
                        }
                        stack[top] = self.fold(stack[top], d, i);
                    }
                }
                Code::Close => {
                    top -= 1;
                    if i.op != PAINT {
                        stack[top] = self.fold(stack[top], stack[top + 1], i);
                    }
                }
            }
        }
        if self.drip > 0.0 { stack[0] * self.safety } else { stack[0] }
    }

    #[inline(always)]
    fn fold(&self, a: F, b: F, i: &Ins) -> F {
        match i.op {
            ADD => smin(a, b, i.k, self.mode).0,
            SUBTRACT => -smin(-a, b, i.k, self.mode).0,
            _ => -smin(-a, -b, i.k, self.mode).0,
        }
    }

    /// The distance and the material at eight points.
    pub fn look(&self, tape: &[Ins], p: P) -> Look {
        let q = self.dripped(p);
        let none = Look { d: F::all(1e6), color: [F::all(0.8_f32.powf(2.2)); 3], rough: F::all(0.5), metal: F::all(0.0), near: F::all(-1.0) };
        let mut stack = [none; DEEP];
        let mut top = 0;
        for i in tape {
            let (b, a) = match i.code {
                Code::Open => {
                    top += 1;
                    continue;
                }
                Code::Set => {
                    stack[top] = self.look_one(i.shape, q);
                    continue;
                }
                Code::Fold => {
                    let mut b = self.look_one(i.shape, q);
                    if !self.shapes[i.shape as usize].honest {
                        b.d = self.unless_far(stack[top].d, b.d, self.sphere(i.shape, q), i);
                    }
                    (b, stack[top])
                }
                Code::Close => {
                    top -= 1;
                    (stack[top + 1], stack[top])
                }
            };
            stack[top] = self.blend(a, b, i);
        }
        let mut o = stack[0];
        o.d = o.d * self.safety;
        o
    }

    #[inline(always)]
    fn look_one(&self, shape: u32, q: P) -> Look {
        let s = &self.shapes[shape as usize];
        let color = match &s.fade {
            Some(f) => {
                let w = s.fade_at(f, q);
                std::array::from_fn(|k| w * (s.color2[k] - s.color[k]) + s.color[k])
            }
            None => s.color.map(F::all),
        };
        Look { d: s.distance(q), color, rough: F::all(s.rough), metal: F::all(s.metal), near: F::all(shape as f32) }
    }

    /// The share of `a` in a joint's colour, from what the soft minimum keeps of it.
    #[inline(always)]
    fn soften(&self, h: F) -> F {
        if self.hard_seams { h } else { h.ge(F::all(0.5)).pick(h * 2.0 - 1.0, h * 2.0) }
    }

    #[inline(always)]
    fn blend(&self, a: Look, b: Look, i: &Ins) -> Look {
        // how much of `a` stays: in the colour, in the rest, and whether it is the nearest
        let (d, keep, rest, stays) = match i.op {
            ADD => {
                let (d, h) = smin(a.d, b.d, i.k, self.mode);
                (d, self.soften(h), self.soften(h), h.ge(F::all(0.5)))
            }
            INTERSECT => {
                let (d, h) = smin(-a.d, -b.d, i.k, self.mode);
                (-d, self.soften(h), self.soften(h), h.ge(F::all(0.5)))
            }
            PAINT => {
                let w = -(-(b.d / i.soft) + 0.5).clamp(0.0, 1.0) + 1.0;
                (a.d, w, w, M::no().not())
            }
            _ => {
                // where a shape is cut, the surface takes the colour of the cutter, not its feel
                let (d, h) = smin(-a.d, b.d, i.k, self.mode);
                (-d, -(-self.soften(h) + 1.0).sq() + 1.0, F::all(1.0), h.gt(F::all(0.5)))
            }
        };
        Look {
            d,
            color: std::array::from_fn(|k| b.color[k] + (a.color[k] - b.color[k]) * keep),
            rough: b.rough + (a.rough - b.rough) * rest,
            metal: b.metal + (a.metal - b.metal) * rest,
            near: stays.pick(a.near, b.near),
        }
    }

    /// Each shape's distance at eight points, by shape.
    pub fn measure(&self, tape: &[Ins], p: P, out: &mut [Found]) {
        let q = self.dripped(p);
        for i in tape {
            if matches!(i.code, Code::Set | Code::Fold) {
                let s = &self.shapes[i.shape as usize];
                let d = s.distance(q);
                // not to be trusted away from the point: go by how far its sphere is
                out[i.shape as usize] = Found { d, sure: if s.honest { d } else { self.sphere(i.shape, q) } };
            }
        }
    }

    /// Cuts a program down to what matters within `r` of the point of lane `lane`, given what
    /// `measure` found there.
    pub fn near(&self, tape: &[Ins], found: &[Found], lane: usize, r: f32, out: &mut Vec<Ins>) {
        let r = r * self.stretch * 1.001 + 1e-3;
        self.shorten(
            tape,
            |i| {
                let d = found[i as usize].sure.get()[lane.min(N - 1)];
                Range { lo: d - r, hi: if self.shapes[i as usize].honest { d + r } else { f32::INFINITY } }
            },
            out,
        );
    }

    fn shorten(&self, tape: &[Ins], range: impl Fn(u32) -> Range, out: &mut Vec<Ins>) {
        out.clear();
        let mut levels = [Level { acc: None, start: 0, opened: false }; DEEP];
        let mut top = 0;
        for i in tape {
            // what is melted in, and where its instructions start
            let (b, from) = match i.code {
                Code::Open => {
                    let opened = levels[top].acc.is_some();
                    if opened {
                        out.push(*i);
                    }
                    top += 1;
                    levels[top] = Level { acc: None, start: out.len(), opened };
                    continue;
                }
                Code::Close => {
                    let inner = levels[top];
                    top -= 1;
                    let from = inner.start - usize::from(inner.opened);
                    let Some(b) = inner.acc else {
                        out.truncate(from);
                        continue;
                    };
                    (b, from)
                }
                Code::Set | Code::Fold => (range(i.shape), out.len()),
            };
            let shape = matches!(i.code, Code::Set | Code::Fold);
            let level = &mut levels[top];
            let Some(a) = level.acc else {
                // nothing there yet: only something added starts a body
                if i.op == ADD || i.code == Code::Set {
                    level.acc = Some(b);
                    if shape {
                        out.push(Ins { code: Code::Set, ..*i });
                    }
                } else {
                    out.truncate(from);
                }
                continue;
            };
            let (kept, only, acc) = match i.op {
                ADD => (leaves(a, b, i.k, self.mode), leaves(b, a, i.k, self.mode), self.soft(a, b, i.k)),
                SUBTRACT => (leaves(flip(a), b, i.k, self.mode), false, flip(self.soft(flip(a), b, i.k))),
                INTERSECT => {
                    let (a, b) = (flip(a), flip(b));
                    (leaves(a, b, i.k, self.mode), leaves(b, a, i.k, self.mode), flip(self.soft(a, b, i.k)))
                }
                _ => (b.lo > 0.5 * i.soft + 0.02, false, a),
            };
            if kept {
                out.truncate(from);
            } else if only {
                // what was there does not show anywhere here: start again from this
                level.acc = Some(b);
                let own = from + usize::from(!shape);
                out.drain(level.start..own.min(out.len()));
                if shape {
                    out.push(Ins { code: Code::Set, ..*i });
                }
            } else {
                level.acc = Some(acc);
                // a group of a single shape needs no group
                if !shape && out.len() == from + 2 && out[from + 1].code == Code::Set {
                    let one = out[from + 1];
                    out.truncate(from);
                    out.push(Ins { code: Code::Fold, shape: one.shape, ..*i });
                } else {
                    out.push(Ins { code: if shape { Code::Fold } else { Code::Close }, ..*i });
                }
            }
        }
    }

    fn soft(&self, a: Range, b: Range, k: f32) -> Range {
        Range { lo: smin1(a.lo, b.lo, k, self.mode), hi: smin1(a.hi, b.hi, k, self.mode) }
    }

    /// How far this program's distance can be trusted.
    pub fn trust(&self, tape: &[Ins]) -> Trust {
        let one = |i: &Ins| matches!(i.code, Code::Open | Code::Close) || self.shapes[i.shape as usize].honest;
        if self.drip > 0.0 || !tape.iter().all(one) {
            return Trust::Guess;
        }
        // where two surfaces face each other, a true circle between them closes in faster than the point moves
        let circles = self.mode == Mode::Round && tape.iter().any(|i| matches!(i.code, Code::Fold | Code::Close) && i.op != PAINT && i.k > 1e-6);
        if circles { Trust::Circles } else { Trust::Sure }
    }

    /// The program without its stains, which never move a surface.
    pub fn without_stains(&self, tape: &[Ins], out: &mut Vec<Ins>) {
        out.clear();
        let mut opens = [0; DEEP];
        let mut top = 0;
        for i in tape {
            match i.code {
                Code::Open => {
                    top += 1;
                    opens[top] = out.len();
                    out.push(*i);
                }
                Code::Close => {
                    if i.op == PAINT {
                        out.truncate(opens[top])
                    } else {
                        out.push(*i)
                    }
                    top -= 1;
                }
                _ if i.op == PAINT && i.code == Code::Fold => {}
                _ => out.push(*i),
            }
        }
    }
}
