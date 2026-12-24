//! From the scene to triangles: melt3D's sparse manifold dual contouring (export_mesh.rs), with
//! the points measured eight at a time and every region using only the shapes that matter in it.
//!
//! Space is cut into blocks of 8x8x8 cells. An octree over the blocks drops every block the
//! distance proves empty. In the rest, each cell the surface crosses gets one vertex per patch of
//! surface in it, placed by the least-squares fit to the planes at the edge crossings (so edges
//! and corners stay sharp), and every crossed grid edge becomes a quad of the four cells around it.

use crate::abi::{Info, Options, Vertex, Zone};
use crate::crew::{Slots, Stop, share};
use crate::lanes::{F, N, P};
use crate::scene::{Field, Found, Ins, Trust};
use std::collections::HashMap;
use std::sync::OnceLock;

/// Cells along a block's side.
const B: usize = 8;
/// Corners along a block's side.
const C: usize = B + 1;
const MAX_BLOCKS: usize = 1_400_000;
const MAX_VERTICES: usize = 16_000_000;
const MAX_AXIS_CELLS: f64 = 1_000_000.0;
/// Half the diagonal of a unit cube.
const HALF_DIAGONAL: f64 = 0.866_025_4;

type V = [f64; 3];

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub enum Trouble {
    Cancelled,
    Nothing,
    TooBig,
}

// ---------------------------------------------------------------- small maths

fn dot(a: V, b: V) -> f64 {
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}

/// Eigenvalues and eigenvectors (as columns) of a symmetric matrix.
fn jacobi(mut a: [V; 3]) -> (V, [V; 3]) {
    let mut v = [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]];
    for _ in 0..12 {
        if a[0][1] * a[0][1] + a[0][2] * a[0][2] + a[1][2] * a[1][2] < 1e-30 {
            break;
        }
        for (p, q) in [(0, 1), (0, 2), (1, 2)] {
            if a[p][q].abs() < 1e-300 {
                continue;
            }
            let theta = (a[q][q] - a[p][p]) / (2.0 * a[p][q]);
            let t = if theta == 0.0 { 1.0 } else { theta.signum() / (theta.abs() + (theta * theta + 1.0).sqrt()) };
            let c = 1.0 / (t * t + 1.0).sqrt();
            let s = t * c;
            for row in a.iter_mut().chain(v.iter_mut()) {
                (row[p], row[q]) = (c * row[p] - s * row[q], s * row[p] + c * row[q]);
            }
            for k in 0..3 {
                (a[p][k], a[q][k]) = (c * a[p][k] - s * a[q][k], s * a[p][k] + c * a[q][k]);
            }
        }
    }
    ([a[0][0], a[1][1], a[2][2]], v)
}

/// The point that best fits the planes (`points`, `normals`), near their middle where they leave
/// it open, inside the box; and whether two or more directions decided it (an edge or a corner).
fn fit(planes: &[[f32; 6]], lo: V, h: f64) -> ([f32; 3], bool) {
    let keep = |p: V| -> [f32; 3] { std::array::from_fn(|a| (if p[a].is_finite() { p[a] } else { 0.0 }).clamp(lo[a], lo[a] + h) as f32) };
    let n = planes.len();
    if n == 0 {
        return (keep(lo.map(|v| v + h * 0.5)), false);
    }
    let mut c = [0.0; 3];
    for p in planes {
        for a in 0..3 {
            c[a] += f64::from(p[a]);
        }
    }
    c = c.map(|v| v / n as f64);
    let mut ata = [[0.0; 3]; 3];
    let mut atb = [0.0; 3];
    let mut used = 0;
    for p in planes {
        let m = [f64::from(p[3]), f64::from(p[4]), f64::from(p[5])];
        if dot(m, m) < 0.25 {
            continue;
        }
        used += 1;
        let b = dot(m, [f64::from(p[0]) - c[0], f64::from(p[1]) - c[1], f64::from(p[2]) - c[2]]);
        for r in 0..3 {
            for k in 0..3 {
                ata[r][k] += m[r] * m[k];
            }
            atb[r] += m[r] * b;
        }
    }
    if used == 0 {
        return (keep(c), false);
    }
    let (vals, vecs) = jacobi(ata);
    let cutoff = 0.05 * vals.iter().copied().fold(0.0, f64::max);
    let mut y = c;
    let mut rank = 0;
    for i in 0..3 {
        if vals[i] > cutoff && vals[i] > 1e-12 {
            rank += 1;
            let col = [vecs[0][i], vecs[1][i], vecs[2][i]];
            let w = dot(col, atb) / vals[i];
            for a in 0..3 {
                y[a] += w * col[a];
            }
        }
    }
    (keep(y), rank >= 2)
}

// ---------------------------------------------------------------- the cell table

/// For each of the 256 corner patterns of a cell: how many patches of surface it holds, and which
/// patch each of its 12 edges belongs to (255 = not crossed). Corner `c` sits at x = bit 0,
/// y = bit 1, z = bit 2; edge `axis * 4 + u + 2 * v` starts where the next two axes are `u`, `v`.
struct Table {
    patches: [u8; 256],
    edge: [[u8; 12]; 256],
    /// Start corner of each edge.
    start: [[usize; 3]; 12],
}

fn edge_corners(e: usize) -> (usize, usize) {
    let a = e / 4;
    let mut o = [0; 3];
    o[(a + 1) % 3] = e & 1;
    o[(a + 2) % 3] = (e >> 1) & 1;
    let c = o[0] + 2 * o[1] + 4 * o[2];
    (c, c | (1 << a))
}

fn root(parent: &[usize; 12], mut x: usize) -> usize {
    while parent[x] != x {
        x = parent[x];
    }
    x
}

