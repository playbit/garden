-- expect: E022 direct:2 Shrunk rows under c
-- expect: E022 loops:1 Shrunk rows under c
-- expect: E022 view:2 Shrunk rows under v
-- expect: E022 alias:3 Shrunk p under c
-- expect: E022 payload:1 Shrunk q under c
-- expect: E022 tried:3 Shrunk q under c
-- expect: E022 implicit:2 Shrunk rows under c
-- expect: E022 explicit:2 Shrunk rows under c
-- expect: E022 field:5 Shrunk x under c
-- expect: E022 passed:5 Shrunk x under c
-- expect: E022 element:6 Shrunk x under c
-- expect: E022 inner:5 Shrunk p.items under c
-- expect: E022 lent:3 Shrunk z.rows is read out of z
-- expect: E022 stored:5 Shrunk own under a reference into it held elsewhere
-- expect: E022 whole:6 Shrunk x under a reference into it held elsewhere
-- expect: E022 moved:7 Shrunk x under c
-- expect: E022 returned:5 Shrunk p.items under c
-- expect: E022 result:2 Shrunk rows under c
-- expect: E022 handed:2 Shrunk rows under c
-- expect: E022 walked:3 Shrunk r.items under a reference into it held elsewhere
-- expect: E022 shared:3 Shrunk x under c
-- expect: E022 lends:4 Shrunk p under c
-- expect: E022 inside:3 Shrunk r.items under c
-- expect: E022 found:2 Shrunk rows under c
-- expect: E022 wrapped:3 Shrunk z under c
-- expect: E022 caller:2 Shrunk rows under c
-- expect: E022 placed:5 Shrunk bags[] under c
-- expect: E022 part:3 Shrunk s[] under c
-- expect: E022 unseen:1 Shrunk pool in a block, which the function it is given to does not see
-- expect: E022 boxed:3 Shrunk s[] under c
-- expect: E022 lentview:6 Shrunk s[].items under c
-- expect: E022 branched:5 Shrunk z under c
-- expect: E022 matched:5 Shrunk z.items under c
-- expect: E022 paired:5 Shrunk s[] under c
-- expect: E022 viewed:5 Shrunk bags[] under c
-- expect: E022 coupled:5 Shrunk z.items under c
-- expect: E022 slot:6 Shrunk s[] under c
-- expect: E022 linked:4 Shrunk z.items is read out of h
-- expect: E022 inline:4 Shrunk n under c
-- expect: E022 inplace:2 Shrunk q.w under c
-- expect: E022 fixed:4 Shrunk xs under c
-- expect: E022 owned:3 Shrunk b under argument 1
-- expect: E022 lasting:3 Shrunk kept under v, by forget
-- expect: E022 withheld:1 Shrunk kept in a block, which the function it is given to does not see
-- expect: E022 bounded:4 Shrunk few under v
-- expect: E022 rebuilt:3 Shrunk store under v
-- expect: E022 recalled:3 Shrunk store under v, by renew
-- expect: E022 unmapped:2 Shrunk plain under v, by remap
-- expect: E022 remapped:3 Shrunk c under v
-- expect: E022 dropped:3 Shrunk c under v
-- expect: E022 packed:3 Shrunk c under v
-- expect: E027 reread:2 Moved c moved at reread:2
-- expect: E027 gone:6 Moved v moved at gone:5
-- expect: E027 gone:6 Moved w moved at gone:5
-- expect: E027 twice:2 Moved c moved at twice:2
-- expect: E022 resumed:5 Shrunk kept under v across a suspension point
-- expect: E022 refilled:3 Shrunk s.a under r
-- expect: E022 operand:2 Shrunk s.a under a reference into it held elsewhere
-- expect: E022 given_to:2 Shrunk p.rest under v
-- A trim under a live borrow (lang.md 2), through each way a function
-- can reach the buffer it was lent. The same shapes with the borrow
-- after the trim are accepted (build_trim_return.g). Each function
-- takes the same parameter, so entry.py can build a program of each.
type C = rec a int
type Pool = rec more buffer 4 C, items buffer C
type Bag = rec n int, items buffer 4 C
type Nest = rec k int, pool Pool
type Lent = rec rows ref buffer C
type Held = rec c ref C
global bag Bag
global pool Pool
fn direct rows ref buffer C = {
  let c = ref rows[0]
  trim rows
  c.a = 1
}
fn loops rows ref buffer C = {
  for i in 0..rows.len {
    let c = ref rows[i]
    if i == 1 then {
      trim rows
      return
    }
    c.a = 1
  }
}
fn view rows ref buffer C = {
  let v = rows[0..1]
  trim rows
  assert v.len == 1
}
fn alias rows ref buffer C = {
  let p = ref rows
  let c = ref rows[0]
  trim p
  c.a = 1
}
fn payload rows opt ref buffer C = {
  if let q = rows then {
    let c = ref q[0]
    trim q
    c.a = 1
  }
}
fn tried rows opt ref buffer C = {
  let q = try rows
  let c = ref q[0]
  trim q
  c.a = 1
}
fn empty rows opt ref buffer C = { if let q = rows then trim q }
fn implicit rows ref buffer C = {
  let c = ref rows[0]
  empty rows
  c.a = 1
}
fn explicit rows ref buffer C = {
  let c = ref rows[0]
  empty (Some rows)
  c.a = 1
}
fn field rows ref buffer C = {
  var h = Pool { }
  push h.items C { 1 }
  let x = ref h.items
  let c = ref h.items[0]
  trim x
  c.a = 1
}
fn passed rows ref buffer C = {
  var h = Pool { }
  push h.items C { rows.len }
  let c = ref h.items[0]
  let x = ref h.items
  empty x
  c.a = 1
}
fn element rows ref buffer C = {
  var bags = buffer Bag
  push bags Bag { n = rows.len }
  push bags[0].items C { 1 }
  let c = ref bags[0].items[0]
  let x = ref bags[0].items
  trim x
  c.a = 1
}
fn inner rows ref buffer C = {
  var n = Nest { }
  push n.pool.items C { rows.len }
  let c = ref n.pool.items[0]
  let p = ref n.pool
  trim p.items
  c.a = 1
}
fn lent rows ref buffer C = {
  let z = Lent { ref rows }
  let c = ref rows[0]
  trim z.rows
  c.a = 1
}
fn stored rows ref buffer C = {
  var h = Held { ref rows[0] }
  var own = buffer C
  push own C { 1 }
  h.c = if rows.len == 1 then ref rows[0] else ref own[0]
  trim own
  h.c.a = 1
}
fn whole rows ref buffer C = {
  var h = Held { ref rows[0] }
  var own = buffer C
  push own C { 1 }
  h = Held { ref own[0] }
  let x = ref own
  trim x
  h.c.a = 1
}
fn moved rows ref buffer C = {
  var h = Pool { }
  push h.more C { rows.len }
  push h.items C { 1 }
  var c = ref h.more[0]
  c = ref h.items[0]
  let x = ref h.items
  trim x
  c.a = 1
}
fn same h ref Pool -> ref Pool = h
fn returned rows ref buffer C = {
  var h = Pool { }
  push h.items C { rows.len }
  let p = same h
  let c = ref h.items[0]
  trim p.items
  c.a = 1
}
fn echo rows ref buffer C -> ref buffer C = rows
fn result rows ref buffer C = {
  let c = ref rows[0]
  trim (echo rows)
  c.a = 1
}
fn handed rows ref buffer C = {
  let c = ref rows[0]
  empty (echo rows)
  c.a = 1
}
fn walked rows ref buffer C = {
  var h = Bag { n = rows.len }
  let r = ref h
  for _ in r.items { trim r.items }
}
fn items p ref Bag -> ref buffer 4 C = ref p.items
fn shared rows ref buffer C = {
  let x = items bag
  let c = ref bag.items[rows.len]
  trim x
  c.a = 1
}
fn run p ref Pool, f (fn ref Pool) = f p
fn lends rows ref buffer C = {
  var p = Pool { }
  push p.items C { rows.len }
  let c = ref p.items[0]
  run p { r =>
    let x = ref r.items
    trim x
  }
  c.a = 1
}
fn inside rows ref buffer C = {
  var p = Pool { }
  push p.items C { rows.len }
  run p { r =>
    let c = ref r.items[0]
    trim r.items
    c.a = 1
  }
}
fn found rows ref buffer C, f (fn ref buffer C) = {
  let c = ref rows[0]
  f (echo rows)
  c.a = 1
}
fn finds rows ref buffer C = found rows { r => trim r }
fn wipe p opt ref buffer C = { if let r = p then trim r }
fn wrapped rows ref buffer C = {
  let c = ref rows[0]
  let z = Some rows
  wipe z
  c.a = 1
}
fn later rows ref buffer C = {
  let z = Some rows
  wipe z
}
fn caller rows ref buffer C = {
  let c = ref rows[0]
  later rows
  c.a = 1
}
fn drain p ref Bag = trim p.items
fn placed rows ref buffer C = {
  var bags = buffer Bag
  push bags Bag { n = rows.len }
  push bags[0].items C { 1 }
  let c = ref bags[0].items[0]
  drain bags[0]
  c.a = 1
}
fn part bags ref buffer Bag = {
  let s = bags[0..1]
  let c = ref bags[0].items[0]
  drain s[0]
  c.a = 1
}
fn sliced rows ref buffer C = {
  var bags = buffer Bag
  push bags Bag { n = rows.len }
  part bags
}
fn clear p ref buffer C = trim p
fn once n int, f (fn int) = f n
fn unseen rows ref buffer C = once rows.len { _ => clear pool.items }
type Box = rec n int, bags buffer Bag
fn boxed b ref Box = {
  let c = ref b.bags[0].items[0]
  let s = b.bags[0..1]
  drain s[0]
  c.a = 1
}
fn boxes rows ref buffer C = {
  var b = Box { n = rows.len }
  boxed b
}
fn slice bags view Bag -> view Bag = bags
fn lentview rows ref buffer C = {
  var bags = buffer Bag
  push bags Bag { n = rows.len }
  push bags[0].items C { 1 }
  let c = ref bags[0].items[0]
  let s = slice bags[0..1]
  trim s[0].items
  c.a = 1
}
fn flush p ref Pool = trim p.items
fn branched rows ref buffer C = {
  var h = Nest { k = rows.len }
  push h.pool.items C { 1 }
  let c = ref h.pool.items[0]
  let z = if h.k == 1 then ref h.pool else ref h.pool
  flush z
  c.a = 1
}
fn matched rows ref buffer C = {
  var h = Pool { }
  push h.more C { rows.len }
  let c = ref h.more[0]
  let z = match rows.len {
    1 => ref h
    _ => ref h
  }
  trim z.items
  c.a = 1
}
type Twin = rec n int, two arr 2 Bag
fn paired rows ref buffer C = {
  var w = Twin { n = rows.len }
  push w.two[0].items C { 1 }
  let c = ref w.two[0].items[0]
  let s = slice w.two[0..1]
  drain s[0]
  c.a = 1
}
fn cut v view Bag = {
  let s = v[0..1]
  trim s[0].items
}
fn viewed rows ref buffer C = {
  var bags = buffer Bag
  push bags Bag { n = rows.len }
  push bags[0].items C { 1 }
  let c = ref bags[0].items[0]
  cut bags[0..1]
  c.a = 1
}
fn coupled rows ref buffer C = {
  var h = Pool { }
  push h.more C { rows.len }
  let c = ref h.more[0]
  let z, n = {
    let q = ref h
    q, 1
  }
  trim z.items
  c.a = n
}
fn slot rows ref buffer C = {
  var bufs = buffer 2 buffer 4 C
  push bufs (buffer 4 C)
  push bufs[0] C { rows.len }
  let c = ref bufs[0][0]
  let s = bufs[0..1]
  trim s[0]
  c.a = 1
}
type Link = rec next opt ref Link, k int, items buffer 4 C
fn wash p ref buffer 4 C = trim p
fn linked rows ref buffer C = {
  var h = Link { next = None, k = rows.len }
  let z = if h.k == 1 then Some (ref h) else h.next
  assert z
  wash z.items
}
type Part = rec j int, x int, items buffer 4 C
type Parts = rec k int, w Part, v Part
fn rinse p ref Part = trim p.items
fn inline rows ref buffer C = {
  var n = Parts { k = rows.len }
  push n.w.items C { 1 }
  let c = ref n.w.items[0]
  rinse (if n.k == 1 then ref n.w else ref n.w)
  c.a = 1
}
type Late = rec
  k int,
  z int,
  y int,
  w Part,
  v Part
