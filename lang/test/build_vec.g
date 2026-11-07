-- expect: ok
-- run: 5000 12497500 1 4999
-- run: 3 0 2 1
-- run: 2 1 30
-- run: 7 1 2
-- run: 2
-- A vec on its data stack (lang.md 3, docs/lang_plan.md A5): pushed past
-- a page, its length and elements read back, for over a vec and over a
-- range, push returning a reference that writes the new element, a vec
-- of records, a vec returned from a function and copied into the
-- caller's binding, a vec parameter copied in and copied again into a var
-- the callee grows, which does not reach the caller, a block's vec on a
-- stack a later local reuses, and a vec global.
type Item = rec id int, w float;
global log vec int;
fn fill n int -> vec int = { var xs = vec int; for i in 0..n { push xs i; }; xs; };
fn total xs view int -> int = { var s = 0; for x in xs { s = s + x; }; s; };
fn grow xs vec int -> int = { var ys = xs; push ys 100; ys.len; };
fn main = {
  let xs = fill 5000;
  print xs.len " " (total xs) " " xs[1] " " xs[4999] "\n";
  var items = vec Item;
  push items Item { 0, 0 };
  let r = push items Item { 1, 0.5 };
  r.id = 2;
  push items Item { 1, 0 };
  var n = 0;
  for it in items { n = n + it.id; };
  print items.len " " items[0].id " " items[1].id " " items[2].id "\n";
  var ys = vec int;
  push ys 1;
  push ys 2;
  let m = grow ys;
  print ys.len " " ys[0] " " (total ys * 10) "\n";
  { var zs = vec int; for i in 0..7 { push zs i; }; print zs.len " "; };
  var ws = vec int;
  push ws 1;
  push ws 2;
  print ws[0] " " ws[1] "\n";
  push log 5;
  push log 6;
  print log.len "\n";
  assert m == 3;
  exit 0;
};
