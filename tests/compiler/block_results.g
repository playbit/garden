-- run: views 2407 806 503 300 2510 408
-- run: uses 24 7 2407 8 6
-- run: tails 2407 499 128 97
-- run: table 5 3 5
-- run: places 9 806 2407
-- run: options 5 -1 8 3 6 7
-- run: items 6 32
-- run: early 3 1606
-- run: choices 57 802 809 807 809 502
-- run: ports true 4 true 4 false
-- run: slices one/two, past fifteen bytes/three
-- run: two, past fifteen bytes/two/past
-- run: two, past fifteen bytes/none/one
-- run: held by its name, held by its name true
-- run: only read 9 9 closed
-- run: taken 6 9 closed
-- run: first second first closed
-- run: closed
-- A block's last value converts to the result its parameter declares: an
-- array to a view of it, and a value to Some. The view is the caller's own
-- array, so it shows what is written there later.
global shared arr 5 byte
global rows arr 3 arr 4 byte
type Named = rec n int, tag arr 3 byte, name str
type Item = rec n int, name str

fn view body (fn -> str) -> int = {
  let p = body ()
  p.len * 100 + int p[0]
}
fn direct body (fn -> str) -> int = (body ()).len
fn total s str -> int = {
  var n = 0
  for b in s { n = n + int b }
  n
}
fn passes body (fn -> str) -> int = total (body ())
fn nest body (fn -> str) -> int = view { body () }
fn aliased a ref arr 4 byte, body (fn -> str) -> int = {
  let p = body ()
  a[1] = 9
  int p[1]
}
fn table body (fn) -> str = {
  body ()
  shared
}
fn bytes a ref arr byte -> int = view { a }
fn wide a ref arr 24 byte -> int = view { a }
fn part s str, n int -> int = view {
  let t = s[n..s.len]
  t
}
fn sum n int, body (fn int -> str) -> int = {
  var sum = 0
  for i in 0..n {
    let s = body i
    sum = sum + s.len * 10 + int s[0]
  }
  sum
}
fn maybe body (fn -> opt int) -> int = {
  let p = body ()
  if let v = p then v else 0 - 1
}
fn item body (fn -> opt Item) -> int = {
  if let v = body () then v.n + v.name.len else 0 - 1
}
fn port body (fn -> opt wchan int) -> bool = {
  if let tx = body () then try send tx 4 else return false
  true
}
fn counted n int, body (fn) -> opt int = {
  body ()
  n
}

-- Each path of a choice names a place outside the block.
fn chosen n int -> int = {
  let long = encode n
  let short = encode 9
  view { if n == 1 then { return 57 from chosen } else if n < 4 then { let half = n / 2; if half == 1 then long else short } else short }
}
fn cased n int -> int = {
  let long = encode n
  let short = encode 9
  view { match n { 1 => { let live = encode 3; if live.len == 0 then panic "ended"; short }; _ => long[0..5] } }
}

fn early n int -> int = {
  let live = encode n
  let r = view { if n == 1 then { return 3 from early }; live }
  let tx, rx = channel int 1
  let q = view { if n == 2 then panic "ended"; live }
  try send tx q
  r + (try recv rx)
}

-- A slice out of a new record leaves the branch that made it. The record
-- stays until the statement ends, so the next one lies elsewhere.
type Tag = rec n int, text str
fn tag n int -> Tag = Tag { n, if n == 1 then "one" else "two, past fifteen bytes" }
fn both a str, b str, c str = print a "/" b "/" c "\n"
fn slices n int = {
  var kept = tag 2
  both (if n == 1 then (tag 1).text else "none") (match n { 1 => (tag 2).text; _ => "none" }) (if n == 1 then { let m = n + 2; Tag { m, if m == 3 then "three" else "none" }.text } else "none")
  both (if n == 1 then (try (Some kept)).text else "none") (if n == 1 then (tag 2).text[0..3] else "none") (if n == 2 then "none" else Tag { 4, kept.text[5..9] }.text)
  -- What lies behind a reference in an option is not the option's.
  let far = (try (if n == 1 then Some (Lens { ref kept, "near" }) else None)).tag.text
  both far (match n { 2 => (try (Some kept)).text; _ => "none" }) (if n == 1 then (try (if n == 1 then Some (tag 1) else None)).text else "none")
}

