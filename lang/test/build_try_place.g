-- expect: ok
-- build: E026 main:1 Stacks a value of opt Item has no stack
-- build: E026 main:2 Stacks a value of opt Item has no stack
-- build: E026 held:1 Stacks a value of opt Item has no stack
-- A try hands its place on to what it reads, and an optional value of
-- variable size does not fit the place of its item. A received message goes
-- straight there.
type Item = rec n int, name arr byte
type Box = rec k int, item Item
fn find n int -> opt Item = if n > 0 then Some (Item { n, encode n }) else None
fn held -> int = {
  let i = try (find 1)
  i.n
}
fn next r rchan Item -> int = {
  let i = try recv r
  i.n
}
fn main = {
  let i = try (find 1)
  let b = Box { 1, try (find 2) }
  let w, r = channel Item 1
  let _ = send w (Item { 1, encode 1 })
  print i.n b.item.n (held ()) (next r) "\n"
}
