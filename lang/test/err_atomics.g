-- expect: E008 f:1 Type std.atomic.load takes an integer type, got float
-- expect: E008 g:1 Type std.atomic.add takes an integer, got float
-- expect: E008 h:1 Type std.atomic.store takes an integer, got Pair
-- expect: E009 k:1 Arity std.atomic.load takes a type, the bytes and an offset
-- expect: E008 r:1 Type std.atomic.swap takes an integer, got ref u32
-- The checker's refusals of the atomics (lang.md 2, "Atomics"): each reads
-- and writes an integer, which the processor moves whole; a float or a
-- record is stored and loaded; a reference to an integer is not one.
type Pair = rec a u32, b u32
fn f b view byte = { let x = std.atomic.load float b 0; }
fn g b view byte = { let _ = std.atomic.add b 0 1.5; }
fn h b view byte = { std.atomic.store b 0 (Pair { 1, 2 }); }
fn k b view byte = { let x = std.atomic.load u32 b; }
fn r b view byte, x ref u32 = { let _ = std.atomic.swap b 0 x; }
