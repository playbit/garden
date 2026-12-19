-- expect: E037 assign:2 Deprecated User.age is read and never written
-- expect: E037 reference:2 Deprecated User.age is read and never written
-- expect: E037 argument:2 Deprecated User.age is read and never written
-- expect: E037 argument:3 Deprecated User.age is read and never written
-- expect: E037 nested:1 Deprecated User.age is read and never written
-- expect: E037 through:3 Deprecated User.age is read and never written
-- expect: E037 grow:2 Deprecated Bag.old is read and never written
-- expect: E037 grow:3 Deprecated Bag.old is read and never written
-- expect: E037 lend:2 Deprecated Bag.old is read and never written
-- expect: E037 lend:3 Deprecated Bag.old is read and never written
-- expect: E037 lend:4 Deprecated Bag.old is read and never written
-- expect: E037 nested_view:1 Deprecated Bag.old is read and never written
-- expect: E037 ranged:2 Deprecated Bag.old is read and never written
-- expect: E037 ranged:3 Deprecated Bag.old is read and never written
-- expect: E037 ranged:5 Deprecated Bag.old is read and never written
-- expect: E037 ranged:6 Deprecated Bag.old is read and never written
-- expect: E037 rebased:1 Deprecated Bag.old is read and never written
-- expect: E037 rebased:2 Deprecated Bag.old is read and never written
-- expect: E037 held:1 Deprecated Bag.old is read and never written
-- expect: E037 boxed:1 Deprecated Bag.old is read and never written
-- expect: E037 returned:1 Deprecated Bag.old is read and never written
-- expect: E037 named:1 Deprecated User.age is read and never written
-- expect: E037 positional:1 Deprecated User has the deprecated field age: construct it by name
-- expect: E037 variant:1 Deprecated Circle has the deprecated field r: construct it by name
-- A deprecated field is read and never written (lang.md 3, "A type that
-- changed"): an assignment to it or into it, a ref of it, an argument at
-- a ref, an opt ref, a view or an opt view parameter, which is written
-- through, a view of it kept in a field or a result, of a generic type
-- too, a range of it kept or written, a push and a trim of it, and a
-- construction that names it are refused, and a positional construction
-- of a record or a variant with one, which would write it. A slice of it
-- is read, and so is a range of it where a slice is expected, a generic
-- slice T too, and where it is copied, printed, looped over, measured or
-- indexed, and through a block or a branch where it is copied, printed,
-- looped over or measured.
type User = rec name buffer 16 byte, age int deprecated, born int
type Bag = rec n int, old buffer int deprecated, tag arr 4 byte deprecated
type Holder = rec v view int
type Box T = rec v view T
type Shown T = rec s slice T
type Shape = enum Dot | Circle r float deprecated, d float
fn bump x ref int = { x = 2; }
fn perhaps x opt ref int = { }
fn assign = { var u = User { born = 1990 }; u.age = 3; }
fn reference = { var u = User { born = 1990 }; let _ = ref u.age; }
fn argument = { var u = User { born = 1990 }; bump u.age; perhaps u.age; }
fn twice x opt opt ref int = { }
fn nested u ref User = twice u.age
fn through = { var u = User { born = 1990 }; var r = ref u; r.age = 1; }
fn grow = { var b = Bag { n = 1 }; push b.old 3; trim b.old; }
fn fill v view int = { }
fn maybe v opt view int = { }
fn spread v view T = { }
fn total s slice int -> int = s.len
fn some s slice T -> int = s.len
fn lend = { var b = Bag { n = 1 }; fill b.old; maybe b.old; spread b.old; }
fn wrap v opt opt view T = { }
fn nested_view b ref Bag = wrap b.old
fn read -> int = { let b = Bag { n = 1 }; total b.old }
fn ranged = { var b = Bag { n = 1 }; fill b.old[0..1]; let v = b.old[0..1]; v[0] = 3; b.old[0..1][0] = 3; fill b.old[0..2][0..1]; }
fn rebased b ref Bag, w view int, c bool = { fill { b.old[0..2] }[0..1]; fill (if c then b.old[0..2] else w)[0..1]; }
fn held b ref Bag -> Holder = Holder { v = b.old }
fn boxed b ref Bag -> int = { let x = Box { v = b.old }; x.v.len }
fn returned b ref Bag -> view int = { b.old }
fn looked b ref Bag -> int = { var s = 0; for x in b.old[0..1] { s = s + x }; print b.tag[0..2]; s }
fn measured b ref Bag -> int = (copy b.old[0..1])[0] + b.old[0..1][0] + b.old[0..1].len + total b.old[0..2][0..1] + some b.old[0..1]
fn shown b ref Bag -> int = { let x = Shown { s = b.old[0..1] }; x.s.len }
fn sliced b ref Bag -> slice int = b.old[0..1]
fn branched b ref Bag, c bool, o opt int -> int = { print (if c then b.tag[0..1] else b.tag[1..2]); let m = copy (match o { Some _ => b.old[0..1]; None => b.old[1..2] }); m[0] + (copy { b.old[0..1] })[0] + { b.old[0..1] }.len }
fn named = { let _ = User { age = 4, born = 1 }; }
fn positional = { let u = User { buffer 16 byte, 4, 1 }; }
fn variant = { let s = Circle { 1, 2 }; }
