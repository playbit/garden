-- expect: E021 result:3 RootEscapes v -> the result
-- expect: E021 returned:2 RootEscapes v -> the result
-- expect: E021 either:1 RootEscapes q -> the result
-- expect: E021 or_other:1 RootEscapes q -> the result
-- expect: E021 pair:2 RootEscapes o -> the result
-- expect: E021 blocks:2 RootEscapes it -> v.name
-- expect: E021 blocks:3 RootEscapes it -> v
-- expect: E021 blocks:4 RootEscapes it -> v
-- expect: E021 blocks:5 RootEscapes it -> the block's result
-- expect: E021 blocks:6 RootEscapes o -> the block's result
-- expect: E021 blocks:7 RootEscapes it -> the block's result
-- expect: E021 blocks:9 RootEscapes c -> the block's result
-- expect: E021 pushed:2 RootEscapes s -> xs
-- expect: E021 pushed:3 RootEscapes it -> xs
-- expect: E021 pushed:4 RootEscapes a temporary -> xs
-- expect: E021 spawned:3 RootEscapes o -> the coroutine
-- expect: E021 spawned:4 RootEscapes k -> the coroutine
-- expect: E021 several:1 RootEscapes a temporary -> a
-- expect: E021 several:1 RootEscapes a temporary -> b
-- expect: E021 several:2 RootEscapes k -> the block's value
-- expect: E021 branches:1 RootEscapes s -> the branch's value
-- expect: E021 branches:2 RootEscapes s -> the arm's value
-- expect: E021 branches:3 RootEscapes a temporary -> the branch's value
-- expect: E021 branches:4 RootEscapes a temporary -> x
-- expect: E021 clash:1 RootEscapes gb joined with p
-- expect: E021 same:1 RootEscapes x -> the result
-- expect: E021 made:1 RootEscapes s -> the block's value
-- A record that holds references is rooted in the binding it lies in, and a
-- new one where they point. So it leaves no function, block, branch or
-- statement that this storage does not outlive.
type Item = rec n int, name view byte
type R = rec n int, r ref int
global base arr 4 byte
global gb buffer byte
global made Item = {
  let s = txt ()
  wrap s
}
fn txt -> arr byte = copy "past fifteen bytes"
fn cond -> bool = true
fn wrap s view byte -> Item = Item { 1, s }
fn maybe s view byte -> opt Item = Some Item { 1, s }
fn some -> opt arr byte = Some (txt ())
fn see x T = 0
fn seer x R = print x.r
fn pick a view byte, b view byte -> view byte = if cond () then a else b
fn result -> Item = {
  let s = txt ()
  let v = Item { 1, s }
  v
}
fn returned -> Item = {
  let v = wrap base
  return v
}
fn either p view byte, q Item -> view byte = if cond () then p else q.name
fn or_other p view byte, q Item -> view byte = if cond () then q.name else p
fn same x T -> T = x
fn pair -> Item, int = {
  let o = wrap base
  o, 1
}
fn lent body (fn view byte) = {
  let s = txt ()
  body s
}
fn lent_item body (fn Item) = {
  let s = txt ()
  body Item { 1, s }
}
fn mapped body (fn ref int -> ref int) = {
  let w = {
    var s = 1
    body s
  }
  print w
}
fn viewed body (fn view byte -> view byte) = {
  let s = txt ()
  print (body s)
}
fn passed x T, body (fn T -> T) = { let _ = body x }
fn blocks = {
  var v = Item { 1, base }
  lent { v.name = it }
  lent {
    let w = it
    v = Item { 2, w }
  }
  lent_item { v = it }
  mapped { it }
  viewed {
    let o = txt ()
    o
  }
  viewed { return it }
  let k = wrap base
  passed k {
    let c = txt ()
    let _ = it
    Item { 1, c }
  }
  see v
}
fn pushed = {
  var xs = buffer Item
  if cond () then {
    let s = txt ()
    push xs Item { 1, s }
  }
  lent { push xs Item { 1, it } }
  push xs Item { 1, txt () }
  print xs[0].name
}
fn spawned = {
  var k = 1
  let o = R { 1, ref k }
  let t = spawn coro seer o
  let u = spawn coro seer R { 1, ref k }
  let _ = await t
  let _ = await u
}
fn several = {
  let a, b = { wrap (txt ()), 1 }
  let c, d = {
    var k = 1
    { R { 1, ref k }, 1 }
  }
  see a
  see b
  see c
  see d
}
fn branches = {
  see (if let s = some () then wrap s else wrap base)
  see (match some () {
    Some s => wrap s
    None => wrap base
  })
  see (if cond () then Item { 1, txt () } else wrap base)
  if let x = maybe (txt ()) then see x
}
fn clash p view byte = {
  let v = pick (if cond () then gb[0..1] else gb[0..1]) p
  trim gb
  print v
}
fn main = {
  see (result ())
  see (returned ())
  see (same (wrap base))
  clash base
  print (either base (wrap base)) (or_other base (wrap base))
  let a, b = pair ()
  see a
  see b
  blocks ()
  pushed ()
  spawned ()
  several ()
  branches ()
  see made
}
