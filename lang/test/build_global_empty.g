-- expect: ok
-- run: 1 0 0 1
-- A global whose initializer is the empty value of its own type, fix n T or
-- bound n T, is cleared where the initializer runs (lang/emit.c,
-- emit_globals): after an earlier global's initializer wrote into it, and
-- a global of an opt of it is Some.
fn setup k int -> int = {
  a[0] = 7;
  push b 5;
  k;
};
global n int = setup 1;
global a fix 4 int = fix 4 int;
global b bound 4 int = bound 4 int;
global o opt fix 4 int = fix 4 int;
fn main = {
  print n " " a[0] " " b.len " " (if o then 1 else 0) "\n";
  exit 0;
};
