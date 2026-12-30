-- expect: ok
-- build: E030 a:1 Persistent x has an unused or repeated binding aa
-- build: E030 b:1 Persistent y writes bb
-- What the spawned cell of a child reads is no store of the child's (a),
-- and opening an object writes its store, which only its own cell may (b).
type Slot = rec o obj int
type Log = rec s arr 2 Slot
persist p int in aa
persist log Log in bb
fn grand n int = print n p
fn child n int = {
  let g = try spawn cell grand "g" n in aa
  drop g
}
fn opens n int = {
  let o = try openobj log.s[0].o
  print n (objref o)
  drop o
}
fn a = {
  let d = try spawn cell child "x" 1 in aa
  drop d
}
fn b = {
  let d = try spawn cell opens "y" 1 in bb
  drop d
}
fn main = {
  a ()
  b ()
}
