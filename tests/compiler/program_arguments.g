-- run: maybe 0 3 65
-- run: maybe 1 1 66
-- run: maybe 2 3 67
-- run: walk 8 69
-- run: plain 1 8
-- run: shelf a title longer than fifteen bytes 2 8
-- run: cell 16 1
-- run: cell 17 1
-- run: early 16 60
-- run: exits 4 42 62
-- run: kept a title longer than fifteen bytes and a body 1000 900
-- run: bytes 424242 1000 900
-- run: main:20 spawn: a link in an argument lands on no value of its type
-- A program takes an optional channel end, or a record with links to its own
-- parts, as its argument. The entry can also start itself.
type Ends = rec name str, reply opt wchan int
type Note = rec name str, next opt link Note, n int
type Item = rec key int, next opt link Item
type Shelf = rec title str, list buffer 3 Item, head opt link Item
type Pairs = rec list buffer 3 Item, head opt link Item
type Text = rec title str, body str
global base int = 5
-- Its buffer is gone before the program reads its argument.
global early int = {
  var b = buffer int
  for i in 0..1000 { push b (0 - i) }
  b.len
}

fn maybe out opt wchan int = {
  if let tx = out then {
    if send tx 8 then exit 1
    exit 2
  }
  exit 3
}
fn note n Note = { exit (n.n + n.name.len) }
fn shelf s Shelf = {
  print "shelf " s.title " " s.list.len " " s.list[1].key "\n"
}
fn pairs p Pairs = { exit (p.list[0].key + p.list[1].key) }

fn later -> int = {
  var b = buffer int
  for i in 0..900 { push b (100 + i) }
  b.len
}
fn kept t Text = { print "kept " t.title " and " t.body " " early " " (later ()) "\n" }
fn bytes data arr byte = {
  let n = later ()
  print "bytes " (try decode int data) " " early " " n "\n"
}

fn each n int, body (fn int) = { for i in 0..n { body i } }
fn code n int -> int = if n < 0 then panic "negative" else n
fn starts n int -> int = {
  let label = encode n
  each 2 { i =>
    let c = try spawn cell again (n * 10 + i)
    print "cell " (try await c) " " label[0] "\n"
  }
  each 3 { i =>
    let kept = encode (i + 60)
    let c = try spawn cell again (if i == 1 then return i + int kept[0] from starts else code (n * 10 + i))
    print "early " (try await c) " " kept[0] "\n"
  }
  1000
}
-- Its argument decides whether it starts itself.
fn again n int = {
  base = base + 1
  if n == 1 then exit (starts n)
  exit (n + base)
}

fn choose i int, e ref Ends -> opt wchan int = if i == 1 then e.reply else None
fn walk stop int -> int = {
  let tx, rx = channel int 4
  var held = Ends { "held", Some tx }
  each 3 { i =>
    let label = encode (i + 65)
    let c = try spawn prog maybe (if i == stop then return i + int label[0] from walk else choose i (ref held))
    print "maybe " i " " (try await c) " " label[0] "\n"
  }
  try recv rx
}
fn make n int -> Shelf = {
  var s = Shelf { "a title longer than fifteen bytes", buffer 3 Item, None }
  push s.list Item { n, None }
  s.head = push s.list Item { n + 1, None }
  if let head = s.head then head.next = ref s.list[0]
  s
}
fn main = {
  print "walk " (walk 9) " " (walk 2) "\n"
  let tx, rx = channel int 1
  let a = try spawn prog maybe tx
  print "plain " (try await a) " " (try recv rx) "\n"
  let b = try spawn prog note Note { "abc", None, 1 }
  let c = try spawn prog shelf (make 7)
  assert try await c == 0
  var p = Pairs { buffer 3 Item, None }
  push p.list Item { 20, None }
  p.head = push p.list Item { 22, None }
  let d = try spawn prog pairs p
  let e = try spawn prog again 1
  print "exits " (try await b) " " (try await d) " " (try await e) "\n"
  let f = try spawn prog kept Text { "a title longer than fifteen bytes", "a body" }
  assert try await f == 0
  let g = try spawn prog bytes (encode (int 424242))
  assert try await g == 0
  -- The link points into a list that is no longer in the record.
  var s = make 7
  s.list = buffer 3 Item
  let _ = spawn prog shelf s
  print "never\n"
}
