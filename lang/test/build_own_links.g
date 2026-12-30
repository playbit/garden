-- expect: ok
-- only: main
-- A whole record may be stored with a link into itself.
type Node = rec v int, next opt link int
fn linked = {
  var x = Node { 1, None }
  x = Node { 1, ref x.v }
  let r = ref x
  x = Node { 2, ref r.v }
  if let n = x.next then print n
}
fn main = linked ()
