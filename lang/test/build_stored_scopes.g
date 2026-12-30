-- expect: ok
-- A record may take a reference to any binding of its own scope or of one
-- around it, in either order of declaration.
type Item = rec n int, name view byte
global base arr 4 byte
type Count = rec n int, r ref int
type Box = rec k int, count Count
fn see v Item = print v.name
fn fresh v Item = {
  var u = v
  let s = copy "past fifteen bytes"
  if v.n > 1 then u = Item { 1, s }
  if v.n > 2 then { u.name = s; u = Item { 2, s }; }
  see u
}
fn nested x ref int, y ref int -> int = {
  var o = Some (Some x)
  var n = 1
  o = Some (Some (ref n))
  o = Some (Some y)
  if let a = o then { let _ = a }
  n
}
fn cond -> bool = true
fn wrap s view byte -> Item = Item { 1, s }
fn chosen = {
  var v = wrap base
  let w = v
  v = if cond () then w else v
  v = match 1 { 1 => w; _ => v }
  v = { let n = 1; let _ = n; w }
  print v.name
}
-- The caller's own value comes back out of its block.
fn passed x T, body (fn T -> T) = { let _ = body x }
fn given = {
  let o = copy "past fifteen bytes"
  let k = wrap o
  passed k { it }
  passed o[0..4] { it }
  passed k { var w = wrap base; w = it; w.name = it.name; see w; it }
  var n = 0
  passed 3 { n = it; it }
  passed (Count { 4, ref n }) { n = it.n; it }
  print n
}
fn main = {
  var first = 1
  var c = Count { 1, ref first }
  var b = Box { 1, c }
  var later = 3
  c = Count { 2, ref later }
  c.r = ref later
  b.count = Count { 3, ref later }
  b.count.r = ref later
  let s = copy "past fifteen bytes"
  var v = Item { 1, base }
  for i in 0..3 { v = Item { i, s } }
  fresh v
  print c.r b.count.r (nested later later)
  chosen ()
  given ()
}
