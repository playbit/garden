-- tests.sized: persistent roots sized at construction (docs/lang.md 3,
-- "Persistent roots"; docs/lang_plan.md A8b): an arr, a packed enum and an
-- enum one of whose variants holds an arr, each an object of its own, and
-- a fixed-size root beside them, an entry of the table, all four committed
-- by one statement in one transaction. Every start prints what the last
-- one committed, then builds each root anew at another size, every
-- assignment a new value at its object's base, and commits.
-- run: sized: boot 0 left 0 squares, the last 0, a shape of area 0.0 and the label of length 0
-- run: sized: boot 1 committed 1000 squares
-- run: sized: boot 1 left 1000 squares, the last 998001, a shape of area 3.14 and the label boot, on the next boot
-- run: sized: boot 2 committed 2000 squares

type Shape = enum Dot | Circle r float | Rect w float, h float;
type Label = enum Num n int | Str s arr byte;

persist boots int;
persist squares arr int;
persist shape packed Shape;
persist label Label;

fn area -> float = match shape { Dot => 0; Circle r => 3.14 * r * r; Rect w h => w * h; };

fn main = {
  let last = if squares.len > 0 then squares[squares.len - 1] else 0;
  print "sized: boot " boots " left " squares.len " squares, the last " last ", a shape of area " (area ()) " and ";
  match label { Num n => print "the label of length " n "\n"; Str s => print "the label " s "\n"; };
  boots = boots + 1;
  var xs = buffer int;
  let n = boots * 1000;
  for i in 0..n { push xs (i * i); };
  squares = copy xs[0..xs.len];
  if boots % 2 == 1 then shape = Circle { 1 } else shape = Rect { 2, 3 };
  if boots % 2 == 1 then label = Str { copy "boot" } else label = Num { boots };
  commit boots squares shape label;
  print "sized: boot " boots " committed " squares.len " squares\n";
};
