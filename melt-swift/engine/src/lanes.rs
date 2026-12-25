//! Eight floats at a time. On Apple silicon these are two NEON registers; anywhere else plain
//! arrays that the compiler turns into whatever the machine has.

pub const N: usize = 8;

#[cfg(target_arch = "aarch64")]
mod imp {
    use core::arch::aarch64::*;

    #[derive(Clone, Copy)]
    pub struct F(float32x4_t, float32x4_t);
    /// A yes or no per lane.
    #[derive(Clone, Copy)]
    pub struct M(uint32x4_t, uint32x4_t);

    // NEON is part of every aarch64 Mac, so these intrinsics are always there.
    macro_rules! both {
        ($f:ident, $a:expr) => {
            unsafe { F($f($a.0), $f($a.1)) }
        };
        ($f:ident, $a:expr, $b:expr) => {
            unsafe { F($f($a.0, $b.0), $f($a.1, $b.1)) }
        };
    }
    macro_rules! mask {
        ($f:ident, $a:expr, $b:expr) => {
            unsafe { M($f($a.0, $b.0), $f($a.1, $b.1)) }
        };
    }

    impl F {
        #[inline(always)]
        pub fn all(v: f32) -> F {
            unsafe { F(vdupq_n_f32(v), vdupq_n_f32(v)) }
        }
        #[inline(always)]
        pub fn of(a: [f32; 8]) -> F {
            unsafe { F(vld1q_f32(a.as_ptr()), vld1q_f32(a.as_ptr().add(4))) }
        }
        #[inline(always)]
        pub fn get(self) -> [f32; 8] {
            let mut a = [0.0; 8];
            unsafe {
                vst1q_f32(a.as_mut_ptr(), self.0);
                vst1q_f32(a.as_mut_ptr().add(4), self.1);
            }
            a
        }
        /// The smaller; a lane that is not a number loses.
        #[inline(always)]
        pub fn min(self, b: F) -> F {
            both!(vminnmq_f32, self, b)
        }
        #[inline(always)]
        pub fn max(self, b: F) -> F {
            both!(vmaxnmq_f32, self, b)
        }
        #[inline(always)]
        pub fn abs(self) -> F {
            both!(vabsq_f32, self)
        }
        #[inline(always)]
        pub fn sqrt(self) -> F {
            both!(vsqrtq_f32, self)
        }
        #[inline(always)]
        pub fn floor(self) -> F {
            both!(vrndmq_f32, self)
        }
        #[inline(always)]
        pub fn lt(self, b: F) -> M {
            mask!(vcltq_f32, self, b)
        }
        #[inline(always)]
        pub fn le(self, b: F) -> M {
            mask!(vcleq_f32, self, b)
        }
        #[inline(always)]
        pub fn gt(self, b: F) -> M {
            mask!(vcgtq_f32, self, b)
        }
        #[inline(always)]
        pub fn ge(self, b: F) -> M {
            mask!(vcgeq_f32, self, b)
        }
        #[inline(always)]
        pub(super) fn add_(self, b: F) -> F {
            both!(vaddq_f32, self, b)
        }
        #[inline(always)]
        pub(super) fn sub_(self, b: F) -> F {
            both!(vsubq_f32, self, b)
        }
        #[inline(always)]
        pub(super) fn mul_(self, b: F) -> F {
            both!(vmulq_f32, self, b)
        }
        #[inline(always)]
        pub(super) fn div_(self, b: F) -> F {
            both!(vdivq_f32, self, b)
        }
        #[inline(always)]
        pub(super) fn neg_(self) -> F {
            both!(vnegq_f32, self)
        }
    }

    impl M {
        #[inline(always)]
        pub fn and(self, b: M) -> M {
            mask!(vandq_u32, self, b)
        }
        #[inline(always)]
        pub fn or(self, b: M) -> M {
            mask!(vorrq_u32, self, b)
        }
        #[inline(always)]
        pub fn xor(self, b: M) -> M {
            mask!(veorq_u32, self, b)
        }
        #[inline(always)]
        pub fn not(self) -> M {
            unsafe { M(vmvnq_u32(self.0), vmvnq_u32(self.1)) }
        }
        #[inline(always)]
        pub fn no() -> M {
            unsafe { M(vdupq_n_u32(0), vdupq_n_u32(0)) }
        }
        #[inline(always)]
        pub fn pick(self, yes: F, no: F) -> F {
            unsafe { F(vbslq_f32(self.0, yes.0, no.0), vbslq_f32(self.1, yes.1, no.1)) }
        }
        #[inline(always)]
        pub fn every(self) -> bool {
            unsafe { vminvq_u32(vandq_u32(self.0, self.1)) != 0 }
        }
    }
}

#[cfg(not(target_arch = "aarch64"))]
mod imp {
    #[derive(Clone, Copy)]
    #[repr(C, align(32))]
    pub struct F([f32; 8]);
    #[derive(Clone, Copy)]
    #[repr(C, align(32))]
    pub struct M([u32; 8]);

