-- expect: ok
-- Generic parameters and trailing blocks (lang.md 2, "Definitions"): an
-- untyped parameter and a single-letter type are variables bound at each
-- use, a generic is checked once per distinct use, a block is a function
-- value typed by the fn parameter it fills, "it" is its one parameter when
-- it names none, and return from leaves the enclosing definition.
fn filter xs view T, keep (fn T -> bool) -> buffer T = {
  var out = buffer T;
  for x in xs { if keep x then push out x; };
  out;
};
fn fold xs view T, z T, f (fn T, T -> T) -> T = { var acc = z; for x in xs { acc = f acc x; }; acc; };
fn each xs, f (fn int) = { for x in xs { f x; }; };
fn second x, y int -> int = y;
fn find xs view int, key int -> int = {
  each xs { if it == key then return it from find; };
  -1;
};
fn main = {
  var xs = buffer int;
  push xs 1;
  push xs 2;
  let pos = filter xs { it > 0; };
  let sum = fold xs 0 { a b => a + b; };
  var fs = buffer float;
  push fs 1;
  let big = filter fs { it > 0.5; };
  let total = fold fs 0 { a b => a + b; };
  each xs { print it "\n"; };
  let found = find xs 2;
  let n = second "text" 3;
  print pos.len " " sum " " big.len " " total " " found " " n "\n";
  exit 0;
};