type Lens = rec tag ref Tag, text str
type Port = rec tx opt wchan int, text str
-- Reading a part through try leaves the handle with the name.
fn named = {
  let tx, rx = channel int 1
  let port = Some (Port { Some (clone tx), "held by its name" })
  print (try port).text ", " (try port).text " "
  drop tx
  if let w = port then {
    var own = w
    if let p = own.tx then try send p 4
  }
  print ((try recv rx) == 4) "\n"
}

-- An option that is only read closes its handle with its name.
type Count = rec tx opt wchan int, n int
fn looked tx wchan int = {
  let port = Some (Port { Some (clone tx), "only read" })
  let count = Some (Count { Some tx, 9 })
  print (try port).text " " (try count).n " "
  if (try count).n == 9 then print (try count).n
}
-- A handle that is taken out through try leaves the option itself.
fn taken tx wchan int = {
  var count = Some (Count { Some tx, 9 })
  let port = (try count).tx
  if let p = port then try send p 6
  assert (try count).n == 9
}
fn takes = {
  let tx, rx = channel int 1
  taken tx
  if let v = recv rx then print "taken " v " 9 "
  if let _ = recv rx then print "open\n" else print "closed\n"
}
-- Nor do the options that a choice or a block under try can name: each keeps
-- its handle, and its scope closes it.
fn named_ends tx wchan int, n int = {
  let port = Some (Port { Some (clone tx), "first" })
  let other = Some (Port { Some tx, "second" })
  print (try (if n == 1 then port else other)).text " " (try (if n == 2 then port else other)).text " "
  print (try { assert n == 1; port }).text
}
fn names = {
  let tx, rx = channel int 1
  named_ends tx 1
  if let _ = recv rx then print " open\n" else print " closed\n"
}
fn read_only = {
  let tx, rx = channel int 1
  looked tx
  if let _ = recv rx then print " open\n" else print " closed\n"
}

fn main = {
  var a = arr 24 byte
  a[0] = 7
  shared[0] = 3
  rows[2][0] = 8
  var b = encode 6
  var c = arr 4 byte
  let r = Named { 5, arr 3 byte, "named past fifteen bytes" }
  let d = encode 7
  var n = 0
  print "views " (view { a }) " " (view { b }) " " (view { shared }) " " (view { r.tag }) " " (view { r.name }) " " (view { rows[2] }) "\n"
  print "uses " (direct { a }) " " (passes { a }) " " (nest { a }) " " (direct { b }) " " (passes { b }) "\n"
  print "tails " (view { n = 2; a }) " " (part "abcdef" 2) " " (sum 3 { i => rows[i] }) " " (sum 2 { i => a[i..5] }) "\n"
  let t = table { n = 5 }
  print "table " t.len " " (int t[0]) " " n "\n"
  print "places " (aliased (ref c) { c }) " " (bytes (ref b)) " " (wide (ref a)) "\n"
  print "options " (maybe { 5 }) " " (maybe { None }) " " (maybe { n = 1; if n == 1 then return 8; 9 }) " " (maybe { if n == 1 then 3 else 4 }) " " (try counted 6 { n = 7 }) " " n "\n"
  print "items " (item { Some Item { 4, "ab" } }) " " (item { let x = Item { n, "a name past fifteen bytes" }; Some x }) "\n"
  print "early " (early 1) " " (early 3) "\n"
  print "choices " (chosen 1) " " (chosen 2) " " (chosen 4) " " (view { { let own = encode 5; if own.len == 0 then panic "ended" }; { let m = n; if m == 1 then b else d } }) " " (cased 1) " " (cased 2) "\n"
  let tx, rx = channel int 1
  print "ports " (port { clone tx }) " " (try recv rx) " " (port { let own = clone tx; own }) " " (try recv rx) " " (port { None }) "\n"
  print "slices "
  slices 1
  named ()
  read_only ()
  takes ()
  names ()
  drop tx
  if let v = recv rx then print "open " v "\n" else print "closed\n"
}
