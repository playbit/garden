-- lang/lib/prelude.g: the library every program has (docs/lang_plan.md 2).
-- The compiler reads it after the program for check and build, so its
-- names are the program's and a program may call them; print expands to
-- printint, printuint, printfloat and printbool by the argument's type,
-- widened in the emitted C (lang/ccall.c). Nothing here needs a data
-- stack: a digit buffer is a fix, and a string literal indexed is the
-- digit table. Decision: a float prints with six decimals, trailing zeros
-- trimmed to one, when its magnitude is below 9e12, its integer part
-- alone below 9e18, and as "big" beyond that; "nan" for a NaN.
fn digit d int -> byte = "0123456789"[d];
fn printint n int = {
  var buf = fix 20 byte;
  var i = 20;
  var m = n;
  if n < 0 then write "-";
  loop {
    let d = m % 10;
    i = i - 1;
    buf[i] = digit (if d < 0 then -d else d);
    m = m / 10;
    if m == 0 then break;
  };
  write buf[i..20];
};
-- A u64 digit is not an int, so it is matched rather than indexed.
fn udigit d u64 -> byte = if d == 0 then 48 else if d == 1 then 49 else if d == 2 then 50 else if d == 3 then 51 else if d == 4 then 52 else if d == 5 then 53 else if d == 6 then 54 else if d == 7 then 55 else if d == 8 then 56 else 57;
fn printuint n u64 = {
  var buf = fix 20 byte;
  var i = 20;
  var m = n;
  loop { i = i - 1; buf[i] = udigit (m % 10); m = m / 10; if m == 0 then break; };
  write buf[i..20];
};
fn printbool b bool = if b then write "true" else write "false";
-- The six decimals of a float below 9e12: the scaled integer's low digits,
-- zero-padded, trailing zeros trimmed to one.
fn printfrac scaled int = {
  var buf = fix 6 byte;
  var f = scaled % 1000000;
  var i = 6;
  loop { i = i - 1; buf[i] = digit (f % 10); f = f / 10; if i == 0 then break; };
  var n = 6;
  while n > 1 && buf[n - 1] == 48 { n = n - 1; };
  write ".";
  write buf[0..n];
};
fn printfloat x float = {
  if x != x then { write "nan"; return; };
  var y = x;
  if y < 0 then { write "-"; y = -y; };
  if y < 9000000000000 then {
    let scaled = trunc (y * 1000000);
    printint (scaled / 1000000);
    printfrac scaled;
    return;
  };
  if y < 9000000000000000000 then { printint (trunc y); return; };
  write "big";
};
