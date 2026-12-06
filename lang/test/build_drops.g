-- expect: ok
-- run: drops: 0
-- Every place a value holding a handle drops (lang.md 4, "Handles are
-- single-owner"): the elements of a buffer given a new value or trimmed, an
-- opt and a rec assigned over, a field assigned over, a value a buffered
-- channel still holds when its last rchan drops, the result of a task
-- dropped before it ran, the bindings a choice used in place lends, which
-- keep their values, and the bindings at main's exit. Every clone of
-- tx is in one of those, so after drop tx the recv finds no sender left
-- and prints 0; a leaked clone would leave main asleep on the recv and
-- the cell would end with the deadlock report instead.
type Holder = rec id int, h wchan int
type Box = rec items buffer Holder
type Lent = rec h wchan int, m cap Memory
fn sink h wchan int -> Holder = Holder { 7, h }
fn lends c bool, tx wchan int = {
  let a = Lent { clone tx, try memcreate 4096 }
  let b = Lent { clone tx, try memcreate 4096 }
  let v = try map (if c then a else b).m
  store v 0 (u32 1)
}
fn main = {
  let tx, rx = channel int
  var b = Box { buffer Holder }
  push b.items Holder { 1, clone tx }
  push b.items Holder { 2, clone tx }
  var hs = buffer Holder
  push hs Holder { 3, clone tx }
  b.items = buffer Holder
  hs = buffer Holder
  var o = Some (clone tx)
  o = None
  if o then panic "overwrite kept a handle"
  var r = Holder { 4, clone tx }
  r = Holder { 5, clone tx }
  r.h = clone tx
  push hs Holder { 8, clone tx }
  trim hs
  let otx, orx = channel Holder 2
  try send otx Holder { 6, clone tx }
  drop orx
  let t = spawn coro sink (clone tx)
  drop t
  lends true (clone tx)
  drop r
  drop tx
  print "drops: " (if recv rx then 1 else 0) "\n"
  exit 0
}
