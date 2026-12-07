-- expect: E037 assign:2 Deprecated User.age is read and never written
-- expect: E037 reference:2 Deprecated User.age is read and never written
-- expect: E037 argument:2 Deprecated User.age is read and never written
-- expect: E037 argument:3 Deprecated User.age is read and never written
-- expect: E037 through:3 Deprecated User.age is read and never written
-- expect: E037 grow:2 Deprecated Bag.old is read and never written
-- expect: E037 grow:3 Deprecated Bag.old is read and never written
-- expect: E037 lend:2 Deprecated Bag.old is read and never written
-- expect: E037 lend:3 Deprecated Bag.old is read and never written
-- expect: E037 named:1 Deprecated User.age is read and never written
-- expect: E037 positional:1 Deprecated User has the deprecated field age: construct it by name
-- expect: E037 variant:1 Deprecated Circle has the deprecated field r: construct it by name
-- A deprecated field is read and never written (lang.md 3, "A type that
-- changed"): an assignment to it or into it, a ref of it, an argument at
-- a ref, an opt ref, a view or an opt view parameter, which is written
-- through, a push and a trim of it, and a construction that names it are
-- refused, and a positional construction of a record or a variant with
-- one, which would write it. A slice of it is read.
type User = rec name buffer 16 byte, age int deprecated, born int
type Bag = rec n int, old buffer int deprecated
type Shape = enum Dot | Circle r float deprecated, d float
fn bump x ref int = { x = 2; }
fn perhaps x opt ref int = { }
fn assign = { var u = User { born = 1990 }; u.age = 3; }
fn reference = { var u = User { born = 1990 }; let _ = ref u.age; }
fn argument = { var u = User { born = 1990 }; bump u.age; perhaps u.age; }
fn through = { var u = User { born = 1990 }; var r = ref u; r.age = 1; }
fn grow = { var b = Bag { n = 1 }; push b.old 3; trim b.old; }
fn fill v view int = { }
fn maybe v opt view int = { }
fn total s slice int -> int = s.len
fn lend = { var b = Bag { n = 1 }; fill b.old; maybe b.old; }
fn read -> int = { let b = Bag { n = 1 }; total b.old }
fn named = { let _ = User { age = 4, born = 1 }; }
fn positional = { let u = User { buffer 16 byte, 4, 1 }; }
fn variant = { let s = Circle { 1, 2 }; }