fn build_table() -> Table {
    let start = std::array::from_fn(|e| {
        let c = edge_corners(e).0;
        [c & 1, (c >> 1) & 1, c >> 2]
    });
    let mut t = Table { patches: [0; 256], edge: [[255; 12]; 256], start };
    for mask in 0..256 {
        let inside = |c: usize| (mask >> c) & 1 == 1;
        let crossed = |e: usize| inside(edge_corners(e).0) != inside(edge_corners(e).1);
        let mut parent: [usize; 12] = std::array::from_fn(|i| i);
        let mut join = |a: usize, b: usize| {
            let (x, y) = (root(&parent, a), root(&parent, b));
            parent[x] = y;
        };
        for f in 0..3 {
            for s in 0..2 {
                // the crossed edges of this face
                let on: Vec<usize> = (0..12).filter(|e| e / 4 != f && (edge_corners(*e).0 >> f) & 1 == s && crossed(*e)).collect();
                if on.len() == 2 {
                    join(on[0], on[1]);
                } else if on.len() == 4 {
                    // two ways to join them: keep the inside corners apart
                    for c in (0..8).filter(|c| (c >> f) & 1 == s && inside(*c)) {
                        let own: Vec<usize> = on.iter().copied().filter(|e| edge_corners(*e).0 == c || edge_corners(*e).1 == c).collect();
                        if own.len() == 2 {
                            join(own[0], own[1]);
                        }
                    }
                }
            }
        }
        let mut ids: Vec<usize> = Vec::new();
        for e in (0..12).filter(|e| crossed(*e)) {
            let r = root(&parent, e);
            let k = ids.iter().position(|x| *x == r).unwrap_or_else(|| {
                ids.push(r);
                ids.len() - 1
            });
            t.edge[mask][e] = k as u8;
        }
        t.patches[mask] = ids.len() as u8;
    }
    t
}

fn table() -> &'static Table {
    static T: OnceLock<Table> = OnceLock::new();
    T.get_or_init(build_table)
}

// ---------------------------------------------------------------- the grid

struct Grid {
    origin: V,
    h: f64,
    /// Cells, and blocks, per axis.
    n: [i64; 3],
    nb: [usize; 3],
}

impl Grid {
    #[inline(always)]
    fn at(&self, a: usize, g: i64) -> f64 {
        self.origin[a] + g as f64 * self.h
    }
}

#[inline(always)]
fn key_of(b: [u32; 3]) -> u64 {
    u64::from(b[2]) << 42 | u64::from(b[1]) << 21 | u64::from(b[0])
}

/// What a vertex of a picture shows: normal, roughness, colour, metal, owner, openness.
#[derive(Clone, Copy, Default)]
struct Shown {
    n: [f32; 3],
    rough: f32,
    c: [f32; 3],
    metal: f32,
    owner: f32,
    open: f32,
}

/// A finished block: where its parts lie in the lists of the thread that made it.
struct Block {
    key: u64,
    at: [u32; 3],
    maker: u32,
    /// Which cells hold surface.
    occ: [u64; 8],
    /// First active cell, vertex and owned edge, and how many of the last two.
    cell: u32,
    vert: u32,
    edge: u32,
    verts: u32,
    edges: u32,
    /// Where its vertices and quads start in the whole mesh.
    vbase: u32,
    ebase: u32,
}

impl Block {
    #[inline(always)]
    fn rank(&self, lc: usize) -> Option<usize> {
        let (w, b) = (lc / 64, lc % 64);
        if (self.occ[w] >> b) & 1 == 0 {
            return None;
        }
        let before: u32 = self.occ[..w].iter().map(|x| x.count_ones()).sum();
        Some((before + (self.occ[w] & ((1 << b) - 1)).count_ones()) as usize)
    }
}

/// What a thread has made.
#[derive(Default)]
struct Made {
    blocks: Vec<Block>,
    /// Corner pattern and first vertex (within the block) of each active cell.
    mask: Vec<u8>,
    first: Vec<u16>,
    pos: Vec<[f32; 3]>,
    sharp: Vec<bool>,
    shown: Vec<Shown>,
    /// Crossed edges a block owns: cell | axis << 9 | inside below << 11.
    edges: Vec<u16>,
}

/// A piece of space still to look into, with the programs that hold there: for the surface, and
/// for as far as the openness probe reaches.
struct Node {
    at: [u32; 3],
    level: u32,
    tight: Vec<Ins>,
    wide: Vec<Ins>,
}

struct Job<'a> {
    field: &'a Field,
    zones: &'a [Zone],
    o: &'a Options,
    grid: Grid,
    table: &'static Table,
    /// Colours and normals too.
    looks: bool,
    /// How far around a block its program must hold.
    margin: f64,
}

/// Points waiting to be measured.
#[derive(Default)]
struct Points {
    x: Vec<f32>,
    y: Vec<f32>,
    z: Vec<f32>,
    d: Vec<f32>,
}

impl Points {
    fn clear(&mut self) {
        self.x.clear();
        self.y.clear();
        self.z.clear();
    }
    #[inline(always)]
    fn push(&mut self, p: [f32; 3]) {
        self.x.push(p[0]);
        self.y.push(p[1]);
        self.z.push(p[2]);
    }
    /// Fills `d`; what is not a number counts as `h`.
    fn measure(&mut self, field: &Field, tape: &[Ins], h: f32) {
        let n = self.x.len();
        // the last eight are filled up with the last point
        while !self.x.len().is_multiple_of(N) {
            let p = [self.x[n - 1], self.y[n - 1], self.z[n - 1]];
            self.push(p);
        }
        self.d.clear();
        for ((x, y), z) in self.x.as_chunks::<N>().0.iter().zip(self.y.as_chunks::<N>().0).zip(self.z.as_chunks::<N>().0) {
            let d = field.distance(tape, [F::of(*x), F::of(*y), F::of(*z)]).get();
            self.d.extend(d.map(|d| if d.is_finite() { d } else { h }));
        }
    }
}

