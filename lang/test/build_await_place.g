-- expect: ok
-- build: E026 main:8 Stacks an awaited value has no stack
-- build: E026 main:8 Stacks a value of opt Item has no stack
-- An awaited value of variable size lands in the place it goes to, or on a
-- stack of its own as an argument. A try of a choice gives it neither.
type Item = rec n int, name arr byte
fn load n int -> Item = { yield (); Item { n, encode n } }
fn size o opt Item -> int = if let i = o then i.n else 0
fn main = {
  let a = spawn coro load 1
  let b = spawn coro load 2
  let c = spawn coro load 3
  let d = spawn coro load 4
  let i = try await a
  let o = await d
  print i.n (size (await b)) (size o) "\n"
  let j = try (if i.n > 0 then await c else None)
  print j.n "\n"
}