    #[inline(always)]
    fn two(a: F, b: F, f: impl Fn(f32, f32) -> f32) -> F {
        let mut o = [0.0; 8];
        for i in 0..8 {
            o[i] = f(a.0[i], b.0[i]);
        }
        F(o)
    }
    #[inline(always)]
    fn ask(a: F, b: F, f: impl Fn(f32, f32) -> bool) -> M {
        let mut o = [0; 8];
        for i in 0..8 {
            o[i] = if f(a.0[i], b.0[i]) { u32::MAX } else { 0 };
        }
        M(o)
    }
    #[inline(always)]
    fn bits(a: M, b: M, f: impl Fn(u32, u32) -> u32) -> M {
        let mut o = [0; 8];
        for i in 0..8 {
            o[i] = f(a.0[i], b.0[i]);
        }
        M(o)
    }

    impl F {
        #[inline(always)]
        pub fn all(v: f32) -> F {
            F([v; 8])
        }
        #[inline(always)]
        pub fn of(a: [f32; 8]) -> F {
            F(a)
        }
        #[inline(always)]
        pub fn get(self) -> [f32; 8] {
            self.0
        }
        #[inline(always)]
        pub fn min(self, b: F) -> F {
            two(self, b, f32::min)
        }
        #[inline(always)]
        pub fn max(self, b: F) -> F {
            two(self, b, f32::max)
        }
        #[inline(always)]
        pub fn abs(self) -> F {
            two(self, self, |a, _| a.abs())
        }
        #[inline(always)]
        pub fn sqrt(self) -> F {
            two(self, self, |a, _| a.sqrt())
        }
        #[inline(always)]
        pub fn floor(self) -> F {
            two(self, self, |a, _| a.floor())
        }
        #[inline(always)]
        pub fn lt(self, b: F) -> M {
            ask(self, b, |a, b| a < b)
        }
        #[inline(always)]
        pub fn le(self, b: F) -> M {
            ask(self, b, |a, b| a <= b)
        }
        #[inline(always)]
        pub fn gt(self, b: F) -> M {
            ask(self, b, |a, b| a > b)
        }
        #[inline(always)]
        pub fn ge(self, b: F) -> M {
            ask(self, b, |a, b| a >= b)
        }
        #[inline(always)]
        pub(super) fn add_(self, b: F) -> F {
            two(self, b, |a, b| a + b)
        }
        #[inline(always)]
        pub(super) fn sub_(self, b: F) -> F {
            two(self, b, |a, b| a - b)
        }
        #[inline(always)]
        pub(super) fn mul_(self, b: F) -> F {
            two(self, b, |a, b| a * b)
        }
        #[inline(always)]
        pub(super) fn div_(self, b: F) -> F {
            two(self, b, |a, b| a / b)
        }
        #[inline(always)]
        pub(super) fn neg_(self) -> F {
            two(self, self, |a, _| -a)
        }
    }

    impl M {
        #[inline(always)]
        pub fn and(self, b: M) -> M {
            bits(self, b, |a, b| a & b)
        }
        #[inline(always)]
        pub fn or(self, b: M) -> M {
            bits(self, b, |a, b| a | b)
        }
        #[inline(always)]
        pub fn xor(self, b: M) -> M {
            bits(self, b, |a, b| a ^ b)
        }
        #[inline(always)]
        pub fn not(self) -> M {
            bits(self, self, |a, _| !a)
        }
        #[inline(always)]
        pub fn no() -> M {
            M([0; 8])
        }
        #[inline(always)]
        pub fn pick(self, yes: F, no: F) -> F {
            let mut o = [0.0; 8];
            for i in 0..8 {
                o[i] = f32::from_bits((yes.0[i].to_bits() & self.0[i]) | (no.0[i].to_bits() & !self.0[i]));
            }
            F(o)
        }
        #[inline(always)]
        pub fn every(self) -> bool {
            self.0.iter().all(|v| *v != 0)
        }
    }
}

pub use imp::{F, M};

macro_rules! op {
    ($tr:ident, $f:ident, $inner:ident) => {
        impl std::ops::$tr for F {
            type Output = F;
            #[inline(always)]
            fn $f(self, b: F) -> F {
                self.$inner(b)
            }
        }
        impl std::ops::$tr<f32> for F {
            type Output = F;
            #[inline(always)]
            fn $f(self, b: f32) -> F {
                self.$inner(F::all(b))
            }
        }
    };
}
op!(Add, add, add_);
op!(Sub, sub, sub_);
op!(Mul, mul, mul_);
op!(Div, div, div_);
impl std::ops::Neg for F {
    type Output = F;
    #[inline(always)]
    fn neg(self) -> F {
        self.neg_()
    }
}

