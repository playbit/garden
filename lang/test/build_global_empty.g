-- expect: ok
-- run: 1 0 0 1
-- A global whose initializer is the empty value of its own type, arr n T or
-- buffer n T, is cleared where the initializer runs (lang/emit.c,
-- emit_globals): after an earlier global's initializer wrote into it, and
-- a global of an opt of it is Some.
fn setup k int -> int = {
  a[0] = 7;
  push b 5;
  k;
};
global n int = setup 1;
global a arr 4 int = arr 4 int;
global b buffer 4 int = buffer 4 int;
global o opt arr 4 int = arr 4 int;
fn main = {
  print n " " a[0] " " b.len " " (if o then 1 else 0) "\n";
  exit 0;
};
