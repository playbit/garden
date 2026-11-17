-- expect: ok
-- run: 0 0 0.0 false 0 0 0 0 0 0.0 7 0
-- run: 0 0 0.0
-- run: 6 0
-- run: 9 0
-- run: 2.0 0.0
-- A named construction may leave out a field whose type has a zero value,
-- which the field gets (lang.md 2, "Expressions and statements", and 3;
-- docs/lang_plan.md A6d): every kind of zero in one rec, a rec whose last
-- field is an arr, a buffer and a packed enum, "Fixed { }" naming nothing, a
-- construction assigned over the place it reads from, one pushed in place
-- and a variant built by name.
type Node = rec id int, next opt link Node;
type Shape = enum Circle r float | Rect w float, h float | Dot;
type Tag = enum Idle | Busy n int;
type Fixed = rec
  a int,
  b byte,
  c float,
  d bool,
  e opt int,
  f opt link Node,
  g arr 3 int,
  h buffer 8 byte,
  i Tag,
  j Shape,
  k i32,
  l Node;
type Text = rec id int, s arr byte;
type Items = rec id int, xs buffer int;
type Packed = rec id int, p packed Shape;
fn main = {
  let f = Fixed { k = 7 };
  print f.a " " f.b " " f.c " " f.d " " (if f.e then 1 else 0) " " (if f.f then 1 else 0) " " f.g[2] " " f.h.len " " (match f.i { Idle => 0; Busy n => n; }) " " (match f.j { Circle r => r; Rect w h => w + h; Dot => 1; }) " " f.k " " f.l.id "\n";
  let t = Text { id = 1 };
  let it = Items { id = 2 };
  let p = Packed { id = 3 };
  print t.s.len " " it.xs.len " " (match p.p { Circle r => r; Rect w h => w; Dot => 9; }) "\n";
  var x = Fixed { a = 5, k = 6 };
  x = Fixed { a = int x.k };
  print x.a " " x.k "\n";
  var v = buffer Fixed;
  push v (Fixed { b = 9 });
  print v[0].b " " v[0].a "\n";
  let s = Rect { w = 2 };
  let z = Fixed { };
  print (match s { Rect w h => w + h; Circle r => r; Dot => 0; }) " " z.c "\n";
  exit 0;
};
