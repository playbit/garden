-- expect: E023 f:5 Link b is in other, not pool
-- expect: E023 f:8 Link node.left is read from a copy
-- expect: E023 f:10 Link n.left is read from a copy
-- expect: E023 f:11 Link n is a copy of Node, which holds links
-- expect: E023 f:12 Link a link into pool is stored in _
-- expect: E023 first:1 Link the result is a copy of Node, which holds links
-- expect: E023 two:1 Link the result is a copy of Node, int, which holds links
-- expect: E023 nested:1 Link the value is a copy of opt int, opt Node, int, which holds links
-- expect: E023 nested:4 Link held is a copy of opt Node, int, which holds links
-- expect: E023 nested:6 Link n.left is read from a copy
-- expect: E023 nestedref:4 Link r.left is read from a copy
-- expect: E023 nestedcopy:6 Link r.left is read from a copy
-- expect: E023 nestedcopy:8 Link other.left is read from a copy
-- expect: E023 savedref:5 Link r.left is read from a copy
-- expect: E023 storedpair:3 Link r.left is read from a copy
-- expect: E023 wrappedref:5 Link v.left is read from a copy
-- expect: E023 parts:1 Link pool[] is a copy of Node, which holds links
-- expect: E023 parts:2 Link pool[] is a copy of Node, which holds links
-- expect: E023 parts:4 Link pool[] is a copy of Node, which holds links
-- expect: E023 parts:5 Link pool[] is a copy of Node, which holds links
-- expect: E023 parts:6 Link the value.a is a copy of Node, which holds links
-- expect: E023 parts:8 Link t.left is read from a copy
-- expect: E023 parts:9 Link e.left is read from a copy
-- expect: E023 parts:11 Link x.left is read from a copy
-- expect: E023 sends:2 Link the message is a copy of Node, which holds links
-- expect: E023 sends:3 Link pool[] is a copy of Node, which holds links
-- expect: E023 sends:4 Link the program argument is a copy of Node, which holds links
-- expect: E023 choices:1 Link the value.left is read from a copy
-- expect: E023 choices:3 Link q.left is read from a copy
-- expect: E023 choices:5 Link m.right is read from a copy
-- expect: E023 choices:7 Link b.right is read from a copy
-- expect: E023 refs:3 Link r.left is read from a copy
-- expect: E023 refs:4 Link n is a copy of Node, which holds links
-- expect: E023 refs:6 Link v[].left is read from a copy
-- expect: E023 refs:7 Link a is a copy of arr 2 Node, which holds links
-- expect: E023 blocks:1 Link it.left is read from a copy
-- expect: E023 genericblock:1 Link it.left is read from a copy
-- expect: E023 namedblock:1 Link n.left is read from a copy
-- expect: E023 nestedblock:1 Link it.left is read from a copy
-- expect: E026 borrowedblock:1 Stacks opt str cannot hold slices; use a rec, an opt of a rec, an arr n T or a buffer
-- expect: E023 rd:1 Link t.nodes[].left is read from a copy
-- expect: E023 under:2 Link x.nodes[].left is read from a copy
-- expect: E023 under:3 Link f.t.nodes is a copy of buffer Node, which holds links
-- expect: E023 under:4 Link f.t.nodes is a copy of buffer Node, which holds links
-- expect: E023 under:5 Link f.t.nodes is a copy of buffer Node, which holds links
-- expect: E023 retarget:3 Link r.left is read from a copy
-- expect: E023 armref:3 Link x.left is read from a copy
-- expect: E023 copies:2 Link y[].left is read from a copy
-- expect: E023 copyjoin:3 Link y.nodes[].left is read from a copy
-- expect: E023 copychoice:5 Link p is a copy of arr opt link int, which holds links
-- expect: E023 g:3 Link a link into gns in the value built aside for gns[], which its copy would break
-- expect: E023 g:8 Link a link into other is stored in gns[]
-- A link target must be in the same array or pool as the link (lang.md
-- 2): a reference into another buffer is refused. Decision: a link is an
-- offset from its own field, so a value that holds links is read and
-- written in place; a copy of it, by for, let, copy, an arm, a parameter
-- (a block's too), or an if, a match or a block that copies a part, is
-- pinned: its links are not read, it is not stored, pushed, sent or
-- returned, and no reference to it is given to a parameter; and a
-- construction with a link into a pool is only stored into that pool. A
-- part of a value, a field or an element, that holds links is not copied
-- where it goes (first to sends): its links may point outside it. A whole
-- value's point into itself, so it is (push other n), and a part without
-- links is no copy of links (keys). A part's links under a buffer or an
-- arr are its links too: through a parameter's copy (rd), a part of a
-- copy (under:2), and a part copied into a construction, an assignment
-- or a parameter that pins nothing (under:3 to 5). A reference into a
-- copy keeps the pin, pushed onto it (retarget) or bound by an arm
-- (armref); of two results, a reference to the pool itself takes none
-- (tworefs). A copy's links under a buffer are its own too, through a
-- reference that may reach a part (copies), or either of two roots
-- (copyjoin), and a copy of a whole binding keeps them (copywhole).
-- Over a global holding handles a construction takes no link into the
-- global, since its value is built aside and copied (lang.md 2, "The
-- order of evaluation"): the link is assigned after (g:3); one into
-- another pool is refused as anywhere (g:8).
type Node = rec key int, left opt link Node, right opt link Node
fn f = {
  var pool = buffer Node
  var other = buffer Node
  let a = push pool Node { 1, None, None }
  let b = push other Node { 2, None, None }
  a.left = b
  let c = push pool Node { 3, None, None }
  a.right = c
  for node in pool { let _ = node.left; }
  let n = copy a
  let _ = n.left
  push other n
  let _ = Node { 4, c, None }
}
type Pair = rec a Node, k int
fn first pool view Node -> Node = pool[0]
fn two pool view Node -> Node, int = { pool[0], 1; }
fn nested y Node = {
  let _ = encode (Some ({ 1, Some ({ y, 1 }) }))
  let fresh, held = { Node { 0, None, None }, Some ({ y, 1 }) }
  let _ = encode fresh
  let _ = encode held
  let n, _ = if y.key == 0 then try held else { Node { 1, None, None }, 1 }
  let _ = n.left
}
fn nestedref pool view Node = {
  var n = pool[0]
  let _, held = { 0, Some ({ ref n, 1 }) }
  let r, _ = try held
  let _ = r.left
}
fn nestedcopy pool view Node = {
  var n = pool[0]
  var held = Some ({ ref n, 1 })
  let q = ref held
  let heldtwo = copy q
  let r, _ = try heldtwo
  let _ = r.left
  let other, _ = try (copy q)
  let _ = other.left
}
fn savedref pool view Node = {
  var n = pool[0]
  var saved = Some (ref n)
  let p = ref saved
  let r = try (copy p)
  let _ = r.left
}
fn storedpair pool view Node = {
  let held = Some ({ pool[0], ref pool[1] })
  let _, r = try held
  let _ = r.left
}
fn wrappedref pool view Node = {
  var n = pool[0]
  let held = Some ({ 1, Some (Some (ref n)) })
  let _, r = try held
  let v = try (try r)
  let _ = v.left
}
fn mk -> Pair = Pair { Node { 1, None, None }, 2 }
fn mkb -> buffer Node = buffer Node
fn parts pool view Node, other ref buffer Node = {
  push other pool[0]
  other[0] = pool[1]
  var n = Node { 1, None, None }
  n = pool[0]
  let _ = Pair { pool[0], 1 }
  push other (mk ()).a
  let t = (mk ()).a
  let _ = t.left
  for e in mkb () { let _ = e.left; }
  let o = Some pool[0]
  if let x = o then { let _ = x.left; }
  push other n
}
fn worker n Node = print n.key "\n"
fn sends pool view Node = {
  let w, _ = channel Node 1
  try send w pool[0]
  let _ = try spawn cell worker pool[0]
  let _ = try spawn prog worker pool[0]
}
fn choices pool view Node, c bool, k opt int = {
  if (if c then pool[0] else pool[1]).left then print "x"
  let q = if c then pool[0] else pool[1]
  let _ = q.left
  let m = match k { Some _ => pool[0]; None => pool[1]; }
  let _ = m.right
  let b = { pool[1]; }
  let _ = b.right
}
fn keyof p ref Node -> int = p.key
fn refs pool view Node, a arr 2 Node = {
  var n = pool[0]
  let r = ref n
  let _ = r.left
  let _ = keyof n
  let v = a[0..1]
  let _ = v[0].left
  let _ = first a
}
fn each pool view Node, f (fn Node) = f pool[0]
fn blocks pool view Node = each pool { let _ = it.left; }
fn visit pool arr T, f (fn T) = f pool[0]
fn genericblock pool arr Node = visit pool { let _ = it.left; }
fn namedblock pool arr Node = visit pool { n => let _ = n.left; }
fn ignore x T, f (fn opt opt T) = {}
fn nestedblock = ignore (Node { 1, None, None }) { let _ = (try (try it)).left; }
fn borrowedblock = ignore "x" { if it then print "yes"; }
fn keys a arr 2 Node, c bool -> int = {
  let n = a[0]
  n.key + a[1].key + (if c then a[0] else a[1]).key
}
type Tree = rec head Node, nodes buffer Node
type Fo = rec extra Node, t Tree
type Big = rec p Node, nodes buffer Node
fn rd t Tree -> int = if let l = t.nodes[0].left then l.key else 0
fn total v buffer Node -> int = v.len
fn under f ref Fo, g ref Fo, c bool = {
  var x = f.t
  let _ = if let l = x.nodes[0].left then l.key else 0
  let _ = Big { Node { 1, None, None }, f.t.nodes }
  g.t.nodes = f.t.nodes
  let _ = total f.t.nodes
}
type Two = rec a buffer 4 Node, b Node
fn retarget w ref Two = {
  var c = w.a
  var r = push c Node { 2, None, None }
  let _ = r.left
  r = ref c[0]
}
fn armref w ref Pair = {
  var c = w.a
  let o = Some (ref c)
  match o { Some x => { let _ = x.left; }; None => print "none"; }
}
fn tworefs pool ref buffer Node = {
  let r, n = { ref pool[1], pool[0]; }
  let _ = r.left
  let _ = n.key
}
fn copies v ref buffer Node -> int = { let y = copy v; if let l = y[0].left then l.key else 0; }
fn copywhole -> int = {
  var pool = buffer Node
  let a = push pool Node { 1, None, None }
  a.left = push pool Node { 2, None, None }
  let y = copy ref pool
  if let l = y[0].left then l.key else 0
}
type Holder = rec head int, nodes buffer Node
type Outer = rec n Node, t Holder
fn copyjoin c bool, w ref Outer -> int = {
  var t = Holder { 1, buffer Node }
  let y = copy (if c then ref t else ref w.t)
  if let l = y.nodes[0].left then l.key else 0
}
fn copychoice c bool, d bool, xs arr opt link int = {
  var y = xs
  var z = xs
  var h = if c then Some (ref y) else Some (ref z)
  let p = if d then ref y else try (copy ref h)
  let _ = encode (copy p)
}
type Hn = rec key int, nx opt link Hn, name str, m opt cap Memory
global gns buffer Hn
fn g = {
  push gns Hn { 1, None, "one", None }
  push gns Hn { 2, None, "two", None }
  gns[0] = Hn { 3, Some (ref gns[1]), "three", try memcreate 4096 }
  gns[0] = Hn { 3, None, "three", try memcreate 4096 }
  gns[0].nx = Some (ref gns[1])
  var other = buffer Hn
  push other Hn { 4, None, "four", None }
  gns[1] = Hn { 5, Some (ref other[0]), "five", None }
}
