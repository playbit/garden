-- expect: E008 f:1 Type expected int, got float
-- expect: E008 g:1 Type expected bool or opt, got int
-- expect: E008 h:1 Type try takes a bool or opt, got int
-- expect: E008 k:3 Type + on ref int
-- expect: E008 m:1 Type print is a statement
-- expect: E008 m:1 Type p has no value
-- expect: E008 n:3 Type expected int, got ref int
-- expect: E008 p:1 Type expected no value, got int
-- expect: E008 q:1 Type match on int
-- expect: E008 r:1 Type no field w in int
-- Type mismatches: a reference is not its value (copy is), print is a
-- statement, a function without a result returns none.
fn f x float -> int = x;
fn g x int -> int = if x then 1 else 2;
fn h x int -> int = try x;
fn k = { var x = 1; let r = ref x; let y = r + 1; };
fn m -> int = { let p = print 1; 0; };
fn n -> int = { var x = 1; let r = ref x; r; };
fn p = { return 1; };
fn q x int -> int = match x { Some y => y; };
fn r x int -> int = x.w;
