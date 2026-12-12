-- expect: E014 readonly:2 Immutable an element of a slice, which is read-only
-- expect: E014 readonly:3 Immutable an element of a slice, which is read-only
-- expect: E014 readonly:4 Immutable an element of a slice, which is read-only
-- expect: E008 readonly:5 Type expected view int, got slice int
fn writeone p ref int = { p = 1 }
fn fill a view int = { a[0] = 1 }
fn readonly m cap Memory = {
  let a = map slice arr 2 int m
  a[0][0] = 1
  writeone a[0][0]
  fill a[0]
  fill a[0][0..2]
}