fn inplace q ref Late = {
  let c = ref q.w.items[0]
  rinse (ref q).w
  c.a = 1
}
fn places rows ref buffer C = {
  var n = Late { k = rows.len }
  push n.w.items C { 1 }
  inplace n
}
fn hose v ref arr 2 Bag = trim v[1].items
fn fixed rows ref buffer C = {
  var xs = arr 2 Bag
  push xs[1].items C { rows.len }
  let c = ref xs[1].items[0]
  hose xs
  c.a = 1
}
type Seen = rec v view C, k int
fn seen b ref buffer 4 C -> Seen = Seen { b[0..1], 1 }
fn read s Seen, b ref buffer 4 C = {
  trim b
  assert s.v[0].a == 1
}
fn owned rows ref buffer C = {
  var b = buffer 4 C
  push b C { rows.len }
  read (seen b) b
}
persist kept buffer C
fn forget = clear kept
fn lasting rows ref buffer C = {
  push kept rows[0]
  let v = kept[0..1]
  forget ()
  assert v[0].a == 1
}
fn withheld rows ref buffer C = once rows.len { _ => forget () }
global few buffer 4 C
fn bounded rows ref buffer C = {
  push few rows[0]
  let v = few[0..1]
  let w = few[0..1]
  once rows.len { _ => trim few }
  assert v.len == w.len
}
type Store = rec n int, rows buffer C
persist store Store
fn renew = { store = Store { n = 1 } }
fn rebuilt rows ref buffer C = {
  push store.rows rows[0]
  let v = store.rows[0..1]
  store = Store { }
  assert v.len == 1
}
fn recalled rows ref buffer C = {
  push store.rows rows[0]
  let v = store.rows[0..1]
  renew ()
  assert v.len == 1
}
global plain cap Memory = try memcreate 4096
fn remap = { plain = try memcreate 4096 }
fn unmapped rows ref buffer C = {
  let v = try map plain
  remap ()
  assert v.len > rows.len
}
fn fresh c ref cap Memory = { c = try memcreate 4096 }
fn remapped rows ref buffer C = {
  var c = try memcreate 4096
  let v = try map c
  fresh (ref c)
  assert v.len > rows.len
}
fn dropped rows ref buffer C = {
  let c = try memcreate 4096
  let v = try map c
  drop c
  assert v.len > rows.len
}
type Keep = rec n int, m cap Memory
fn packed rows ref buffer C = {
  let c = try memcreate 4096
  let v = try map c
  let k = Keep { n = 1, m = c }
  assert v.len + k.n > rows.len
}
fn reread rows ref buffer C = {
  let c = try memcreate 4096
  let k = Keep { m = c, n = (try map c).len }
  assert k.n > rows.len
}
type Pair = rec a cap Memory, xs view byte in a, b cap Memory, ys view byte in b
fn gone rows ref buffer C = {
  let a = try memcreate 4096
  let v = try map a
  let b = try memcreate 4096
  let w = try map b
  let k = Pair { a = a, xs = v, b = b, ys = w }
  assert k.xs.len + v.len + w.len > rows.len
}
fn twice rows ref buffer C = {
  let c = try memcreate 4096
  let k = Pair { a = c, xs = try map c, b = c, ys = try map c }
  assert k.xs.len > rows.len
}
fn step = { }
fn resumed rows ref buffer C = {
  push kept rows[0]
  let v = kept[0..1]
  let w = kept[0..1]
  let t = spawn coro step ()
  let _ = await t
  assert v.len == w.len
}
type Slot = rec tx opt wchan int, n int
type Slots = rec a Slot, b Slot
fn refill s ref Slot, n int -> int = {
  s = Slot { None, n }
  n
}
fn refilled rows ref buffer C = {
  var s = Slots { Slot { None, 1 }, Slot { None, 2 } }
  let r = ref s.a
  let n = refill (ref s.a) 3
  assert r.n + n > rows.len
}
fn operand rows ref buffer C = {
  var s = Slots { Slot { None, 1 }, Slot { None, 2 } }
  let r, n = { ref s.a, refill (ref s.a) 3 }
  assert r.n + n > rows.len
}
fn spared rows ref buffer C = {
  var s = Slots { Slot { None, 1 }, Slot { None, 2 } }
  let r = ref s.a
  let n = refill (ref s.b) 3
  assert r.n + n > rows.len
}
type Rest = rec n int, items buffer int
type Load = rec n int, rest Rest
fn given_to p ref Load, f (fn ref Rest) = {
  let v = p.rest.items[0..1]
  f (ref p.rest)
  assert v.len == 1
}
fn given rows ref buffer C = {
  var p = Load { 1, Rest { 2, buffer int } }
  push p.rest.items rows.len
  given_to (ref p) { r => trim r.items }
}
