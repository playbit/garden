-- expect: ok
-- run: operands: 6 6 6 true
-- run: index: 2 2 3
-- run: assign: 2 5 2 5
-- run: push: 1 7 1 8 1 2 1 9
-- run: for: 1 1 1
-- run: bytes: 1027 1027 6 5 2 4
-- run: gift sendraw: 4 true
-- run: main:79 index out of bounds
-- run: (a fault record)
-- The order of evaluation (lang.md 2): an operand's value is read before
-- the operand after it runs, an index runs before what it indexes, an
-- assignment's right side before its place, a push's value before its
-- slot, a for over a buffer checks each element against the length
-- the body left, and a load's, a store's and a sendraw's bytes run after
-- their offset, value or gift. Each case is written so that the order of
-- main before it prints another line: an element read after a call that
-- trims its buffer and pushes another, a slice or an element taken
-- before a call that grows the buffer to hold it, a slot taken before
-- the value trims the buffer or pushes onto it, a loop that reads past a
-- trim, bytes taken before the offset, the value or the gift grows them
-- to fit. A global and a local each, the local through a ref parameter,
-- a block or a nested index; then a write into an element the right side
-- trimmed away. The sendraw goes out on the boot channel: run it beside
-- _build/tests/wait.bin, the channel's other end.
type Item = rec id int, w int
type Pair = rec a arr 2 int
global gxs buffer Item
global gbytes buffer byte
global gps buffer Pair
fn refill -> int = { trim gxs; push gxs Item { 1, 100 }; 1 }
fn refillref xs ref buffer Item -> int = { trim xs; push xs Item { 1, 100 }; 1 }
fn growbytes -> int = { push gbytes 2; 1 }
fn growpairs -> int = { push gps Pair { }; 1 }
fn growitems -> int = { push gxs Item { 2, 0 }; 5 }
fn growref xs ref buffer Item -> int = { push xs Item { 2, 0 }; 5 }
fn trimmed xs ref buffer Item -> Item = { trim xs; Item { 7, 0 } }
fn trimmedg -> Item = { trim gxs; Item { 9, 0 } }
fn trimall = { trim gxs }
fn trimref xs ref buffer Item = { trim xs }
fn trimw -> int = { trim gxs; 3 }
fn growtwo -> int = { push gbytes 3; push gbytes 4; 2 }
fn growtworef xs ref buffer byte -> int = { push xs 3; push xs 4; 2 }
type Msg = arr byte
fn giftgrows xs ref buffer byte -> opt cap Memory = { push xs 3; push xs 4; print "gift "; None }
fn main = {
  push gxs Item { 1, 5 }
  let a = gxs[0].w + refill ()
  var xs = buffer Item
  push xs Item { 1, 5 }
  let b = xs[0].w + refillref xs
  trim xs
  push xs Item { 1, 5 }
  let c = xs[0].w + { trim xs; push xs Item { 1, 100 }; 1 }
  trim xs
  push xs Item { 1, 5 }
  let d = xs[0].w < refillref xs + 10
  print "operands: " a " " b " " c " " d "\n"
  push gbytes 1
  let e = gbytes[0..2][growbytes ()]
  var bs = buffer byte
  push bs 1
  let f = bs[0..2][{ push bs 2; 1 }]
  push gps Pair { }
  gps[0].a[1] = 3
  let g = gps[1].a[growpairs ()] + gps[0].a[1]
  print "index: " e " " f " " g "\n"
  trim gxs
  push gxs Item { 1, 0 }
  gxs[1].w = growitems ()
  trim xs
  push xs Item { 1, 0 }
  xs[1].w = growref xs
  print "assign: " gxs.len " " gxs[1].w " " xs.len " " xs[1].w "\n"
  trim xs
  push xs Item { 1, 5 }
  push xs (trimmed xs)
  let p = xs[0].id
  let q = xs.len
  trim xs
  push xs Item { 1, 5 }
  push xs { trim xs; Item { 8, 0 } }
  var cb = buffer 3 byte
  push cb { push cb 1; 2 }
  trim gxs
  push gxs Item { 1, 5 }
  push gxs (trimmedg ())
  print "push: " q " " p " " xs.len " " xs[0].id " " cb[0] " " cb[1] " " gxs.len " " gxs[0].id "\n"
  trim gxs
  for i in 0..3 { push gxs Item { i, i } }
  var n = 0
  for x in gxs { trimall (); n = n + 1 }
  trim xs
  for i in 0..3 { push xs Item { i, i } }
  var m = 0
  for x in xs { trim xs; m = m + 1 }
  for i in 0..3 { push xs Item { i, i } }
  var k = 0
  for x in xs { trimref xs; k = k + 1 }
  print "for: " n " " m " " k "\n"
  trim gbytes
  push gbytes 1
  push gbytes 2
  let l1 = load u16 gbytes[0..4] (growtwo ())
  var lb = buffer byte
  push lb 1
  push lb 2
  let l2 = load u16 lb[0..4] (growtworef lb)
  trim gbytes
  push gbytes 1
  push gbytes 2
  store gbytes[0..4] (growtwo ()) (u16 1286)
  trim lb
  push lb 1
  push lb 2
  store lb[0..4] 0 (u16 (growtworef lb))
  print "bytes: " l1 " " l2 " " gbytes[2] " " gbytes[3] " " lb[0] " " lb[3] "\n"
  trim lb
  push lb 1
  push lb 2
  let out, inbox = endpoint Msg
  let sent = sendraw out lb[0..4] (giftgrows lb)
  print "sendraw: " lb.len " " sent "\n"
  push gxs Item { 1, 0 }
  gxs[0].w = trimw ()
  exit 0
}
