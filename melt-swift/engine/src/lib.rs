//! The heavy sums of Melt 3D Swift. See `Sources/CMeltEngine/include/melt_engine.h` for the way in.

mod abi;
mod crew;
mod lanes;
mod mesher;
mod scene;
mod shapes;

use abi::{Cancel, Info, Options, Scene, Vertex};
use lanes::{F, N};
use mesher::{Mesh, Trouble};
use std::ffi::c_void;

/// # Safety
/// `scene` and `options` are as the header says, `status` is writable, and everything they point
/// at stays as it is until this returns. `cancel` may be called from any thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn melt_mesh(
    scene: *const Scene,
    options: *const Options,
    cancel: Cancel,
    context: *mut c_void,
    status: *mut i32,
) -> *mut Mesh {
    let (scene, options) = unsafe { (&*scene, &*options) };
    let field = scene::Field::new(scene);
    let made = mesher::mesh(&field, scene.zones(), options, &crew::Stop::new(cancel, context));
    let (mesh, code) = match made {
        Ok(m) => (Box::into_raw(Box::new(m)), 0),
        Err(Trouble::Cancelled) => (std::ptr::null_mut(), 1),
        Err(Trouble::Nothing) => (std::ptr::null_mut(), 2),
        Err(Trouble::TooBig) => (std::ptr::null_mut(), 3),
    };
    unsafe { *status = code };
    mesh
}

/// # Safety
/// `job` comes from `melt_mesh`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn melt_info(job: *const Mesh) -> Info {
    unsafe { (*job).info }
}

/// # Safety
/// `job` comes from `melt_mesh`; the lists have room for what `melt_info` says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn melt_take_picture(job: *const Mesh, vertices: *mut Vertex, indices: *mut u32) {
    unsafe {
        let m = &*job;
        std::ptr::copy_nonoverlapping(m.picture.as_ptr(), vertices, m.picture.len());
        std::ptr::copy_nonoverlapping(m.tris.as_ptr().cast::<u32>(), indices, m.tris.len() * 3);
    }
}

/// # Safety
/// As `melt_take_picture`; a list that is null is left out.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn melt_take_mesh(job: *const Mesh, positions: *mut f64, triangles: *mut u32, colors: *mut f32) {
    unsafe {
        let m = &*job;
        if !positions.is_null() {
            for (i, p) in m.pos.iter().enumerate() {
                *positions.add(i * 4).cast::<[f64; 4]>() = [f64::from(p[0]), f64::from(p[1]), f64::from(p[2]), 0.0];
            }
        }
        if !triangles.is_null() {
            for (i, t) in m.tris.iter().enumerate() {
                *triangles.add(i * 4).cast::<[u32; 4]>() = [t[0], t[1], t[2], 0];
            }
        }
        if !colors.is_null() {
            for (i, c) in m.colors.iter().enumerate() {
                *colors.add(i * 4).cast::<[f32; 4]>() = [c[0], c[1], c[2], 0.0];
            }
        }
    }
}

/// # Safety
/// `job` comes from `melt_mesh` and is not used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn melt_free(job: *mut Mesh) {
    if !job.is_null() {
        drop(unsafe { Box::from_raw(job) });
    }
}

/// # Safety
/// `scene` is as the header says, `points` holds `count * 3` floats and `out` has room for `count * 8`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn melt_sample(scene: *const Scene, points: *const f32, count: usize, out: *mut f32) {
    let field = scene::Field::new(unsafe { &*scene });
    if count == 0 {
        return;
    }
    let (points, out) = unsafe { (std::slice::from_raw_parts(points, count * 3), std::slice::from_raw_parts_mut(out, count * 8)) };
    for (p, o) in points.chunks(N * 3).zip(out.chunks_mut(N * 8)) {
        let n = p.len() / 3;
        let at = std::array::from_fn(|a| F::of(std::array::from_fn(|i| p[i.min(n - 1) * 3 + a])));
        let look = field.look(&field.all, at);
        let d = field.distance(&field.all, at).get();
        let c = look.color.map(F::get);
        let (rough, metal, near) = (look.rough.get(), look.metal.get(), look.near.get());
        for i in 0..n {
            let owner = if near[i] >= 0.0 { field.shapes[near[i] as usize].owner as f32 } else { -1.0 };
            let c: [f32; 3] = std::array::from_fn(|a| c[a][i].max(0.0).powf(1.0 / 2.2));
            o[i * 8..i * 8 + 8].copy_from_slice(&[d[i], c[0], c[1], c[2], rough[i], metal[i], owner, 0.0]);
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn melt_version() -> u32 {
    1
}
