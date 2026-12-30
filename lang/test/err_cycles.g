-- expect: E025 A:0 Schema A contains itself
-- expect: E025 Holder:0 Schema G str contains itself
-- expect: E025 main:3 Schema G int contains itself
-- expect: E025 main:4 Schema G bool contains itself
-- A type that contains itself is said once, where it is met first and by
-- the type that is met again, for each type on the way and around it.
type A = rec x int, b B
type B = rec y int, a A
type Around = rec a A, k int
type G T = rec n int, a G T
type Holder = rec g G str, k int
fn main = {
  let a = buffer A
  let b = buffer B
  let c = buffer (G int)
  let d = buffer (G bool)
  print a.len b.len c.len d.len
}
