-- expect: ok
-- stacks: stacks 4
-- stacks: fn mkarr none
-- stacks: fn mkbuf 3..3 v=3
-- stacks: fn two 3..3 b=3
-- stacks: fn tie 0..2 tmp=0 b=1 tmp=2
-- stacks: fn wide 0..2 t=0 tmp=1 tmp=2
-- stacks: fn main none
-- run: 1 99
-- run: 5 99
-- A value of a scope that ends holds the data stack of the binding it
-- lies in or is rooted in until the statement ends (lang.md 2, "Binding
-- and references"), so the argument after it, a temporary, takes
-- another: in tie b's, which the arm's branch joins with a reference
-- into a temporary of the scrutinee, of the statement and of b's rank;
-- in wide t's, which the block's view may be though the join kept the
-- deeper temporary of the inner branch.
type Item = rec id int, w float;
type Pair = enum Both v view Item, b buffer Item | Neither;
global gfa arr 4 Item;
fn mkarr -> arr 4 Item = gfa;
fn mkbuf n int -> buffer Item = { var v = buffer Item; push v Item { n, 0 }; v; };
fn two a view Item, b buffer Item = { print a[0].id " " b[0].id "\n"; };
fn tie c bool = two (match (Both { v = (mkarr ())[0..1], b = mkbuf 1 }) {
  Both v b => if c then v else b[0..1];
  Neither => gfa[0..0];
}) (mkbuf 99);
fn wide c bool, d bool = two (if c then {
  var t = mkbuf 5;
  if d then (mkbuf 1)[0..1] else t[0..1];
} else gfa[0..1]) (mkbuf 99);
fn main = { tie false; wide true false; exit 0; };