struct Worker<'a> {
    job: &'a Job<'a>,
    made: Made,
    found: Vec<Found>,
    /// Programs for each level of the octree.
    tapes: Vec<(Vec<Ins>, Vec<Ins>)>,
    plain: Vec<Ins>,
    vals: [f32; C * C * C],
    /// Per grid edge: where its crossing is in `crossings`, plus one.
    slot: Vec<u16>,
    used: Vec<u32>,
    crossings: Vec<[f32; 6]>,
    /// Crossing points as measured from.
    from: Vec<V>,
    ask: Vec<u16>,
    pts: Points,
    last: ([f32; 3], [f32; 3]),
}

impl<'a> Job<'a> {
    fn worker(&'a self) -> Worker<'a> {
        Worker {
            job: self,
            made: Made::default(),
            found: vec![Found::far(); self.field.shapes.len()],
            tapes: (0..32).map(|_| Default::default()).collect(),
            plain: Vec::new(),
            vals: [f32::NAN; C * C * C],
            slot: vec![0; 3 * C * C * C],
            used: Vec::new(),
            crossings: Vec::new(),
            from: Vec::new(),
            ask: Vec::new(),
            pts: Points::default(),
            last: ([f32::NAN; 3], [0.0; 3]),
        }
    }

    /// Below 1 where the distance may be too long (around twisted shapes, or when asked to be careful).
    fn slack(&self, p: [f32; 3], radius: f32) -> f32 {
        let mut t = self.o.caution;
        for z in self.zones {
            let d = (p[0] - z.c[0]).hypot(p[1] - z.c[1]).hypot(p[2] - z.c[2]);
            // the slope over the whole region, not just at its middle
            if d <= z.radius + radius {
                t = t.min(self.o.caution / (1.0 + z.rate * (d + radius + self.field.drip)));
            }
        }
        t
    }

    /// May a cube of `side` cells hold surface, `d` being the distance at its middle?
    #[inline(always)]
    fn may_hold(&self, d: f32, p: [f32; 3], side: f64, trust: Trust) -> bool {
        let r = side * self.grid.h * HALF_DIAGONAL;
        if trust == Trust::Sure && self.o.caution >= 1.0 {
            return f64::from(d.abs()) <= r * 1.001 + 1e-4;
        }
        let wide = if trust == Trust::Circles { 1.5 } else { 1.1 };
        f64::from((d * self.slack(p, r as f32)).abs()) <= wide * r + 0.5 * self.grid.h
    }
}

impl Worker<'_> {
    /// Calls `then` for every part of a piece of space that may hold surface.
    fn split(&mut self, at: [u32; 3], level: u32, tight: &[Ins], wide: &[Ins], mut then: impl FnMut(&mut Self, [u32; 3], &[Ins], &[Ins])) {
        let (job, g) = (self.job, &self.job.grid);
        let half = 1usize << (level - 1);
        let side = (B * half) as f64;
        let mid = |a: usize, c: u32| g.at(a, (c as usize * half * B + half * B / 2) as i64) as f32;
        let kids: [[u32; 3]; 8] =
            std::array::from_fn(|o| [at[0] * 2 + (o & 1) as u32, at[1] * 2 + ((o >> 1) & 1) as u32, at[2] * 2 + (o >> 2) as u32]);
        let p: [[f32; 3]; 8] = kids.map(|k| std::array::from_fn(|a| mid(a, k[a])));
        let at8: P = std::array::from_fn(|a| F::of(p.map(|p| p[a])));
        job.field.measure(if job.looks { wide } else { tight }, at8, &mut self.found);
        let d = job.field.folded(tight, &self.found).get();
        let trust = job.field.trust(tight);
        let r = side * g.h * HALF_DIAGONAL + job.margin;
        // the programs of all eight first: going deeper overwrites `found`
        let mut keep: [Option<(Vec<Ins>, Vec<Ins>)>; 8] = Default::default();
        for i in 0..8 {
            let inside = (0..3).all(|a| (kids[i][a] as usize) * half < g.nb[a]);
            let d = if d[i].is_finite() { d[i] } else { g.h as f32 };
            if !inside || !job.may_hold(d, p[i], side, trust) {
                continue;
            }
            let mut t = self.tapes.pop().unwrap_or_default();
            job.field.near(tight, &self.found, i, r as f32, &mut t.0);
            if job.looks {
                job.field.near(wide, &self.found, i, r as f32 + job.o.reach, &mut t.1);
            }
            keep[i] = Some(t);
        }
        for i in 0..8 {
            if let Some(t) = keep[i].take() {
                then(self, kids[i], &t.0, &t.1);
                self.tapes.push(t);
            }
        }
    }

    fn visit(&mut self, at: [u32; 3], level: u32, tight: &[Ins], wide: &[Ins]) {
        if level == 0 {
            self.block(at, tight, wide);
        } else {
            self.split(at, level, tight, wide, |me, at, tight, wide| me.visit(at, level - 1, tight, wide));
        }
    }

