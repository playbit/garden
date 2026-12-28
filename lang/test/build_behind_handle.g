-- expect: ok
-- build: E026 held:2 Stacks arr str cannot hold slices; use a rec, an opt of a rec, an arr n T or a buffer
-- build: E026 arm:2 Stacks opt str cannot hold slices; use a rec, an opt of a rec, an arr n T or a buffer
-- What lies behind a handle or a view has a layout only when it is reached
-- (lang.md 3): a dropped task's result, the values a dropped receiver still
-- holds, and the elements of a view in a buffer. A sender drops none.
type Slow = rec n int, t opt task arr str
type Fed = rec n int, r opt rchan opt str
type Feeds = rec n int, w opt wchan arr str
fn held n int -> int = {
  let s = Slow { n, None }
  if n > 1 then return s.n
  print "held\n"
  0
}
fn arm -> int = {
  print "arm\n"
  match fed () { Some f => f.n; None => 0 }
}
fn fed -> opt Fed = Some (Fed { 1, None })
fn views -> int = {
  let xs = buffer opt view arr 2 str
  let ys = buffer opt view arr opt str
  xs.len + ys.len
}
fn sent -> int = {
  let f = Feeds { 1, None }
  f.n
}
fn main = print (held 1) (arm ()) (views ()) (sent ()) "\n"
