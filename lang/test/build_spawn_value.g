-- expect: ok
-- build: E026 main:3 Stacks I converted to opt I here needs an explicit Some
-- build: E029 main:6 Actor a variable-size message across cells, I
-- build: E025 main:8 Schema Tasks holds task int, which stays in its cell
-- build: E029 main:11 Actor a variable-size message across cells, I
-- build: E010 main:13 Literal unknown escape \q
-- A program given as a value: its argument is a message, and is walked as
-- any other. The part that keeps a message here is the first in its order.
type J = rec n int
type I = rec n int, t arr byte
type Tasks = rec a opt rchan opt task int, b opt task byte
type Mixed = rec r opt rchan I, t opt task int
fn item -> I = {
  panic "no item"
}
fn fits o opt I -> J = {
  let n = if let i = o then i.n else 0
  J { n }
}
fn child n J = print n.n
fn sized n I = print n.n
fn tasks n Tasks = print 1
fn mixed n Mixed = print 1
fn main = {
  let p = prog child
  let i = item ()
  let a = try spawn prog p (fits i)
  drop a
  let v = prog sized
  let b = try spawn prog v (item ())
  drop b
  let c = try spawn prog (prog tasks) (Tasks { None, None })
  drop c
  let m = prog mixed
  let d = try spawn prog m (Mixed { None, None })
  drop d
  let e = try spawn prog p (J { "\q".len })
  drop e
}