    /// Samples one block and places the vertices of its cells.
    fn block(&mut self, b: [u32; 3], tight: &[Ins], wide: &[Ins]) {
        let (job, field, g) = (self.job, self.job.field, &self.job.grid);
        let (h, h32) = (g.h, g.h as f32);
        let mut plain = std::mem::take(&mut self.plain);
        let tape = if field.stains {
            field.without_stains(tight, &mut plain);
            &plain[..]
        } else {
            tight
        };
        let trust = field.trust(tape);
        let c0: [i64; 3] = b.map(|v| i64::from(v) * B as i64);
        let at: [[f32; C]; 3] = std::array::from_fn(|a| std::array::from_fn(|i| g.at(a, c0[a] + i as i64) as f32));
        // the outermost corners count as outside
        let rim: [[bool; C]; 3] = std::array::from_fn(|a| std::array::from_fn(|i| c0[a] + i as i64 <= 0 || c0[a] + i as i64 >= g.n[a]));
        let id = |i: usize, j: usize, k: usize| (k * C + j) * C + i;
        self.vals.fill(f32::NAN);

        // which 2x2x2-cell parts are near the surface, tested from the 4-cell parts down
        let mut near = [false; 64];
        let middles = |step: usize, base: [usize; 3]| -> [[usize; 3]; 8] {
            std::array::from_fn(|o| {
                [base[0] + (o & 1) * step * 2 + step, base[1] + ((o >> 1) & 1) * step * 2 + step, base[2] + (o >> 2) * step * 2 + step]
            })
        };
        let test = |me: &mut Self, m: &[[usize; 3]; 8], side: f64| -> [bool; 8] {
            let p: [[f32; 3]; 8] = m.map(|m| std::array::from_fn(|a| at[a][m[a]]));
            let d = field.distance(tape, std::array::from_fn(|a| F::of(p.map(|p| p[a])))).get();
            std::array::from_fn(|i| {
                let edge = (0..3).any(|a| rim[a][m[i][a]]);
                let d = if edge || !d[i].is_finite() { h32 } else { d[i] };
                me.vals[id(m[i][0], m[i][1], m[i][2])] = d;
                job.may_hold(d, p[i], side, trust)
            })
        };
        let big = middles(2, [0; 3]);
        let on = test(self, &big, 4.0);
        for o in (0..8).filter(|o| on[*o]) {
            let small = middles(1, big[o].map(|v| v - 2));
            let on = test(self, &small, 2.0);
            for m in (0..8).filter(|m| on[*m]).map(|m| small[m]) {
                near[((m[2] / 2) * 4 + m[1] / 2) * 4 + m[0] / 2] = true;
            }
        }
        // all corners of those parts
        self.pts.clear();
        self.ask.clear();
        for n in (0..64).filter(|n| near[*n]) {
            let (i0, j0, k0) = ((n % 4) * 2, (n / 4 % 4) * 2, (n / 16) * 2);
            for k in k0..k0 + 3 {
                for j in j0..j0 + 3 {
                    for i in i0..i0 + 3 {
                        let c = id(i, j, k);
                        if self.vals[c].is_nan() {
                            self.vals[c] = h32;
                            if !(rim[0][i] || rim[1][j] || rim[2][k]) {
                                self.ask.push(c as u16);
                                self.pts.push([at[0][i], at[1][j], at[2][k]]);
                            }
                        }
                    }
                }
            }
        }
        self.pts.measure(field, tape, h32);
        for (c, d) in self.ask.iter().zip(&self.pts.d) {
            self.vals[*c as usize] = *d;
        }
        // the cells that the surface crosses
        let mut row = [[0u16; C]; C];
        for (k, row) in row.iter_mut().enumerate() {
            for (j, row) in row.iter_mut().enumerate() {
                let from = id(0, j, k);
                *row = self.vals[from..from + C].iter().enumerate().fold(0, |r, (i, v)| r | u16::from(*v < 0.0) << i);
            }
        }
        let mut masks = [0u8; 512];
        let mut occ = [0u64; 8];
        for n in (0..64).filter(|n| near[*n]) {
            for c in 0..8 {
                let (i, j, k) = ((n % 4) * 2 + (c & 1), (n / 4 % 4) * 2 + ((c >> 1) & 1), (n / 16) * 2 + (c >> 2));
                if c0[0] + i as i64 >= g.n[0] || c0[1] + j as i64 >= g.n[1] || c0[2] + k as i64 >= g.n[2] {
                    continue;
                }
                let two = |r: u16| (r >> i) as u8 & 3;
                let mask = two(row[k][j]) | two(row[k][j + 1]) << 2 | two(row[k + 1][j]) << 4 | two(row[k + 1][j + 1]) << 6;
                if mask != 0 && mask != 255 {
                    let lc = (k * 8 + j) * 8 + i;
                    masks[lc] = mask;
                    occ[lc / 64] |= 1 << (lc % 64);
                }
            }
        }
        if occ == [0; 8] {
            self.plain = plain;
            return;
        }
        let cells = || (0..8).flat_map(|w| Bits(occ[w]).map(move |b| w * 64 + b));

        // where the surface crosses the grid's edges
        self.from.clear();
        self.pts.clear();
        let e = (0.03 * h).max(1e-4);
        const AROUND: [V; 4] = [[1.0, -1.0, -1.0], [-1.0, -1.0, 1.0], [-1.0, 1.0, -1.0], [1.0, 1.0, 1.0]];
        for lc in cells() {
            let (ci, cj, ck) = (lc % 8, lc / 8 % 8, lc / 64);
            let edges = &job.table.edge[masks[lc] as usize];
            for ed in (0..12).filter(|e| edges[*e] != 255) {
                let s = job.table.start[ed];
                let (i, j, k, a) = (ci + s[0], cj + s[1], ck + s[2], ed / 4);
                let c = id(i, j, k);
                let slot = a * C * C * C + c;
                if self.slot[slot] != 0 {
                    continue;
                }
                let (fa, fb) = (f64::from(self.vals[c]), f64::from(self.vals[c + [1, C, C * C][a]]));
                let t = if (fa - fb).abs() < 1e-30 { 0.5 } else { (fa / (fa - fb)).clamp(0.0, 1.0) };
                let mut p = [g.at(0, c0[0] + i as i64), g.at(1, c0[1] + j as i64), g.at(2, c0[2] + k as i64)];
                p[a] += t * h;
                self.from.push(p);
                self.slot[slot] = self.from.len() as u16;
                self.used.push(slot as u32);
                for s in AROUND {
                    self.pts.push(std::array::from_fn(|k| (p[k] + s[k] * e) as f32));
                }
            }
        }
        self.pts.measure(field, tape, h32);
        self.crossings.clear();
        for (p, f) in self.from.iter().zip(self.pts.d.as_chunks::<4>().0) {
            let f: [f64; 4] = f.map(f64::from);
            let m: V = std::array::from_fn(|k| AROUND[0][k] * f[0] + AROUND[1][k] * f[1] + AROUND[2][k] * f[2] + AROUND[3][k] * f[3]);
            let mut rec = [p[0] as f32, p[1] as f32, p[2] as f32, 0.0, 0.0, 0.0];
            let l2 = dot(m, m);
            if l2 > 1e-20 {
                let l = l2.sqrt();
                // one step onto the surface: the mean of the four is the value at the crossing
                let step = ((f[0] + f[1] + f[2] + f[3]) * 0.25 / (l / (4.0 * e)).max(0.2)).clamp(-h, h);
                for k in 0..3 {
                    rec[k] = (p[k] - step * m[k] / l) as f32;
                    rec[3 + k] = (m[k] / l) as f32;
                }
            }
            self.crossings.push(rec);
        }

        // one vertex per patch
        let made = &mut self.made;
        let (cell0, vert0, edge0) = (made.mask.len(), made.pos.len(), made.edges.len());
        for lc in cells() {
            let (ci, cj, ck) = (lc % 8, lc / 8 % 8, lc / 64);
            let mask = masks[lc];
            made.mask.push(mask);
            made.first.push((made.pos.len() - vert0) as u16);
            let edges = &job.table.edge[mask as usize];
            let lo = [g.at(0, c0[0] + ci as i64), g.at(1, c0[1] + cj as i64), g.at(2, c0[2] + ck as i64)];
            for patch in 0..job.table.patches[mask as usize] {
                let mut planes = [[0.0; 6]; 12];
                let mut n = 0;
                for ed in (0..12).filter(|e| edges[*e] == patch) {
                    let s = job.table.start[ed];
                    let slot = ed / 4 * C * C * C + id(ci + s[0], cj + s[1], ck + s[2]);
                    planes[n] = self.crossings[self.slot[slot] as usize - 1];
                    n += 1;
                }
                let (p, sharp) = fit(&planes[..n], lo, h);
                made.pos.push(p);
                made.sharp.push(sharp);
            }
            // the three edges from this cell's lowest corner belong to it
            let low = mask & 1;
            for a in 0..3 {
                if (mask >> (1 << a)) & 1 != low {
                    made.edges.push(lc as u16 | (a as u16) << 9 | u16::from(low) << 11);
                }
            }
        }
        for s in self.used.drain(..) {
            self.slot[s as usize] = 0;
        }
        made.blocks.push(Block {
            key: key_of(b),
            at: b,
            maker: 0,
            occ,
            cell: cell0 as u32,
            vert: vert0 as u32,
            edge: edge0 as u32,
            verts: (made.pos.len() - vert0) as u32,
            edges: (made.edges.len() - edge0) as u32,
            vbase: 0,
            ebase: 0,
        });
        if job.looks {
            self.show(vert0, tape, tight, wide);
        }
        self.plain = plain;
    }

