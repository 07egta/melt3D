//! Sharing work between threads, and stopping early.

use crate::abi::Cancel;
use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

pub struct Stop {
    ask: Cancel,
    context: *mut c_void,
    stopped: AtomicBool,
}
// the caller promises that its question may be asked from any thread (see the header)
unsafe impl Sync for Stop {}

impl Stop {
    pub fn new(ask: Cancel, context: *mut c_void) -> Stop {
        Stop { ask, context, stopped: AtomicBool::new(false) }
    }
    pub fn now(&self) -> bool {
        if self.stopped.load(Ordering::Relaxed) {
            return true;
        }
        let stop = self.ask.is_some_and(|f| unsafe { f(self.context) });
        if stop {
            self.stopped.store(true, Ordering::Relaxed);
        }
        stop
    }
}

/// Someone is waiting for this: keep it off the slow cores.
fn hurry() {
    #[cfg(target_os = "macos")]
    {
        unsafe extern "C" {
            fn pthread_set_qos_class_self_np(class: u32, priority: i32) -> i32;
        }
        // QOS_CLASS_USER_INITIATED
        unsafe { pthread_set_qos_class_self_np(0x19, 0) };
    }
}

/// Runs `f` for every index below `count` on up to `threads` threads, `chunk` at a time, and
/// returns what each thread made. The calling thread works too.
pub fn share<T: Send>(
    threads: usize,
    count: usize,
    chunk: usize,
    stop: &Stop,
    make: impl Fn() -> T + Sync,
    f: impl Fn(&mut T, usize) + Sync,
) -> Vec<T> {
    let next = AtomicUsize::new(0);
    let work = || {
        let mut mine = make();
        loop {
            let from = next.fetch_add(chunk, Ordering::Relaxed);
            if from >= count || stop.now() {
                return mine;
            }
            for i in from..(from + chunk).min(count) {
                f(&mut mine, i);
            }
        }
    };
    let helpers = threads.clamp(1, 64).min(count.div_ceil(chunk)).saturating_sub(1);
    if helpers == 0 {
        return vec![work()];
    }
    std::thread::scope(|s| {
        let others: Vec<_> = (0..helpers)
            .map(|_| {
                s.spawn(|| {
                    hurry();
                    work()
                })
            })
            .collect();
        let mut all = vec![work()];
        all.extend(others.into_iter().filter_map(|h| h.join().ok()));
        all
    })
}

/// A list that several threads fill, each its own places.
pub struct Slots<T>(*mut T, usize);
unsafe impl<T: Send> Sync for Slots<T> {}

impl<T: Copy> Slots<T> {
    pub fn new(v: &mut [T]) -> Slots<T> {
        Slots(v.as_mut_ptr(), v.len())
    }
    /// # Safety
    /// No two threads may use the same place.
    #[inline(always)]
    pub unsafe fn put(&self, i: usize, v: T) {
        debug_assert!(i < self.1);
        unsafe { *self.0.add(i) = v };
    }
}
