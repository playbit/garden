-- run: returned: 4 5 6 7 8
-- run: borrowed: 1 2 3 4 5
-- run: granted: false false
-- Bedrock carries a record on, so it has to know the channel inside. Each case
-- has a channel of its own, since any other path that takes the channel to
-- Bedrock would hide a lost one.
type Port = rec n int, out wchan int
fn sent p Port -> int = {
  let tx, rx = channel Port 1
  if !send tx p then return -1
  let got = try recv rx
  got.n
}
fn main = {
  print "returned: " (early 0) " " (inner 0) " " (nested 0) " " (innermost 0) " " (named ()) "\n"
  print "borrowed: " (option ()) " " (record ()) " " (optional ()) " " (pair ()) " " (linked ()) "\n"
  print "granted: " (granted ()) " " (offered ()) "\n"
}
-- A plain return in a trailing block gives the value to the block, not to the
-- function around it.
fn with n int, body (fn int -> Port) -> Port = body n
fn early n int -> int = {
  let a, _ = channel int
  let b, _ = channel int
  sent (with n {
    if it == 0 then return Port { 4, clone a }
    Port { 1, clone b }
  })
}
fn inner n int -> int = {
  let a, _ = channel int
  let b, _ = channel int
  sent (with n {
    let k = {
      if it == 0 then return Port { 5, clone a }
      1
    }
    Port { k, clone b }
  })
}
fn nested n int -> int = {
  let a, _ = channel int
  let b, _ = channel int
  sent (with n {
    let p = with it { k =>
      if k == 0 then return Port { 6, clone a }
      Port { 1, clone b }
    }
    p
  })
}
-- The value goes no further than the inner block, so only that block's own
-- result can lead to the channel.
fn count n int, body (fn int -> int) -> int = body n
fn innermost n int -> int = {
  let a, _ = channel int
  let b, _ = channel int
  count n { k =>
    let p = with k {
      if it == 0 then return Port { 7, clone a }
      Port { 1, clone b }
    }
    sent p
  }
}
-- A return that names the function skips the block.
fn find a wchan int -> Port = {
  let b, _ = channel int
  let p = with 0 {
    if it == 0 then return Port { 8, clone a } from find
    Port { 1, clone b }
  }
  drop p
  let c, _ = channel int
  Port { 1, c }
}
fn named -> int = {
  let a, _ = channel int
  sent (find a)
}
-- A reference inside another value still leads to the channel.
type Lent = rec p ref Port
type Maybe = rec p opt ref Port
fn through p opt ref Port -> int = if let x = p then sent Port { x.n, clone x.out } else 0
fn option -> int = {
  let a, _ = channel int
  var p = Port { 1, a }
  through (Some (ref p))
}
fn lent l Lent -> int = sent Port { l.p.n, clone l.p.out }
fn record -> int = {
  let a, _ = channel int
  var p = Port { 2, a }
  lent Lent { ref p }
}
fn maybe l Maybe -> int = if let x = l.p then sent Port { x.n, clone x.out } else 0
fn optional -> int = {
  let a, _ = channel int
  var p = Port { 3, a }
  maybe Maybe { Some (ref p) }
}
fn split p ref Port -> ref Port, int = { p, p.n }
fn pair -> int = {
  let a, _ = channel int
  var p = Port { 4, a }
  let x, n = split (ref p)
  sent Port { n, clone x.out }
}
-- The cursor reaches the channel through its link alone.
type Cursor = rec cur opt link Port, k int
type Tree = rec x Port, c Cursor
fn walk c ref Cursor -> int = if let m = c.cur then sent Port { m.n, clone m.out } else 0
fn linked -> int = {
  let a, _ = channel int
  var r = Tree { Port { 5, a }, Cursor { None, 1 } }
  r.c.cur = ref r.x
  walk (ref r.c)
}
-- Only Bedrock can check a capability, however deep in the message it is. It
-- refuses one with an end that has to stay in the cell, like that of a channel
-- deeper than 16.
type Held = rec n int, m cap Memory
type Grant = rec held Held, out wchan int
fn grant to wchan Grant, out wchan int, m cap Memory -> bool = send to Grant { Held { 1, m }, out }
fn granted -> bool = {
  let tx, rx = channel Grant
  let out, _ = channel int 17
  let run = spawn coro grant tx out (try memcreate 4096)
  if let g = recv rx then drop g
  try await run
}
type Loose = rec n int, m opt cap Memory
type Offer = rec loose Loose, out wchan int
fn offer to wchan Offer, out wchan int, m cap Memory -> bool = send to Offer { Loose { 1, Some m }, out }
fn offered -> bool = {
  let tx, rx = channel Offer
  let out, _ = channel int 17
  let run = spawn coro offer tx out (try memcreate 4096)
  if let g = recv rx then drop g
  try await run
}
