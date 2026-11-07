-- expect: ok
-- run: 3 0 2
-- run: 3 c 2 ab 0 1
-- trim (lang.md 2, 3): a vec emptied, its pages given back, then grown
-- again; a bound pushed, read, sliced, emptied and pushed again; a vec
-- reached through a reference parameter trimmed.
fn reset xs ref vec int = { trim xs; push xs 9; };
fn main = {
  var xs = vec int;
  push xs 1;
  push xs 2;
  push xs 3;
  let n = xs.len;
  trim xs;
  let m = xs.len;
  push xs 4;
  push xs 5;
  print n " " m " " xs.len "\n";
  var b = bound 4 byte;
  push b 97;
  push b 98;
  push b 99;
  { let v = b[0..2]; print b.len " " b[2..3] " " v.len " " v " "; };
  trim b;
  print b.len " ";
  push b 100;
  print b.len "\n";
  reset xs;
  assert xs.len == 1 && xs[0] == 9;
  exit 0;
};
