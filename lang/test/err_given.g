-- expect: E021 whole:3 RootEscapes it -> v
-- expect: E021 whole:3 RootEscapes it -> w
-- expect: E021 whole:4 RootEscapes it -> gv
-- expect: E021 whole:5 RootEscapes it -> gx
-- expect: E021 whole:6 RootEscapes i -> v
-- expect: E021 placed:1 RootEscapes it -> b
-- expect: E021 linked:3 RootEscapes it -> v.r
-- expect: E021 fields:2 RootEscapes it -> v
-- expect: E021 fields:3 RootEscapes it -> v.name
-- expect: E021 owned:2 RootEscapes it -> v.name
-- expect: E021 owned:3 RootEscapes it -> v
-- expect: E021 several:1 RootEscapes t -> the block's result
-- expect: E021 several:2 RootEscapes it -> the block's result
-- expect: E021 awaited:2 RootEscapes a temporary -> v
-- expect: E021 main:8 RootEscapes gx -> gx
-- A block's parameter of a type variable is a value that the caller got from
-- its own. What it reaches outlives the block, which may return it, but no
-- place outside: the caller's storage may end before that place does.
type Item = rec n int, name view byte
type R = rec n int, r ref int
type P T = rec n int, v T
global base arr 4 byte
global gv Item
global gx buffer Item
fn txt -> arr byte = copy "past fifteen bytes"
fn wrap s view byte -> Item = Item { 1, s }
fn see x T = 0
fn app x T, body (fn T) = body x
fn part x P T, body (fn P T) = body x
fn both a T, b U, body (fn T, U) = body a b
fn own body (fn arr byte) = body (txt ())
fn pair body (fn view byte -> view byte, int) = {
  let s = txt ()
  let a, b = body s
  print a b
}
fn whole = {
  var v = wrap base
  var w = base[0..2]
  {
    let s = txt ()
    app (wrap s) { v = it }
    app s[0..3] { w = it }
  }
  app (wrap base) { gv = it }
  app (wrap base) { push gx it }
  {
    let s = txt ()
    both 1 (wrap s) { n i =>
      v = i
      print n
    }
  }
  see v
  print w
}
fn placed b ref Item = app (wrap base) { b = it }
fn linked = {
  var k = 1
  var v = R { 1, ref k }
  {
    var j = 2
    app (ref j) { v.r = it }
  }
  print v.r
}
fn fields = {
  var v = wrap base
  {
    let s = txt ()
    part P { 1, wrap s } { v = it.v }
  }
  part P { 1, wrap base } { v.name = it.v.name }
  see v
}
fn owned = {
  var v = wrap base
  own { v.name = it }
  own { v = wrap it[0..2] }
  see v
}
fn several = {
  pair {
    let t = txt ()
    print it
    t[0..4], 1
  }
  pair { it, 1 }
}
fn slow -> arr byte = txt ()
fn awaited = {
  let t = spawn coro slow
  let v = (try await t)[0..4]
  print v
}
fn main = {
  whole ()
  placed gv
  linked ()
  fields ()
  owned ()
  several ()
  awaited ()
  push gx gx[0]
}
