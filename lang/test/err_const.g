-- expect: E006 Item:0 Duplicate Item is defined twice
-- expect: E008 BAD:1 Type a constant is a scalar, a str or a rec, not opt int
-- expect: E010 OVER:1 Literal overflow in i8
-- expect: E010 ZERO:1 Literal division by zero
-- expect: E017 A:1 Recursion A -> B -> A
-- expect: E010 CALL:1 Literal a constant is literals, constants and operators
-- expect: E010 GLOB:1 Literal count is not a constant
-- expect: E017 LOOP:1 Recursion LOOP -> next -> LOOP
-- expect: E010 LOOP:1 Literal next is not a constant
-- expect: E010 STR:1 Literal a string constant is a string literal
-- expect: E005 f:0 UnknownType "N" is not a type
-- expect: E019 g:1 Place not a place
-- expect: E010 h:1 Literal NEG is not a count from 1 to 4294967295: a literal or a constant
-- expect: E008 MIXED:1 Type expected byte, got u64
-- expect: E008 BOTH:1 Type expected i8, got int
-- expect: E010 BOTH:1 Literal overflow in i8
-- What a constant may not be (lang.md 2 and 5): named like a type, of an
-- opt type, an overflow or a division by zero in its value, a cycle through
-- another constant, a call, a global or a function's result in its value, a
-- constant in a type position, a constant assigned to, a negative count,
-- and operands of two types, which is that error alone, the fold of the
-- two in either type being no value: but for an overflow in an operand,
-- which is one.
type Item = rec id int, w float
const BAD opt int = None
const OVER i8 = 100 + 100
const ZERO int = 1 / (2 - 2)
const A int = B
const B int = A + 1
const CALL int = monotime ()
global count int = 3
const GLOB int = count
const LOOP int = next
global next int = LOOP
fn mk -> str = "x"
const STR str = mk ()
const N int = 3
fn f x N -> int = 1
fn g = { N = 4; }
const NEG int = -1
fn h -> int = { let xs = arr NEG int; 0; }
const Item u32 = 1
const SMALL byte = 1
const BIG64 u64 = 300
const MIXED byte = SMALL + BIG64
const BOTH i8 = (100 + 100) + COUNTED
const COUNTED int = 1
