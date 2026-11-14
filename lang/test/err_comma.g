-- expect: E008 taken:1 Type value 1 of 2 has no value: a call's arguments are separated by spaces
-- expect: E008 taken:1 Type value 1 of 2 has no value: a call's arguments are separated by spaces
-- expect: E008 panics:1 Type value 1 of 2 has no value
-- expect: E013 main:3 Discarded commit a, b: the comma ends the call; write commit a b
-- expect: E013 main:4 Discarded print "a = " a, b: the comma ends the call; write print "a = " a b
-- expect: E013 main:5 Discarded the values after a comma: a call's arguments are separated by spaces, statements by ";"
-- expect: E013 main:7 Discarded the values after a comma: a call's arguments are separated by spaces, statements by ";"
-- expect: E013 main:8 Discarded commit a, b: the comma ends the call; write commit a b
-- expect: E013 main:9 Discarded commit a, b: the comma ends the call; write commit a b
-- Values "a, b" where a statement is and nothing takes them are refused,
-- since a comma there reads as one between arguments and is none: commit
-- a, b would commit a and throw b away. For commit and print, which take
-- any number of arguments, the line gives the call without the commas;
-- elsewhere, as for drop, which takes one, and for a value of more than a
-- token, the rule. A function's two results are "a, b" too, and check
-- (two, three); values that are taken hold a value each, which a call of
-- none does not (taken, in both branches), nor a block that panics (panics).
persist a int;
persist b int;
fn two x int -> int, int = { let y = x + 1; x, y; };
fn three x int -> int, int = if x > 0 then { x, 1; } else { 0, x; };
fn note x int = { print x; };
fn taken = { let u, v = if a > 0 then { note a, b; } else { note b, a; }; print v; };
fn panics x int -> int, int = if x > 0 then { { panic "no"; }, 1; } else { 0, x; };
fn main = {
  let p, q = two 1;
  let r, s = three p;
  commit a, b;
  print "a = " a, b;
  print "a = ", a + 1;
  let tx, rx = channel int;
  drop tx, rx;
  if q == r then { commit a, b; };
  commit a, b;
};