    /// Normals, colours and openness of the vertices from `from` on.
    fn show(&mut self, from: usize, tape: &[Ins], tight: &[Ins], wide: &[Ins]) {
        let field = self.job.field;
        let reach = self.job.o.reach;
        let e = 0.02;
        let count = self.made.pos.len();
        for start in (from..count).step_by(N) {
            let end = (start + N).min(count);
            let p8: [[f32; 3]; N] = std::array::from_fn(|i| self.made.pos[(start + i).min(end - 1)]);
            let p: P = std::array::from_fn(|a| F::of(p8.map(|p| p[a])));
            // both ways along each axis: four points would be enough, but lean on the crest of a ripple
            let m: P = std::array::from_fn(|k| {
                let at = |s: f32| field.distance(tape, std::array::from_fn(|a| if a == k { p[a] + s } else { p[a] }));
                at(e) - at(-e)
            });
            let l = crate::lanes::len(m);
            let some = l.gt(F::all(1e-12));
            let n: P = std::array::from_fn(|a| some.pick(m[a] / l, F::all(if a == 2 { 1.0 } else { 0.0 })));
            let look = field.look(tight, p);
            let open = if self.job.o.picture && reach > 0.0 {
                let step = |r: f32| field.distance(wide, std::array::from_fn(|a| p[a] + n[a] * r)) / r;
                (step(reach * 0.35) * 0.45 + step(reach) * 0.55).clamp(0.0, 1.0)
            } else {
                F::all(1.0)
            };
            let (n, c) = (n.map(F::get), look.color.map(F::get));
            let (rough, metal, near, open) = (look.rough.get(), look.metal.get(), look.near.get(), open.get());
            for i in 0..end - start {
                let lin = [c[0][i], c[1][i], c[2][i]];
                // most neighbours share their colour
                if lin != self.last.0 {
                    self.last = (lin, lin.map(|v| v.max(0.0).powf(1.0 / 2.2)));
                }
                let owner = if near[i] >= 0.0 { field.shapes[near[i] as usize].owner as f32 } else { -1.0 };
                self.made.shown.push(Shown {
                    n: [n[0][i], n[1][i], n[2][i]],
                    rough: rough[i],
                    c: self.last.1,
                    metal: metal[i],
                    owner,
                    open: open[i],
                });
            }
        }
    }
}

