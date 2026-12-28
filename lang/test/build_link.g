-- expect: ok
-- run: 1 2 3 4 5 6 7 8 9
-- run: 9 5 3 8
-- run: 7 8
-- Links as offsets (lang.md 2, "Binding and references"): the tree in one
-- grow-only array, its links stored while the pool grows between them,
-- read back as references through a var reference and through a view,
-- None as the offset 0, and a walk in key order by successor search, since
-- there is no recursion. A link that is never None is made with its rec, in
-- the place the rec goes to.
type Node = rec key int, left opt link Node, right opt link Node
type Bare = rec to link int, key int
type Pair = rec key int, bare Bare
global pair Pair
fn insert pool ref buffer Node, key int = {
  if pool.len == 0 then { push pool Node { key, None, None }; return }
  var cur = ref pool[0]
  loop {
    if key == cur.key then return
    let next = if key < cur.key then cur.left else cur.right
    if next then { cur = next; continue }
    let leaf = push pool Node { key, None, None }
    if key < cur.key then cur.left = leaf else cur.right = leaf
    return
  }
}
fn least pool view Node -> int = { var cur = ref pool[0]; loop { if let l = cur.left then cur = l else return cur.key } }
fn after pool view Node, key int -> opt int = {
  var cur = ref pool[0]
  var found = false
  var best = 0
  loop {
    if key < cur.key then { best = cur.key; found = true; if let l = cur.left then cur = l else break } else {
      if let r = cur.right then cur = r else break
    }
  }
  if found then Some best else None
}
fn read_key key ref int -> int = copy key
fn main = {
  var pool = buffer Node
  insert pool 5
  insert pool 3
  insert pool 8
  insert pool 1
  insert pool 4
  insert pool 7
  insert pool 9
  insert pool 2
  insert pool 6
  insert pool 5
  -- The pin on the inner first result belongs to the second
  -- outer result. The fresh sibling is still a whole value.
  let fresh, _ = { Node { 0, None, None }, Some ({ pool[0], 1 }) }
  let _ = encode fresh
  let _, held = { 0, Some ({ pool[0], ref pool[1].key }) }
  let _, key = try held
  assert read_key key == 3
  var k = least pool
  var n = 1
  print k
  loop { if let m = after pool k then { assert m > k; k = m; n = n + 1; print " " k } else break }
  print "\n"
  let root = ref pool[0]
  let l = try root.left
  let r = try root.right
  print n " " root.key " " l.key " " r.key "\n"
  pair.key = 7
  pair.bare = Bare { ref pair.key, 8 }
  print (read_key pair.bare.to) " " pair.bare.key "\n"
  exit 0
}
