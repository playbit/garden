-- expect: same
-- Statements (lang.md 2): let, var, assignment, if, if let, loops, match,
-- return, return from, assert, panic, print, and then-branches that are
-- statements.
fn bindings f int -> int = {
  let x = 1;
  var y = 2;
  let a, b = f;
  y = x;
  y.f = x;
  y[0] = x;
  var r = ref y;
  r = ref x;
  x;
};
fn branches c bool, d bool -> int = {
  if c then 1;
  if c then 1 else 2;
  if c then { f (); } else { g (); };
  if c then x = 1 else y = 2;
  if c then return;
  if c then return 1 else return 2;
  if c then break else continue;
  if c then if d then 1 else 2;
  if c then (if d then 1) else 2;
  if c then let x = 1;
  if let x = f () then x else 0;
  if let x = f () then (if d then x) else 0;
  if c then return from outer else return 1 from outer;
  0;
};
fn loops xs view int -> int = {
  for x in xs { f x; };
  for i in 0..n { nop (); };
  for v in ch { };
  loop { break; };
  while c { continue; };
  0;
};
fn matches s Shape -> float = match s { Circle r => 3.14 * r * r; Rect w h => w * h; Dot => 0; };
fn opts o opt int -> int = match o { Some x => x; None => 0; };
fn empty s Shape -> int = match s { };
fn checks c bool -> int = { assert c; panic "message"; print "n = " n "\n"; return 1; };
fn two a int, b int -> int, int = a / b, a % b;
fn twice a int, b int -> int, int = { if a > b then return a, b; b, a; };
fn outer -> int = { inner { return 1 from outer; }; 0; };