#[allow(clippy::excessive_precision)]
impl F {
    #[inline(always)]
    pub fn clamp(self, lo: f32, hi: f32) -> F {
        self.max(F::all(lo)).min(F::all(hi))
    }
    #[inline(always)]
    pub fn pos(self) -> F {
        self.max(F::all(0.0))
    }
    #[inline(always)]
    pub fn sq(self) -> F {
        self * self
    }
    #[inline(always)]
    pub fn hypot(self, b: F) -> F {
        (self * self + b * b).sqrt()
    }
    /// -1 below zero, 1 elsewhere.
    #[inline(always)]
    pub fn sgn(self) -> F {
        self.lt(F::all(0.0)).pick(F::all(-1.0), F::all(1.0))
    }

    /// Sine and cosine (the Cephes polynomials: right to about a float's last digit up to a few
    /// thousand turns).
    #[inline(always)]
    pub fn sin_cos(self) -> (F, F) {
        // the nearest multiple of pi / 2, and what is left of it
        let k = (self * std::f32::consts::FRAC_2_PI + 0.5).floor();
        let x = ((self - k * 1.570_312_5) - k * 4.837_512_969_970_703_125e-4) - k * 7.549_789_948_768_648e-8;
        let z = x * x;
        let s = ((z * -1.951_529_589_1e-4 + 8.332_160_873_6e-3) * z - 1.666_665_461_1e-1) * z * x + x;
        let c = ((z * 2.443_315_711_809_948e-5 - 1.388_731_625_493_765e-3) * z + 4.166_664_568_298_827e-2) * z * z - z * 0.5 + 1.0;
        // which quarter: k modulo 4
        let q = k - (k * 0.25).floor() * 4.0;
        let odd = (q - (q * 0.5).floor() * 2.0).gt(F::all(0.5));
        let (a, b) = (odd.pick(c, s), odd.pick(s, c));
        let sn = q.gt(F::all(1.5)).pick(-a, a);
        let cn = q.gt(F::all(0.5)).and(q.lt(F::all(2.5))).pick(-b, b);
        (sn, cn)
    }
    #[inline(always)]
    pub fn sin(self) -> F {
        self.sin_cos().0
    }
    #[inline(always)]
    pub fn cos(self) -> F {
        self.sin_cos().1
    }

    /// The angle of the point (`x`, `self`), in -pi ..= pi.
    #[inline(always)]
    pub fn atan2(self, x: F) -> F {
        let (ay, ax) = (self.abs(), x.abs());
        let swap = ay.gt(ax);
        let (top, under) = (swap.pick(ax, ay), swap.pick(ay, ax));
        let t = top / under.max(F::all(1e-30));
        // 0 ..= 1 in two halves, as Cephes does
        let big = t.gt(F::all(0.414_213_56));
        let u = big.pick((t - 1.0) / (t + 1.0), t);
        let z = u * u;
        let mut a = (((z * 8.053_744_78e-2 - 1.387_768_6e-1) * z + 1.997_771_1e-1) * z - 3.333_294_9e-1) * z * u + u;
        a = a + big.pick(F::all(std::f32::consts::FRAC_PI_4), F::all(0.0));
        a = swap.pick(F::all(std::f32::consts::FRAC_PI_2) - a, a);
        a = x.lt(F::all(0.0)).pick(F::all(std::f32::consts::PI) - a, a);
        self.lt(F::all(0.0)).pick(-a, a)
    }
}

/// A point per lane.
pub type P = [F; 3];

#[inline(always)]
pub fn dot(a: P, b: [f32; 3]) -> F {
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}
#[inline(always)]
pub fn dot2(a: P, b: P) -> F {
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}
#[inline(always)]
pub fn less(a: P, b: [f32; 3]) -> P {
    [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
}
#[inline(always)]
pub fn len(a: P) -> F {
    dot2(a, a).sqrt()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn angles_are_as_exact_as_the_standard_ones() {
        let mut x = -40.0_f32;
        while x < 40.0 {
            let a: [f32; 8] = std::array::from_fn(|i| x + i as f32 * 0.013);
            let (s, c) = F::of(a).sin_cos();
            for (i, a) in a.into_iter().enumerate() {
                assert!((s.get()[i] - a.sin()).abs() < 4e-7, "sin {a}");
                assert!((c.get()[i] - a.cos()).abs() < 4e-7, "cos {a}");
                let (py, px) = (a.sin() * 3.0, a.cos() * 3.0);
                let t = F::all(py).atan2(F::all(px)).get()[0];
                assert!((t - py.atan2(px)).abs() < 6e-7, "atan2 {py} {px}");
            }
            x += 0.104;
        }
        assert_eq!(F::all(0.0).atan2(F::all(0.0)).get()[0], 0.0);
    }

    #[test]
    fn masks_pick_lane_by_lane() {
        let a = F::of([1.0, -2.0, 3.0, f32::NAN, 5.0, 6.0, 7.0, 8.0]);
        let m = a.lt(F::all(4.0));
        assert_eq!(m.pick(F::all(1.0), F::all(0.0)).get(), [1.0, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0]);
        assert_eq!(a.max(F::all(0.0)).get()[3], 0.0);
        assert!(!m.every() && m.or(m.not()).every() && !M::no().or(M::no()).every());
    }
}
