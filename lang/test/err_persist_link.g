-- expect: E023 f:4 Link n is in tmp, not doc
-- expect: E023 g:3 Link a link into doc is stored in local
-- A persistent store of a volatile-rooted reference (lang.md 3): a
-- persistent root's type is flat, so the only reference it can hold is a
-- link, and a link into it must be rooted in it; a reference into a
-- local buffer stored into the root's link field is refused, and so is a
-- construction holding a link into the root kept in a local. h is fine:
-- the node is in the root's own pool.
type Node = rec key int, left opt link Node, right opt link Node
type Doc = rec head opt link Node, nodes buffer Node
persist doc Doc
fn f = {
  var tmp = buffer Node
  let n = push tmp Node { 1, None, None }
  push doc.nodes Node { 2, None, None }
  doc.head = n
}
fn g = {
  let n = push doc.nodes Node { 1, None, None }
  push doc.nodes Node { 2, None, None }
  let local = Node { 3, n, None }
  print local.key
}
fn h = { let n = push doc.nodes Node { 1, None, None }; doc.head = n; }
