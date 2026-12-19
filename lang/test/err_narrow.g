-- expect: E008 walk:4 Type expected ref Node, got opt ref Node
-- expect: E008 later:3 Type expected cap Memory, got opt cap Memory
-- expect: E008 mutable:2 Type expected cap Memory, got opt cap Memory
-- expect: E008 through:1 Type expected cap Memory, got opt cap Memory
-- expect: E008 twice:1 Type expected opt opt int, got opt int
-- expect: E008 other:2 Type + on opt int
-- expect: E038 conditional:1 Unused y
-- expect: E007 conditional:2 Unresolved y (pending)
-- Narrowing holds in the branch it guards, not after it (lang.md 2), for
-- a field as for a name; and a field is narrowed only when it is reached
-- from a let or a parameter through no reference, not in a var, which
-- the branch could assign, nor through a ref, which a callee could; and
-- not when its value is an opt itself, which if let takes.
type Node = rec key int, left opt link Node, right opt link Node
fn walk pool ref buffer Node = { var cur = ref pool[0]; let next = cur.left; if next then cur = next; cur = next; }
type Note = rec kind u32, mine opt cap Memory
fn later = { let n = Note { 1, memcreate 4096 }; if n.mine then print "x\n"; let _ = try map n.mine; }
fn mutable = { var n = Note { 1, memcreate 4096 }; if n.mine then { let _ = try map n.mine; }; }
fn through n ref Note -> int = if n.mine then (try map n.mine).len else 0
type Twice = rec v opt opt int
fn twice r Twice -> opt int = if r.v then r.v else None
fn other x opt int = { if true then { } else assert x; let _ = x + 1 }
fn conditional x bool = { if x then { } else let y = 1; let _ = y + 1 }
