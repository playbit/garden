-- expect: ok
-- build: E026 direct:1 Stacks a value of arr byte has no stack
-- build: E026 within:1 Stacks a value of arr byte has no stack
-- build: E026 received:1 Stacks a received value has no stack
-- A global's initializer has no stack for a value of variable size that it
-- makes on the way to another, in a block or not, nor for what it receives.
type Item = rec n int, name arr byte
fn length xs str -> int = xs.len
fn twice f (fn -> int) -> int = f () + f ()
fn inbox -> rchan Item = { panic "none" }
fn size o opt Item -> int = if let i = o then i.n else 0
global direct int = length (encode 5)
global within int = twice { length (encode 6) }
global received int = {
  let r = inbox ()
  select { recv r i => size i; default => 0 }
}
fn main = { print direct within received "\n" }