/// The set bits of a word, lowest first.
struct Bits(u64);
impl Iterator for Bits {
    type Item = usize;
    #[inline(always)]
    fn next(&mut self) -> Option<usize> {
        if self.0 == 0 {
            return None;
        }
        let b = self.0.trailing_zeros() as usize;
        self.0 &= self.0 - 1;
        Some(b)
    }
}

/// From a block's place to its number.
enum Index {
    Grid(Vec<u32>, [usize; 3]),
    Map(HashMap<u64, u32>),
}

impl Index {
    fn new(blocks: &[Block], nb: [usize; 3]) -> Index {
        let all = nb[0].saturating_mul(nb[1]).saturating_mul(nb[2]);
        if all <= (blocks.len() * 64).max(1 << 20) {
            let mut v = vec![u32::MAX; all];
            for (i, b) in blocks.iter().enumerate() {
                let [x, y, z] = b.at.map(|v| v as usize);
                v[(z * nb[1] + y) * nb[0] + x] = i as u32;
            }
            Index::Grid(v, nb)
        } else {
            Index::Map(blocks.iter().enumerate().map(|(i, b)| (b.key, i as u32)).collect())
        }
    }
    #[inline(always)]
    fn find(&self, b: [i64; 3]) -> Option<usize> {
        let i = match self {
            Index::Grid(v, nb) => {
                let [x, y, z] = b.map(|v| v as usize);
                if x >= nb[0] || y >= nb[1] || z >= nb[2] { u32::MAX } else { v[(z * nb[1] + y) * nb[0] + x] }
            }
            Index::Map(m) => m.get(&key_of(b.map(|v| v as u32))).copied().unwrap_or(u32::MAX),
        };
        (i != u32::MAX).then_some(i as usize)
    }
}

/// A finished mesh.
pub struct Mesh {
    pub info: Info,
    pub pos: Vec<[f32; 3]>,
    pub tris: Vec<[u32; 3]>,
    /// Without `picture`: colours, if asked for.
    pub colors: Vec<[f32; 3]>,
    /// With `picture`: a vertex for each position, then the extra ones along sharp edges.
    pub picture: Vec<Vertex>,
}

