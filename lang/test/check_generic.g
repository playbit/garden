-- expect: ok
-- build: E027 main:1 Growable vec int (A5)
-- build: E027 main:2 Growable push (A5)
-- build: E027 main:3 Growable push (A5)
-- build: E027 main:4 Growable vec int (A5)
-- build: E027 filter:1 Growable vec int (A5)
-- build: E027 filter:2 Growable push (A5)
-- build: E027 main:5 Growable vec int (A5)
-- build: E027 main:6 Growable vec float (A5)
-- build: E027 main:7 Growable push (A5)
-- build: E027 main:8 Growable vec float (A5)
-- build: E027 filter:1 Growable vec float (A5)
-- build: E027 main:9 Growable vec float (A5)
-- build: E027 main:10 Growable vec int (A5)
-- build: E027 each:1 Growable vec int (A5)
-- build: E027 main:11 Growable vec int (A5)
-- build: E027 main:12 Growable arr byte (A5)
-- build: E027 main:13 Growable vec int (A5)
-- build: E027 main:13 Growable vec float (A5)
-- build: E027 second:0 Growable arr byte (A5)
-- Generic parameters and trailing blocks (lang.md 2, "Definitions"): an
-- untyped parameter and a single-letter type are variables bound at each
-- use, a generic is checked once per distinct use, a block is a function
-- value typed by the fn parameter it fills, "it" is its one parameter when
-- it names none, and return from leaves the enclosing definition.
fn filter xs view T, keep (fn T -> bool) -> vec T = {
  var out = vec T;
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
  var xs = vec int;
  push xs 1;
  push xs 2;
  let pos = filter xs { it > 0; };
  let sum = fold xs 0 { a b => a + b; };
  var fs = vec float;
  push fs 1;
  let big = filter fs { it > 0.5; };
  let total = fold fs 0 { a b => a + b; };
  each xs { print it "\n"; };
  let found = find xs 2;
  let n = second "text" 3;
  print pos.len " " sum " " big.len " " total " " found " " n "\n";
  exit 0;
};
