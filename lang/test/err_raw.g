-- expect: E008 sum:1 Type expected int, got str
-- expect: E008 result:1 Type expected str, got int
-- expect: E007 operand:1 Unresolved v (pending)
-- expect: E007 head:1 Unresolved T (pending)
-- expect: E008 address:1 Type expected int, got str
-- expect: E005 missing:1 UnknownType "Ring" is not a type
-- expect: E005 letter:1 UnknownType "T" is not a type
-- expect: E008 known:3 Type expected int, got str
-- expect: E005 poke:1 UnknownType "Ring" is not a type
-- expect: E010 counted:2 Literal nope is not a count from 1 to 4294967295: a literal or a constant
-- expect: E038 counted:1 Unused c
-- expect: E007 capital:1 Unresolved X (pending)
-- expect: E007 made:1 Unresolved X (pending)
-- expect: E007 case:1 Unresolved X (pending)
-- What raw code reads, writes and starts from is checked like any other,
-- also where nothing reaches it. Only a build refuses it for being raw.
type Regs = rec status u32, data u32

fn see x T = { let _ = x }

raw fn barrier = asm "dsb ishst"

raw fn two a int, b int -> int = {
  asm "add {a}, {a}, {b}" a b
  a
}

raw fn status -> u32 = {
  let r = at 0x09000000 Regs
  r.data = 1
  r.status
}

raw fn sum -> int = 1 + "a"
raw fn result x int -> str = x
raw fn operand = asm "msr x, {v}" v
raw fn head = T "dsb ishst"
fn address = see (at "a" int)
fn missing -> int = {
  let r = at 4096 Ring
  r.head
}
fn letter = see (at 4096 T)
fn peek a int, x T = see (at a T)
fn known = {
  peek 4096 1
  poke 4096 1
  let _ = two 1 "b"
}
fn poke a int, x T = see (at a Ring)
fn counted = {
  let c = 1
  let b = at 4096 (arr nope int)
  let d = b
}
fn capital = see (X 1)
fn made = see (X { 1 })
fn case x int -> int = match x { X => 1; _ => 2 }
fn main = { }
