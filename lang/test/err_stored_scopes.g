-- expect: E021 made:1 RootEscapes a temporary -> v
-- expect: E021 sliced:1 RootEscapes a temporary -> v
-- expect: E021 tried:1 RootEscapes a temporary -> v
-- expect: E021 field:2 RootEscapes a temporary -> v.name
-- expect: E021 part:2 RootEscapes a temporary -> b.item
-- expect: E021 inner:2 RootEscapes s -> v
-- expect: E021 inner:3 RootEscapes s -> v.name
-- expect: E021 inner_part:2 RootEscapes s -> b.item
-- expect: E021 opened:2 RootEscapes s -> v.name
-- expect: E021 opened:3 RootEscapes s -> v
-- expect: E021 opened:4 RootEscapes s -> v.name
-- expect: E021 received:2 RootEscapes s -> v.name
-- expect: E021 through:2 RootEscapes s -> r
-- expect: E021 through_part:2 RootEscapes s -> r.item
-- expect: E021 looped:2 RootEscapes s -> v
-- expect: E021 nested:1 RootEscapes a temporary -> the block's result
-- expect: E021 returned:1 RootEscapes a temporary -> the block's result
-- expect: E021 copied:2 RootEscapes a -> v
-- expect: E021 copied:2 RootEscapes a -> v
-- expect: E021 begun:1 RootEscapes a temporary -> the coroutine
-- expect: E021 sliced_copy:1 RootEscapes a temporary -> v
-- expect: E021 element:1 RootEscapes it -> the block's result
-- expect: E021 rebound:2 RootEscapes q -> the block's value
-- expect: E021 viewed_new:1 RootEscapes a temporary -> v
-- expect: E021 copied_view:1 RootEscapes a temporary -> c
-- A place outlives the statement, and the block, that stores to it. So a
-- record cannot take a view of a temporary or of a binding of an inner
-- scope. The names that an if let, a match or a for binds are inner too.
type Item = rec n int, name view byte
global base arr 4 byte
type Box = rec k int, item Item
type Text = enum Str s arr byte | Num n int
fn txt -> arr byte = copy "past fifteen bytes"
fn maybe -> opt arr byte = Some (copy "past fifteen bytes")
fn text -> Text = Num { 1 }
fn item -> Item = Item { 1, base }
fn box -> Box = Box { 1, item () }
fn see v Item = print v.name
fn made = { let v = Item { 1, txt () }; see v; }
fn sliced = { let v = Item { 1, (txt ())[0..1] }; see v; }
fn tried = { let v = Item { 1, try maybe () }; see v; }
fn field = { var v = item (); v.name = txt (); see v; }
fn part = { var b = box (); b.item = Item { 1, txt () }; see b.item; }
fn inner c bool = {
  var v = item ()
  if c then { let s = txt (); v = Item { 1, s } }
  if c then { let s = txt (); v.name = s }
  see v
}
fn inner_part c bool = {
  var b = box ()
  if c then { let s = txt (); b.item = Item { 1, s } }
  see b.item
}
fn opened = {
  var v = item ()
  if let s = maybe () then v.name = s
  if let s = maybe () then v = Item { 1, s }
  match text () { Str s => { v.name = s }; Num _ => { } }
  see v
}
fn received r rchan arr byte = {
  var v = item ()
  for s in r { v.name = s }
  see v
}
fn through r ref Item = { let s = txt (); r = Item { 1, s }; }
fn through_part r ref Box = { let s = txt (); r.item = Item { 1, s }; }
fn looped = {
  var v = item ()
  for i in 0..3 {
    see v
    let s = txt ()
    v = Item { i, s }
  }
}
fn main = {
  let _, r = channel arr byte
  var v = item ()
  var b = box ()
  made ()
  sliced ()
  tried ()
  field ()
  part ()
  inner true
  inner_part true
  opened ()
  received r
  through v
  through_part b
  looped ()
}

-- A block that gives a fixed array gives a copy, also of a global. A view of
-- the copy ends with the block it was made in.
global shared arr 2 byte
fn viewed body (fn -> str) -> int = (body ()).len
fn nested = print (viewed { { shared } })
fn returned = print (viewed { return { print 1; shared } })

-- What the elements refer to stays where it was, so a copy of an array that
-- holds references cannot outlive that. A view of a value new or passed in
-- ends with the value, whatever its elements refer to.
type Named = rec n int, name opt view byte
fn copied t bool = {
  var v = arr 2 Named
  if t then {
    let s = buffer 4 byte
    var a = arr 2 Named
    a[0].name = s
    v = { a }
    v = if t then a else a
  }
  print v.len
}
fn items of view byte -> arr 2 Named = arr 2 Named
fn reads x view Named = print x.len
fn begun = {
  let t = spawn coro reads (items base)
  let _ = await t
}
fn sliced_copy = {
  let v = { items base }[0..1]
  reads v
}
fn mapped x T, body (fn T -> U) -> int = {
  let _ = body x
  0
}
global kept arr 2 Named
fn element = print (mapped kept { it[0] })
fn rebound -> arr 2 Named = {
  let l = arr 2 Named
  {
    let q = l
    q
  }
}
fn viewed_new t bool = {
  let v = whole (if t then kept else (arr 2 Named))
  reads v
}
fn whole x view Named -> view Named = x
fn copied_view = {
  let c = copy { kept }[0..1]
  print c.len
}
