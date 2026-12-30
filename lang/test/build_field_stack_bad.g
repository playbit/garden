-- expect: ok
-- build: E026 main:1 Stacks a value of arr byte has no stack
-- build: E026 main:2 Stacks a value of arr byte has no stack
-- build: E026 main:3 Stacks a value of opt arr byte has no stack
-- build: E026 main:4 Stacks a value of arr byte has no stack
-- build: E026 main:5 Stacks a value of arr byte has no stack
-- build: E026 main:5 Stacks a value of arr byte has no stack
-- build: E026 main:6 Stacks a value of arr byte has no stack
-- A new array has a stack where it is an argument, and none where a
-- field takes a view of it.
type Item = rec n int, name view byte
type Maybe = rec n int, name opt view byte
fn txt -> arr byte = copy "past fifteen bytes"
fn some -> opt arr byte = Some (txt ())
fn pick v view byte -> view byte = v
fn see v Item = print v.name
fn see_maybe v Maybe = if let s = v.name then print s
fn main = {
  see Item { 1, txt () }
  see Item { name = txt (), n = 1 }
  see Item { 1, try some () }
  see_maybe Maybe { 1, txt () }
  see Item { 1, if true then txt () else txt () }
  print (Item { 1, txt () }).n
  see Item { 1, pick (txt ()) }
  see Item { 1, (txt ())[0..1] }
}
