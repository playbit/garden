-- expect: ok
-- run: 4096 0 8192 3 3 0
-- An opt field is narrowed by the condition that tests it, as a let or a
-- parameter named bare is (lang.md 2), when it is reached from a let or a
-- parameter through no reference, so that nothing can change it in the
-- branch. A handle in it is then used in place, map n.mine, while the
-- record goes on holding it and drops it with its binding: how a message
-- that carries a capability only sometimes is read (cell/gpu.h, struct
-- gpu_note). A chain of fields narrows the same way, after assert too,
-- and an opt of a variable-size value, of a view or of a ref reads as the
-- value.
type Note = rec kind u32, mine opt cap Memory, theirs opt cap Memory;
type Outer = rec n Note, k int;
type Named = rec id int, name opt arr byte;
type Box = rec k int;
type Refs = rec v opt view byte, r opt ref Box;
fn size n Note -> int = if n.mine then { let b = try map n.mine; b.len; } else 0;
fn theirs o Outer -> int = { assert o.n.theirs; let b = try map o.n.theirs; b.len; };
fn named x Named -> int = if x.name then x.name.len else 0;
fn refs x Refs -> int = if x.v then (if x.r then x.v.len + x.r.k else 0) else 0;
fn main = {
  let n = Note { 1, memcreate 4096, None };
  let none = Note { 2, None, None };
  print (size n) " " (size none) " ";
  let o = Outer { Note { 3, None, memcreate 8192 }, 4 };
  print (theirs o) " " (named Named { 1, Some (copy "abc") });
  let text = copy "abc";
  var box = Box { 1 };
  print " " (refs Refs { Some text[0..2], Some (ref box) }) " " (refs Refs { Some text[0..3], None }) "\n";
  exit 0;
};