pub fn mesh(field: &Field, zones: &[Zone], o: &Options, stop: &Stop) -> Result<Mesh, Trouble> {
    let (h, threads) = (o.cell, o.threads as usize);
    if !o.lo.iter().chain(&o.hi).all(|v| v.is_finite()) || !h.is_finite() || h <= 0.0 {
        return Err(Trouble::TooBig);
    }
    if field.all.is_empty() {
        return Err(Trouble::Nothing);
    }
    let pad = 2.0 * h;
    let mut n = [0; 3];
    for a in 0..3 {
        let cells = ((o.hi[a] - o.lo[a]).max(0.0) + 2.0 * pad) / h;
        if cells > MAX_AXIS_CELLS {
            return Err(Trouble::TooBig);
        }
        n[a] = (cells.ceil() as i64).max(2);
    }
    let nb = n.map(|v| (v as usize).div_ceil(B));
    let looks = o.picture || o.colors;
    let job = Job {
        field,
        zones,
        o,
        grid: Grid { origin: o.lo.map(|v| v - pad), h, n, nb },
        table: table(),
        looks,
        // the probes around a crossing and around a vertex
        margin: (0.03 * h).max(0.02) * 1.8 + 0.01,
    };

    // 1. the top of the octree, until there is enough to share
    let top = nb.iter().copied().max().unwrap_or(1);
    let level = top.next_power_of_two().trailing_zeros();
    let mut nodes = vec![Node { at: [0; 3], level, tight: field.all.clone(), wide: field.all.clone() }];
    let mut first = job.worker();
    while nodes.first().is_some_and(|n| n.level > 0) && nodes.len() < threads * 24 {
        let mut next = Vec::with_capacity(nodes.len() * 4);
        for n in &nodes {
            first.split(n.at, n.level, &n.tight, &n.wide, |_, at, t, w| {
                next.push(Node { at, level: n.level - 1, tight: t.to_vec(), wide: w.to_vec() })
            });
        }
        nodes = next;
    }
    drop(first);
    // 2. the rest of it, block by block
    let made: Vec<Made> = share(
        threads,
        nodes.len(),
        1,
        stop,
        || job.worker(),
        |w, i| {
            if w.made.blocks.len() < MAX_BLOCKS {
                w.visit(nodes[i].at, nodes[i].level, &nodes[i].tight, &nodes[i].wide);
            }
        },
    )
    .into_iter()
    .map(|w| w.made)
    .collect();
    if stop.now() {
        return Err(Trouble::Cancelled);
    }
    let mut blocks: Vec<Block> = Vec::with_capacity(made.iter().map(|m| m.blocks.len()).sum());
    let mut made = made;
    for (i, m) in made.iter_mut().enumerate() {
        blocks.extend(m.blocks.drain(..).map(|b| Block { maker: i as u32, ..b }));
    }
    let made = made;
    // the same order whichever thread was quicker
    blocks.sort_unstable_by_key(|b| b.key);
    let total: usize = made.iter().map(|m| m.pos.len()).sum();
    if blocks.len() >= MAX_BLOCKS || total > MAX_VERTICES {
        return Err(Trouble::TooBig);
    }
    if total == 0 {
        return Err(Trouble::Nothing);
    }
    let mut pos: Vec<[f32; 3]> = Vec::with_capacity(total);
    let mut quads = 0u32;
    for b in &mut blocks {
        b.vbase = pos.len() as u32;
        b.ebase = quads;
        quads += b.edges;
        pos.extend_from_slice(&made[b.maker as usize].pos[b.vert as usize..(b.vert + b.verts) as usize]);
    }

    // 3. a quad for every crossed edge, from the four cells around it
    let index = Index::new(&blocks, nb);
    let mut tris = vec![[u32::MAX; 3]; quads as usize * 2];
    let slots = Slots::new(&mut tris);
    let missed: usize = share(
        threads,
        blocks.len(),
        32,
        stop,
        || 0,
        |missed, i| {
            let b = &blocks[i];
            let base = b.at.map(|v| i64::from(v) * B as i64);
            let edges = &made[b.maker as usize].edges[b.edge as usize..(b.edge + b.edges) as usize];
            for (k, code) in edges.iter().enumerate() {
                let (lc, axis, below) = ((code & 511) as i64, (code >> 9 & 3) as usize, code >> 11 & 1 == 1);
                let p = [base[0] + lc % 8, base[1] + lc / 8 % 8, base[2] + lc / 64];
                let mut q = [u32::MAX; 4];
                for (c, (u, v)) in [(0, 0), (1, 0), (1, 1), (0, 1)].into_iter().enumerate() {
                    let mut cell = p;
                    cell[(axis + 1) % 3] -= u;
                    cell[(axis + 2) % 3] -= v;
                    if cell.iter().any(|v| *v < 0) {
                        continue;
                    }
                    let home = cell.map(|v| v >> 3);
                    let o = if home == b.at.map(i64::from) { Some(b) } else { index.find(home).map(|i| &blocks[i]) };
                    let Some(o) = o else { continue };
                    let Some(rank) = o.rank(((cell[2] & 7) * 64 + (cell[1] & 7) * 8 + (cell[0] & 7)) as usize) else { continue };
                    let m = &made[o.maker as usize];
                    let patch = job.table.edge[m.mask[o.cell as usize + rank] as usize][axis * 4 + u as usize + 2 * v as usize];
                    if patch != 255 {
                        q[c] = o.vbase + u32::from(m.first[o.cell as usize + rank]) + u32::from(patch);
                    }
                }
                if q.contains(&u32::MAX) {
                    *missed += 1;
                    continue;
                }
                if !below {
                    q.swap(1, 3);
                }
                let far = |a: u32, b: u32| {
                    let (a, b) = (pos[a as usize], pos[b as usize]);
                    (a[0] - b[0]).powi(2) + (a[1] - b[1]).powi(2) + (a[2] - b[2]).powi(2)
                };
                let two = if far(q[0], q[2]) <= far(q[1], q[3]) {
                    [[q[0], q[1], q[2]], [q[0], q[2], q[3]]]
                } else {
                    [[q[0], q[1], q[3]], [q[1], q[2], q[3]]]
                };
                let to = (b.ebase as usize + k) * 2;
                // each edge has its own two places
                unsafe {
                    slots.put(to, two[0]);
                    slots.put(to + 1, two[1]);
                }
            }
        },
    )
    .into_iter()
    .sum();
    if stop.now() {
        return Err(Trouble::Cancelled);
    }
    if missed > 0 {
        tris.retain(|t| t[0] != u32::MAX);
    }
    if tris.is_empty() {
        return Err(Trouble::Nothing);
    }

    let mut info = Info {
        vertices: total,
        triangles: tris.len(),
        blocks: blocks.len(),
        cells: made.iter().map(|m| m.mask.len()).sum(),
        sharp: made.iter().map(|m| m.sharp.iter().filter(|s| **s).count()).sum(),
        closed: false,
        lo: [f32::INFINITY; 3],
        hi: [f32::NEG_INFINITY; 3],
    };
    for p in &pos {
        for a in 0..3 {
            info.lo[a] = info.lo[a].min(p[a]);
            info.hi[a] = info.hi[a].max(p[a]);
        }
    }

    // 4. which triangles meet at each vertex
    let mut first = vec![0u32; total + 1];
    for t in &tris {
        for v in t {
            first[*v as usize + 1] += 1;
        }
    }
    for i in 0..total {
        first[i + 1] += first[i];
    }
    let mut fill = first.clone();
    let mut corners = vec![0u32; tris.len() * 3];
    for (f, t) in tris.iter().enumerate() {
        for (k, v) in t.iter().enumerate() {
            let at = &mut fill[*v as usize];
            corners[*at as usize] = (f * 3 + k) as u32;
            *at += 1;
        }
    }
    drop(fill);
    let around = |v: usize| &corners[first[v] as usize..first[v + 1] as usize];

    let mut colors = Vec::new();
    let mut picture = Vec::new();
    if o.picture {
        (picture, tris) = split_edges(&blocks, &made, &pos, tris, around, threads, stop);
        info.vertices = picture.len();
    } else {
        if o.colors {
            colors.reserve(total);
            for b in &blocks {
                colors.extend(made[b.maker as usize].shown[b.vert as usize..(b.vert + b.verts) as usize].iter().map(|s| s.c));
            }
        }
        // closed: whoever leaves a vertex along an edge, a neighbour comes back
        let open: usize = share(
            threads,
            total,
            4096,
            stop,
            || (0, Vec::new(), Vec::new()),
            |(open, out, back), v| {
                out.clear();
                back.clear();
                for c in around(v) {
                    let t = tris[*c as usize / 3];
                    let k = *c as usize % 3;
                    let (next, prev) = (t[(k + 1) % 3], t[(k + 2) % 3]);
                    if next as usize != v {
                        out.push(next);
                    }
                    if prev as usize != v {
                        back.push(prev);
                    }
                }
                out.sort_unstable();
                back.sort_unstable();
                *open += usize::from(out != back);
            },
        )
        .into_iter()
        .map(|t| t.0)
        .sum();
        info.closed = open == 0;
    }
    if stop.now() {
        return Err(Trouble::Cancelled);
    }
    Ok(Mesh { info, pos, tris, colors, picture })
}

