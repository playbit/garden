-- expect: ok
-- run: sums 6 9 3 5
-- run: a literal, literal, lITERAL 7 hello 5
-- run: bytes 104 9 101
-- run: short ab a b 2
-- run: pair two 32
-- A slice (lang.md 3, "Slices"; docs/lang_plan.md A12), as a local, a
-- parameter and a result: a borrow of 16 bytes, read and never written
-- through. An arr, a buffer and a view are borrowed as one where one is
-- expected; a range of a slice is a slice; len, an index and for read
-- it; copy gives an arr to write. A string literal is a str in static
-- data, bound with no data stack, and so is a constant of one. A range
-- of a short slice, its elements in its 16 bytes, is a copy of them,
-- which outlives the local it was taken of. Two results of a call, a
-- ref arr byte among them, are returned as a str and an int, a part at a
-- time.
const GREETING str = "hello, slices";
fn sum xs slice int -> int = {
  var t = 0;
  for x in xs { t = t + x; };
  t;
};
fn tail s str -> str = s[2..s.len];
fn second s str -> byte = s[1];
fn pair s str -> str = s[0..2];
fn main = {
  var a = arr 3 int;
  a[0] = 1;
  a[1] = 2;
  a[2] = 3;
  var b = buffer int;
  push b 4;
  push b 5;
  let w = a[0..2];
  print "sums " (sum a) " " (sum b) " " (sum w) " " (sum (middle a)) "\n";
  let s = "a literal";
  let t = tail s;
  var c = copy t;
  for i in 1..c.len { c[i] = c[i] - 32; };
  print s ", " t ", " c " " t.len " " GREETING[0..5] " " (copy GREETING[0..5]).len "\n";
  print "bytes " GREETING[0] " " s.len " " (second GREETING) "\n";
  var u = buffer byte;
  push u 97;
  push u 98;
  let short = pair u;
  let first = short[0..1];
  print "short " short " " first " " (copy short[1..2]) " " short.len "\n";
  var whole = copy "two results, the first converted";
  let p, n = borrowpair whole;
  print "pair " p[0..3] " " n "\n";
};
fn middle xs slice int -> slice int = xs[1..3];
fn both x ref arr byte -> ref arr byte, int = x, x.len;
fn borrowpair x ref arr byte -> str, int = both x;
