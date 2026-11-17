-- expect: ok
-- stacks: stacks 0
-- stacks: fn main none
-- A string literal is a str in static data (lang.md 3, "Slices"), so
-- binding it takes no data stack, nor does binding it again: it was an
-- arr byte copied onto each binding's.
fn main = {
  let s = "hello";
  let t = s;
  print s " " t "\n";
};
