-- expect: ok
-- run: trim ok
-- A trim ends no borrow that starts after it. Only a reference
-- that is live at the trim itself conflicts (err_trim_live.g).
type C = rec a int
type Pool = rec more buffer 4 C, items buffer C
type Bag = rec n int, items buffer 4 C
type Two = rec more buffer 4 C, items buffer 4 C
type Outer = rec n int, pool Two
type Rows = rec n int, bags buffer 4 Bag
global shared buffer C
fn some rows ref buffer C = {
  if rows.len == 9 then {
    trim rows
    return
  }
  for i in 0..rows.len {
    let c = ref rows[i]
    c.a = c.a + 1
  }
}
fn alias rows ref buffer C = {
  let p = ref rows
  if p.len == 1 then {
    trim p
    return
  }
  let c = ref rows[0]
  c.a = 7
}
fn again rows ref buffer C = {
  for i in 0..3 {
    trim rows
    push rows C { i }
    let c = ref rows[0]
    c.a = c.a + 1
  }
}
fn maybe p opt ref buffer C = {
  if let q = p then {
    if q.len == 9 then {
      trim q
      return
    }
    let c = ref q[0]
    c.a = 8
  }
}
-- Trimming one field leaves a reference into another alone.
fn part h ref Pool = {
  let x = ref h.items
  let c = ref h.more[0]
  trim x
  c.a = 9
}
fn clear rows ref buffer C = trim rows
fn passed h ref Pool = {
  let v = h.more[0..1]
  let x = ref h.items
  clear x
  assert v.len == 1
}
fn row bags ref buffer Bag = {
  let x = ref bags[0].items
  if x.len == 2 then {
    trim x
    return
  }
  let c = ref x[0]
  c.a = 10
}
fn fresh rows ref buffer C = {
  if rows.len == 9 then {
    rows = buffer C
    return
  }
  let c = ref rows[0]
  c.a = 11
}
-- An option around the record keeps its fields apart too.
fn option p opt ref Pool = {
  let h = try p
  let c = ref h.more[0]
  trim h.items
  c.a = 12
}
-- A returned reference has the root of the argument it came from.
fn find bags ref buffer Bag, i int -> ref Bag = ref bags[i]
fn count bags view Bag -> int = bags.len
fn found bags ref buffer Bag = {
  assert count bags[0..1] == 1
  let r = find bags 0
  trim r.items
}
fn lent h ref Pool = {
  let r = ref h
  let c = ref r.more[0]
  clear r.items
  c.a = 13
}
fn ends rows ref buffer C = {
  let x = {
    let y = ref rows
    y
  }
  push x C { 15 }
  assert rows.len == 2
  trim x
}
fn walks = {
  var h = Bag { n = 0 }
  push h.items C { 1 }
  push h.items C { 2 }
  for _ in h.items {
    trim h.items
    h.n = h.n + 1
  }
  assert h.n == 1 && h.items.len == 0
}
fn nested h ref Outer = trim h.pool.items
fn parts = {
  var o = Outer { n = 1 }
  push o.pool.items C { 1 }
  let n = ref o.n
  nested o
  n = 2
  assert o.n == 2 && o.pool.items.len == 0
  var h = Two { }
  push h.more C { 1 }
  push h.items C { 1 }
  match Some (ref h.more[0]) {
    Some c => {
      trim h.items
      c.a = 2
    }
    None => { }
  }
  assert h.more[0].a == 2 && h.items.len == 0
}
fn run p ref Pool, f (fn ref Pool) = f p
fn four p ref buffer 4 C, f (fn ref buffer 4 C) = f p
fn lends = {
  var p = Pool { }
  var o = Two { }
  push p.more C { 1 }
  push p.items C { 1 }
  push o.items C { 1 }
  let c = ref o.items[0]
  run p { r =>
    let q = ref r
    let m = ref q.more[0]
    trim q.items
    m.a = 2
  }
  c.a = 3
  assert p.more[0].a == 2 && p.items.len == 0
  run p { r =>
    let x = ref r.more
    trim x
  }
  assert p.more.len == 0
}
fn chosen = {
  var o = Two { }
  push o.items C { 1 }
  let b = ref o.items
  four o.items { r => trim r }
  assert b.len == 0
}
fn picked o ref Rows = {
  push o.bags Bag { n = 1 }
  push o.bags[0].items C { 1 }
  match Some (ref o.bags[0]) {
    Some q => {
      let n = ref o.n
      trim q.items
      n = 4
    }
    None => { }
  }
  assert o.n == 4 && o.bags[0].items.len == 0
}
-- An option of a reference to one buffer, beside a borrow of another.
fn apart b ref buffer C = {
  let z = Some (ref shared)
  let c = ref b[0]
  maybe z
  c.a = c.a + 1
}
-- A buffer that a call returned beside another result.
fn made n int -> int, buffer C = {
  var b = buffer C
  for i in 0..n { push b C { i } }
  n, b
}
fn returned n int = {
  let status, y = made n
  var x = y
  for i in 0..x.len {
    let c = ref x[i]
    c.a = c.a + status
  }
  assert x[1].a == 3
  trim x
  assert x.len == 0 && y.len == 2
}
-- One field through a reference that a branch or a block gave.
fn branches h ref Two, k int = {
  let c = ref h.more[0]
  let z = if k == 1 then Some (ref h) else None
  assert z
  wipe z.items
  c.a = c.a + 1
}
fn block h ref Two = {
  let c = ref h.more[0]
  let y = {
    let q = ref h
    q
  }
  trim y.items
  c.a = c.a + 1
}
-- The first branch says which record the reference is all of.
fn mixed h ref Two, k int = {
  let c = ref h.more[0]
  let z = if k == 1 then ref h else match k {
    2 => ref h
    _ => ref h
  }
  strip z
  trim z.items
  c.a = c.a + 1
}
fn strip p ref Two = trim p.items
fn wipe rows ref buffer 4 C = trim rows
-- One field through a reference that no name holds.
type Part = rec j int, x int, items buffer 4 C
type Parts = rec k int, w Part, v Part
fn rinse p ref Part = trim p.items
fn unnamed n ref Parts = {
  let c = ref n.v.items[0]
  rinse (if n.k == 1 then ref n.w else ref n.w)
  push n.w.items C { 1 }
  rinse (ref n).w
  push n.w.items C { 1 }
  trim (if n.k == 1 then ref n else ref n).w.items
  c.a = c.a + 1
}
-- One field through a view that a branch gave.
type Shelf = rec k int, left buffer 2 Bag, right buffer 2 Bag
fn dust v view Bag = trim v[0].items
fn viewed h ref Shelf = {
  let k = h.k
  let c = ref h.right[0].items[0]
  dust (if k == 1 then h.left[0..1] else h.left[0..1])
  c.a = c.a + 1
}
-- A loop over one of two records, beside a trim of a third.
fn loops k int = {
  var a = Two { }
  var b = Two { }
  var o = Two { }
  push a.items C { 1 }
  push b.items C { 2 }
  push o.items C { 3 }
  for c in (if k == 1 then ref a else ref b).items {
    trim o.items
    assert c.a == k
  }
  assert o.items.len == 0
  push o.items C { 3 }
  either a b o k
  again_either a b k
  if k == 1 then beside (seen a.items) b.items
}
fn either a ref Two, b ref Two, o ref Two, k int = {
  for c in (if k == 1 then ref a else ref b).items {
    trim o.items
    assert c.a == k
  }
  assert o.items.len == 0
}
-- An arm that names a choice of parameters holds no local.
fn again_either a ref Two, b ref Two, k int = {
  var o = Two { }
  push o.items C { 3 }
  let z = if k == 1 then a else b
  for c in (if k == 1 then z else b).items {
    trim o.items
    assert c.a == k
  }
  assert o.items.len == 0
}
-- A record passed by value lends its own buffer only.
type Seen = rec v view C, k int
fn seen b ref buffer 4 C -> Seen = Seen { b[0..1], 1 }
fn beside s Seen, b ref buffer 4 C = {
  trim b
  assert s.v[0].a == s.k
}
-- The option's own name is no other borrow.
fn inner v opt view buffer 4 C = {
  if let s = v then {
    trim s[0]
    push s[0] C { 20 }
  }
  assert v
  let s = v[0..1]
  trim s[0]
}
fn main = {
  var b = buffer C
  push b C { a = 1 }
  some b
  assert b[0].a == 2
  again b
  assert b.len == 1 && b[0].a == 3
  alias b
  assert b.len == 0
  push b C { 1 }
  push b C { 2 }
  alias b
  assert b.len == 2 && b[0].a == 7
  for _ in 0..8 { push b C { 0 } }
  trim b
  for _ in 0..9 { push b C { 0 } }
  some b
  assert b.len == 0
  push shared C { 1 }
  some shared
  assert shared[0].a == 2
  maybe shared
  assert shared[0].a == 8
  fresh shared
  assert shared[0].a == 11
  var h = Pool { }
  push h.more C { 1 }
  push h.items C { 2 }
  part h
  assert h.more[0].a == 9 && h.items.len == 0
  push h.items C { 3 }
  passed h
  assert h.items.len == 0
  var bags = buffer Bag
  push bags Bag { n = 1 }
  push bags[0].items C { 1 }
  row bags
  assert bags[0].items[0].a == 10
  push bags[0].items C { 2 }
  row bags
  assert bags[0].items.len == 0
  push h.items C { 4 }
  option h
  assert h.items.len == 0 && h.more[0].a == 12
  push bags[0].items C { 5 }
  found bags
  assert bags[0].items.len == 0
  push h.items C { 6 }
  lent h
  assert h.items.len == 0 && h.more[0].a == 13
  push b C { 14 }
  ends b
  assert b.len == 0
  walks ()
  parts ()
  lends ()
  chosen ()
  var o = Rows { n = 1 }
  picked o
  shared = buffer C
  push shared C { 1 }
  push b C { 14 }
  apart b
  returned 2
  var two = Two { }
  push two.more C { 15 }
  push two.items C { 1 }
  branches two 1
  assert two.items.len == 0
  push two.items C { 1 }
  block two
  assert two.items.len == 0 && two.more[0].a == 17
  push two.items C { 1 }
  mixed two 1
  push two.items C { 1 }
  mixed two 2
  assert two.items.len == 0 && two.more[0].a == 19
  var bufs = buffer 2 buffer 4 C
  push bufs (buffer 4 C)
  push bufs[0] C { 19 }
  inner bufs[0..1]
  assert bufs[0].len == 0
  var n = Parts { k = 1 }
  push n.w.items C { 1 }
  push n.v.items C { 20 }
  unnamed n
  assert n.w.items.len == 0 && n.v.items[0].a == 21
  var shelf = Shelf { k = 1 }
  push shelf.left Bag { n = 1 }
  push shelf.right Bag { n = 2 }
  push shelf.left[0].items C { 1 }
  push shelf.right[0].items C { 21 }
  viewed shelf
  assert shelf.left[0].items.len == 0 && shelf.right[0].items[0].a == 22
  loops 1
  loops 2
  assert b[0].a == 15 && shared.len == 1
  print "trim ok\n"
  exit 0
}
