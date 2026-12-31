-- run: read 7, written 9
-- run: element 5, chain 1 2 3
-- run: cloned 10, gone 0, sent 7, closed
-- run: moved 10, gone 0, closed
-- run: replaced 4, closed
-- A link to a field of its own record leads to the field, not to a copy.
-- A handle taken through it leaves the field empty.
type Leaf = rec tx opt wchan int, n int
type Tree = rec first Leaf, second Leaf, cur opt link Leaf
type Cell = rec before int, leaf Leaf
type Row = rec cells arr 3 Cell, cur opt link Leaf
type Node = rec n int, next opt link Node
type Chain = rec a Node, b Node, c Node
fn point p ref Tree = { p.cur = ref p.second }
fn cloned p ref Leaf -> int = {
  if let tx = p.tx then {
    let other = clone tx
    try send other 7
    return p.n
  }
  0
}
fn moved p ref Leaf -> int = {
  if let tx = p.tx then {
    drop tx
    return p.n
  }
  0
}
fn follow p ref Tree, move bool -> int = if let leaf = p.cur then { if move then moved leaf else cloned leaf } else 0
fn walk p ref Node = {
  var at_node = Some p
  loop {
    if let node = at_node then {
      print " " node.n
      at_node = node.next
    } else break
  }
}
fn values = {
  var tree = Tree { }
  point (ref tree)
  tree.second.n = 7
  if let leaf = tree.cur then {
    print "read " leaf.n
    leaf.n = 9
  }
  print ", written " tree.second.n "\n"
  var row = Row { }
  row.cur = ref row.cells[1].leaf
  if let leaf = row.cur then leaf.n = 5
  print "element " row.cells[1].leaf.n ", chain"
  var chain = Chain { }
  chain.a.next = ref chain.b
  chain.b.next = ref chain.c
  chain.a.n = 1
  chain.b.n = 2
  chain.c.n = 3
  walk (ref chain.a)
  print "\n"
}
fn ended rx rchan int = if let _ = recv rx then print ", open\n" else print ", closed\n"
fn handles move bool = {
  let tx, rx = channel int 1
  {
    var tree = Tree { second = Leaf { Some tx, 10 } }
    tree.cur = ref tree.second
    print (if move then "moved " else "cloned ") (follow (ref tree) move) ", gone " (follow (ref tree) move)
    if !move then print ", sent " (try recv rx)
  }
  ended rx
}
fn replaced = {
  let tx, rx = channel int 1
  {
    var tree = Tree { second = Leaf { Some tx, 10 } }
    tree.cur = ref tree.second
    if let leaf = tree.cur then {
      leaf.tx = None
      leaf.n = 4
    }
    print "replaced " tree.second.n
  }
  ended rx
}
fn main = {
  values ()
  handles false
  handles true
  replaced ()
}
