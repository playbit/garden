-- expect: E005 Pair:0 UnknownType "T" is not a type
-- expect: E008 Bits:0 Type packed needs an enum, got int
-- expect: E005 g:0 UnknownType "T" is not a type
-- expect: E005 result:0 UnknownType "None" is not a type
-- expect: E010 counted:0 Literal nope is not a count from 1 to 4294967295: a literal or a constant
-- expect: E008 started:1 Type spawn coro starts a function of the program
-- expect: E008 started:2 Type spawn cell starts a function of the program; a prog is started by spawn prog
-- expect: E008 head:1 Type the head of a call is a name
-- expect: E008 head:4 Type the head of a call is a name
-- expect: E008 emptied:1 Type trim needs a buffer, got str
-- expect: E008 emptied:3 Type push needs a buffer, got arr 3 int
-- expect: E007 assigned:1 Unresolved T (pending)
-- A name or type that nothing declares is reported where it is written, once,
-- by what the place needs. What follows from it is left out.
type Pair = rec a int, b T
type Bits = rec n packed int
global g T
global h Pair
global k Bits
fn result -> None = 1
fn counted x arr nope int = { }
fn read = {
  print g
  print h.a
}
fn started = {
  let _ = spawn coro nope nope2
  let _ = spawn cell nope "x" nope2
}
fn head = {
  let _ = nope.a nope2
  let p = Pair { 1, 2 }
  print p.a
  let _ = p.a nope2
}
fn emptied = {
  trim "abc"
  var xs = arr 3 int
  push xs 1
}
fn assigned = { T = 1 }
fn main = {
  let _ = result ()
  counted 1
  read ()
  started ()
  head ()
  emptied ()
  assigned ()
}
