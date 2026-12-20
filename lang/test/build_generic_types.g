-- expect: ok
-- run: 1 one 2.5 3
-- run: one 1
-- run: 2 -1 -2
-- run: 7 4.5
-- run: 9 10 2
-- run: 5 6 none
-- run: 12 0 40 41
-- run: 3 8
-- run: 11 6 -1 3 4
-- Generic types (lang.md 2, "Definitions"): a rec or an enum with
-- parameters, a letter each, and its name before as many types, one word
-- or a type in parentheses each. An instance is a type of its own, with
-- its fields' types filled: a construction's values and what the place
-- wants say which, a generic function takes an instance by its pattern,
-- and it is a message, an element, a global and a persistent root as a
-- written rec is. A parameter no field has tells two instances apart all
-- the same, an enum's tags are its instance's, and a constant of an
-- instance is folded as a written rec's is. A field may go through a
-- named type that names an instance of its own type.
type Pair A B = rec a A, b B
type Box T = rec v T
type Result T E = enum Ok value T | Err error E | Empty
type Node T = rec value T, next opt link Node T
type Step T = rec pos T, back Back
type Back = opt link Step int
type Entry K V = rec key K, value V, used bool
type Tagged T = enum#u32 Val#1 v T | Nil#2
type PackedTag = rec item packed Tagged int
type Handle K = rec id u32
type Card T = rec name buffer 8 byte, n T
type Status = enum Fine | Broken
type Px = int
const px Px = 1
const CARD Card int = Card { "abc", 7 }
global origin Pair int int = Pair { 3, 8 }
persist seen Box int
fn first p ref Pair A B -> A = p.a
fn swap p Pair A B -> Pair B A = Pair { p.b, p.a }
fn unbox b Box T -> T = b.v
fn half x int -> Result int Status = if x % 2 == 0 then Ok { x / 2 } else Err { Broken }
fn none -> Result int Status = Empty
fn show r Result int Status -> int = match r {
  Ok v => v
  Err e => match e { Fine => 0; Broken => -1 }
  Empty => -2
}
fn lookup es view Entry K V, key K -> opt V = {
  for e in es { if e.used && e.key == key then return Some e.value }
  None
}
fn wide b Box Px -> int = int b.v + 1
fn fill n int -> buffer (Box int) = {
  var out = buffer (Box int)
  for i in 0..n { push out Box { i + 9 } }
  out
}
fn wrap x T -> buffer (Box T) = {
  var out = buffer (Box T)
  push out Box { x }
  out
}
fn tag t Tagged int -> int = match t { Val v => v; Nil => -1 }
fn value_or t packed Tagged T, fallback T -> T = match t { Val v => v; Nil => fallback }
fn id h Handle Status -> u32 = h.id
fn main = {
  let packed_value = PackedTag { Val { 17 } }
  assert (value_or packed_value.item 0) == 17
  var p = Pair { 1, "one" }
  let b = Box { 2.5 }
  let c = Box { Box { 3 } }
  print (first p) " " p.b " " b.v " " (unbox c).v "\n"
  let q = swap p
  print q.a " " q.b "\n"
  print (show (half 4)) " " (show (half 3)) " " (show (none ())) "\n"
  let tx, rx = channel (Pair int (Box float)) 4
  assert send tx Pair { 7, Box { 4.5 } }
  if let m = recv rx then print m.a " " m.b.v "\n"
  let boxes = fill 2
  print boxes[0].v " " boxes[1].v " " boxes.len "\n"
  var es = buffer 4 (Entry int int)
  push es Entry { 1, 5, true }
  push es Entry { 2, 6, true }
  let hit = lookup es 1
  let far = lookup es 2
  let miss = lookup es 3
  if let h = hit then print h " "
  if let f = far then print f " "
  if miss then print "some\n" else print "none\n"
  let n = Node { 12, None }
  let bytes = encode Box { 40 }
  if let d = decode (Box int) bytes then print n.value " " seen.v " " d.v " " (wide Box { 40px }) "\n"
  print origin.a " " origin.b "\n"
  let w = wrap 11
  let st = Step { 4, None }
  print w[0].v " " (tag Val { 6 }) " " (tag Nil) " " (id Handle { 3 }) " " st.pos "\n"
  exit 0
}
