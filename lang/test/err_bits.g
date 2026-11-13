-- expect: E008 signed:1 Type & on int: the bit operators take byte, u16, u32 and u64
-- expect: E008 float:1 Type << on float: the bit operators take byte, u16, u32 and u64
-- expect: E008 bools:1 Type | on bool: the bit operators take byte, u16, u32 and u64
-- expect: E008 count:1 Type expected u32, got byte
-- expect: E010 WIDE:1 Literal shift by 32, the width of u32 or more
-- expect: E008 V:1 Type expected u32, got u64
-- expect: E008 B:1 Type expected u32, got u64
-- What the bit operators refuse (lang.md 2, "Expressions and statements"):
-- a signed integer, a float and a bool, a count of another type than the
-- value's, a constant shifted by its width, and a constant whose count
-- is of another type, which says only that.
fn signed a int, b int -> int = a & b;
fn float a float -> float = a << 1;
fn bools a bool, b bool -> bool = a | b;
fn count a u32, b byte -> u32 = a >> b;
const WIDE u32 = 1 << 32;
const A u32 = 1;
const W u64 = 40;
const V u32 = A << W;
const B bool = A << W == 0;
