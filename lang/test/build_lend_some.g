-- expect: ok
-- run: wrap ok
-- An explicit Some lends the same storage as an implicit one, whether
-- the option is passed on, bound, returned or chosen by a branch.
type Holder = rec rows opt ref buffer int
fn fill rows opt ref buffer int = { if let r = rows then push r 3 }
fn wrap rows ref buffer int = { fill (Some rows) }
fn bind rows ref buffer int = {
  let o = Some rows
  fill o
}
fn give rows ref buffer int -> opt ref buffer int = Some rows
fn choose rows ref buffer int, some bool = { fill (if some then Some rows else None) }
fn hold h Holder = fill h.rows
fn tail rows opt ref buffer 4 byte = { if let r = rows then push r 65 }
fn bounded rows ref buffer 4 byte = { tail (Some rows) }
fn set rows opt ref arr 3 int = { if let r = rows then r[1] = 42 }
fn fixed rows ref arr 3 int = { set (Some rows) }
fn again rows opt ref buffer int = { fill (Some (try rows)) }
fn main = {
  var b = buffer int
  wrap b
  assert b.len == 1 && b[0] == 3
  bind b
  fill (give b)
  choose b true
  choose b false
  hold Holder { Some (ref b) }
  again b
  assert b.len == 6
  var c = buffer 4 byte
  bounded c
  assert c.len == 1 && c[0] == 65
  var d = arr 3 int
  fixed d
  assert d[1] == 42
  print "wrap ok\n"
  exit 0
}
