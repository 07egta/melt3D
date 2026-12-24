//! What crosses the border to Swift: the same structs as `CMeltEngine/include/melt_engine.h`.

use std::ffi::c_void;

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct List {
    pub first: u32,
    pub count: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Shape {
    pub kind: u32,
    pub op: u32,
    pub owner: i32,
    pub chamfer: u32,
    pub inv: [f32; 9],
    pub pos: [f32; 3],
    pub inv_scale: [f32; 3],
    pub min_scale: f32,
    pub size: [f32; 3],
    pub round: f32,
    pub params: [f32; 4],
    pub half: [f32; 3],
    pub base_half: [f32; 3],
    pub shell: f32,
    pub orient: f32,
    pub limit: f32,
    pub blend: f32,
    pub bound: [f32; 4],
    pub twist_axis: i32,
    pub twist: [f32; 5],
    pub ripple_mode: i32,
    pub ripple_count: f32,
    pub ripple_detail: u32,
    pub ripple_keep: u32,
    pub ripple: [f32; 4],
    pub face_axis: i32,
    pub face: [f32; 3],
    pub color: [f32; 3],
    pub color2: [f32; 3],
    pub rough: f32,
    pub metal: f32,
    pub grad_axis: i32,
    pub grad_local: u32,
    pub grad_flip: u32,
    pub grad: [f32; 5],
    pub outline: List,
    pub outline2: List,
    pub path: List,
    pub spheres: List,
    pub blends: List,
    pub curve_kmax: f32,
    pub curve_closed: f32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Inst {
    pub m: [f32; 9],
    pub t: [f32; 3],
    pub s: f32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Group {
    pub first: u32,
    pub count: u32,
    pub inst_first: u32,
    pub inst_count: u32,
    pub op: u32,
    pub blend: f32,
    pub depth: i32,
    pub linked: u32,
    pub direct: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Zone {
    pub c: [f32; 3],
    pub radius: f32,
    pub rate: f32,
}

#[repr(C)]
pub struct Scene {
    shapes: *const Shape,
    shape_count: usize,
    groups: *const Group,
    group_count: usize,
    insts: *const Inst,
    inst_count: usize,
    zones: *const Zone,
    zone_count: usize,
    numbers: *const f32,
    number_count: usize,
    pub mode: u32,
    pub drip: f32,
    pub ripple: f32,
}

/// # Safety
/// `p` points at `n` readable items, or `n` is 0.
unsafe fn list<'a, T>(p: *const T, n: usize) -> &'a [T] {
    if p.is_null() || n == 0 { &[] } else { unsafe { std::slice::from_raw_parts(p, n) } }
}

// The caller keeps every list alive and unchanged while the engine works (see the header).
impl Scene {
    pub fn shapes(&self) -> &[Shape] {
        unsafe { list(self.shapes, self.shape_count) }
    }
    pub fn groups(&self) -> &[Group] {
        unsafe { list(self.groups, self.group_count) }
    }
    pub fn insts(&self) -> &[Inst] {
        unsafe { list(self.insts, self.inst_count) }
    }
    pub fn zones(&self) -> &[Zone] {
        unsafe { list(self.zones, self.zone_count) }
    }
    fn numbers(&self) -> &[f32] {
        unsafe { list(self.numbers, self.number_count) }
    }
    /// The items of a list, `W` floats each; empty when the list does not fit.
    pub fn items<const W: usize>(&self, l: List) -> Vec<[f32; W]> {
        let from = l.first as usize;
        let all = self.numbers().get(from..from + l.count as usize * W).unwrap_or(&[]);
        all.as_chunks::<W>().0.to_vec()
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Options {
    pub lo: [f64; 3],
    pub hi: [f64; 3],
    pub cell: f64,
    pub threads: u32,
    pub caution: f32,
    pub picture: bool,
    pub colors: bool,
    pub reach: f32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Vertex {
    pub p: [f32; 4],
    pub n: [f32; 4],
    pub c: [f32; 4],
    pub e: [f32; 4],
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Info {
    pub vertices: usize,
    pub triangles: usize,
    pub blocks: usize,
    pub cells: usize,
    pub sharp: usize,
    pub closed: bool,
    pub lo: [f32; 3],
    pub hi: [f32; 3],
}

pub type Cancel = Option<unsafe extern "C" fn(*mut c_void) -> bool>;
