-- expect: E008 f:1 Type atomicload takes an integer type, got float
-- expect: E008 g:1 Type atomicadd takes an integer, got float
-- expect: E008 h:1 Type atomicstore takes an integer, got Pair
-- expect: E009 k:1 Arity atomicload takes a type, the bytes and an offset
-- expect: E008 r:1 Type atomicswap takes an integer, got ref u32
-- The checker's refusals of the atomics (lang.md 2, "Atomics"): each reads
-- and writes an integer, which the processor moves whole; a float or a
-- record is stored and loaded; a reference to an integer is not one.
type Pair = rec a u32, b u32
fn f b view byte = { let x = atomicload float b 0; }
fn g b view byte = { let _ = atomicadd b 0 1.5; }
fn h b view byte = { atomicstore b 0 (Pair { 1, 2 }); }
fn k b view byte = { let x = atomicload u32 b; }
fn r b view byte, x ref u32 = { let _ = atomicswap b 0 x; }
