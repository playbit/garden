-- expect: E009 a:1 Arity Refs needs field r: ref int has no zero value
-- expect: E009 a:1 Arity Refs needs field v: view byte has no zero value
-- expect: E009 a:1 Arity Refs needs field tx: wchan int has no zero value
-- expect: E009 a:1 Arity Refs needs field l: link Node has no zero value
-- expect: E009 a:1 Arity Refs needs field w: Wrap has no zero value
-- expect: E009 b:1 Arity Item takes 2 fields, got 1
-- expect: E009 c:1 Arity arr 2 Refs has no zero value
-- A named construction leaves out only a field whose type has a zero value
-- (lang.md 2 and 3): a ref, a view, a handle, a bare link and a rec holding
-- one must be named; a positional construction still gives every field.
-- The empty value of an arr n T is its elements' zeros, which a rec holding one
-- of them does not have.
type Node = rec id int;
type Wrap = rec t task int;
type Refs = rec
  n int,
  r ref int,
  v view byte,
  tx wchan int,
  l link Node,
  w Wrap;
type Item = rec id int, w float;
fn a -> Refs = Refs { n = 1 };
fn b -> Item = Item { 1 };
fn c = { let f = arr 2 Refs; };
