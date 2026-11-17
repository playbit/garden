-- expect: E014 poke:1 Immutable an element of a slice, which is read-only
-- expect: E014 point:1 Immutable an element of a slice, which is read-only
-- expect: E014 hello:2 Immutable an element of a slice, which is read-only
-- expect: E014 grab:1 Immutable an element of a slice, which is read-only
-- expect: E014 fill:1 Immutable an element of a slice, which is read-only
-- expect: E008 widen:1 Type expected view byte, got str
-- expect: E014 retarget:2 Immutable s is a let reference
-- expect: E008 keep:1 Type expected arr byte, got str
-- A slice is read-only (lang.md 3, "Slices"): an element written, a field
-- of one written, a literal's element written, a reference taken of one
-- or one given to a ref parameter, a slice given where a view is, which
-- is written through, a let slice retargeted, and a slice where an arr
-- is, which copy makes.
type Point = rec x int, y int;
fn poke s str = { s[0] = 1; };
fn point ps slice Point = { ps[0].x = 1; };
fn hello = {
  var a = "hello";
  a[0] = 72;
};
fn grab s str = { let r = ref s[0]; };
fn bump b ref byte = { b = 1; };
fn fill s str = { bump s[0]; };
fn widen s str -> view byte = s;
fn retarget = {
  let s = "a";
  s = "b";
};
fn keep s str -> arr byte = s;