/// Splits vertices along edges sharper than 35 degrees, so that boxes stay crisp. Up to 60 degrees the two
/// sides come apart little by little: a crease that hovers around the limit would look torn otherwise.
fn split_edges<'a>(
    blocks: &[Block],
    made: &[Made],
    pos: &[[f32; 3]],
    mut tris: Vec<[u32; 3]>,
    around: impl Fn(usize) -> &'a [u32] + Sync,
    threads: usize,
    stop: &Stop,
) -> (Vec<Vertex>, Vec<[u32; 3]>) {
    let limit = 35.0_f32.to_radians().cos();
    let sub = |a: [f32; 3], b: [f32; 3]| [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
    let dot = |a: [f32; 3], b: [f32; 3]| a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
    let norm = |a: [f32; 3]| {
        let l = dot(a, a).sqrt();
        if l > 1e-12 { a.map(|v| v / l) } else { [0.0, 0.0, 1.0] }
    };
    // which way every triangle faces, and twice its size
    let mut faces = vec![[0.0f32; 4]; tris.len()];
    let out = Slots::new(&mut faces);
    share(
        threads,
        tris.len(),
        4096,
        stop,
        || (),
        |_, f| {
            let [a, b, c] = tris[f].map(|v| pos[v as usize]);
            let (u, v) = (sub(b, a), sub(c, a));
            let n = [u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]];
            let [x, y, z] = norm(n);
            // one place per triangle
            unsafe { out.put(f, [x, y, z, dot(n, n).sqrt()]) };
        },
    );
    // every vertex keeps its place; the extra ones along edges come after
    #[derive(Default)]
    struct Extra {
        /// The vertex, and which corners use it.
        made: Vec<(u32, Vertex)>,
        corners: Vec<(u32, u32)>,
    }
    let mut picture = vec![Vertex::default(); pos.len()];
    let out = Slots::new(&mut picture);
    let extras = share(threads, blocks.len(), 32, stop, Extra::default, |x, i| {
        let b = &blocks[i];
        let shown = &made[b.maker as usize].shown[b.vert as usize..(b.vert + b.verts) as usize];
        let mut seeds: Vec<[f32; 3]> = Vec::new();
        let mut sums: Vec<[f32; 3]> = Vec::new();
        let mut member: Vec<u32> = Vec::new();
        for (j, s) in shown.iter().enumerate() {
            let v = b.vbase as usize + j;
            let vertex = |n: [f32; 3]| Vertex {
                p: [pos[v][0], pos[v][1], pos[v][2], s.owner],
                n: [n[0], n[1], n[2], s.rough],
                c: [s.c[0], s.c[1], s.c[2], s.metal],
                e: [s.n[0], s.n[1], s.n[2], s.open],
            };
            let own = around(v);
            let face = |c: u32| faces[c as usize / 3];
            let unit = |f: [f32; 4]| [f[0], f[1], f[2]];
            let one = own.first().map(|c| unit(face(*c)));
            let mut n = s.n;
            if let Some(one) = one
                && own.iter().any(|c| dot(one, unit(face(*c))) <= limit)
            {
                seeds.clear();
                sums.clear();
                member.clear();
                for c in own {
                    let f = face(*c);
                    let u = unit(f);
                    let k = seeds.iter().position(|s| dot(*s, u) > limit).unwrap_or_else(|| {
                        seeds.push(u);
                        sums.push([0.0; 3]);
                        seeds.len() - 1
                    });
                    for a in 0..3 {
                        sums[k][a] += u[a] * f[3];
                    }
                    member.push(k as u32);
                }
                if seeds.len() > 1 {
                    for sum in sums.iter_mut() {
                        let side = norm(*sum);
                        let t = ((0.954 - dot(side, s.n)) / (0.954 - 0.866)).clamp(0.0, 1.0);
                        let t = t * t * (3.0 - 2.0 * t);
                        *sum = std::array::from_fn(|a| s.n[a] + (side[a] - s.n[a]) * t);
                    }
                    n = norm(sums[0]);
                    let base = x.made.len() as u32;
                    x.made.extend(sums[1..].iter().map(|s| (v as u32, vertex(norm(*s)))));
                    x.corners.extend(own.iter().zip(&member).filter(|(_, m)| **m > 0).map(|(c, m)| (*c, base + m - 1)));
                }
            }
            // one place per vertex
            unsafe { out.put(v, vertex(n)) };
        }
    });
    // in the order of the vertices they belong to, whichever thread made them
    let mut order: Vec<(u32, u32, u32)> =
        extras.iter().enumerate().flat_map(|(w, x)| x.made.iter().enumerate().map(move |(i, (v, _))| (*v, w as u32, i as u32))).collect();
    order.sort_unstable();
    let mut place: Vec<Vec<u32>> = extras.iter().map(|x| vec![0; x.made.len()]).collect();
    for (w, i) in order.iter().map(|o| (o.1 as usize, o.2 as usize)) {
        place[w][i] = picture.len() as u32;
        picture.push(extras[w].made[i].1);
    }
    for (x, place) in extras.iter().zip(&place) {
        for (c, i) in &x.corners {
            tris[*c as usize / 3][*c as usize % 3] = place[*i as usize];
        }
    }
    (picture, tris)
}
