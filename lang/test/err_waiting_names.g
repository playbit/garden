-- expect: E010 g:0 Literal nope is not a count from 1 to 4294967295: a literal or a constant
-- expect: E009 h:0 Arity Box takes 1 type argument, got 0
-- expect: E008 LETTER:1 Type expected int, got str
-- expect: E007 added:1 Unresolved nope (pending)
-- expect: E008 headed:1 Type the head of a call is a name
-- expect: E008 headed:2 Type the head of a call is a name
-- expect: E008 main:2 Type spawn coro starts a function of the program
-- Names that a refused call or type would not read are left out only where
-- that refusal is made. The arguments of a dotted call that is right are read.
global g arr nope int
global h Box
type Box T = rec v T
const LETTER int = "a"
fn added b ref buffer byte = {
  let x = std.atomic.add b (nope 1) (u32 2)
  print x
}
fn listed = {
  print h
  h.v = 1
}
fn headed p Pair = {
  p.a nope
  p.a {
    let q = 1
    let q = 2
    print q
  }
}
type Pair = rec a int
fn main = {
  listed ()
  spawn coro nope 1
}
