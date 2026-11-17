-- expect: ok
-- suspends: fn sum
-- suspends: fn main
-- suspends: block main:6
-- suspends: fn each {main:6}
-- run: suspends: 9
-- The suspension report (lang.md 4 and 5): a function suspends when it
-- holds a suspension point or calls one that does, a block passed to it
-- included; nothing in a signature says so, and check says it. A send on
-- a buffered channel with room never parks, and is a suspension point. A
-- root go starts would end its line with its stack need (build_vchan.g).
fn each xs view int, body (fn int) = { for x in xs { body x; }; };
fn sum ch rchan int, n int -> int = { var s = 0; for i in 0..n { s = s + try recv ch; }; s; };
fn main = {
  let tx, rx = channel int 4;
  var xs = arr 3 int;
  xs[0] = 1;
  xs[1] = 2;
  xs[2] = 3;
  each xs { try send tx (it + 1); };
  print "suspends: " (sum rx 3) "\n";
  exit 0;
};
