-- expect: ok
-- build: E026 first:1 Stacks a received value has no stack
-- build: E026 main:14 Stacks an awaited value has no stack
-- build: E026 main:14 Stacks a value of opt Item has no stack
-- An awaited value of variable size lands in the place it goes to, as a
-- received one does, also in a packed enum. As an argument it has a stack
-- of its own. A try of a choice gives it neither, and a global's first
-- value has no stack for what a select receives.
type Item = rec n int, name arr byte
fn load n int -> Item = { yield (); Item { n, encode n } }
type Text = enum Words s arr byte | Blank
type Held = rec n int, text packed Text
fn text -> Text = { yield (); Blank }
fn inbox -> rchan Item = { panic "none" }
fn size o opt Item -> int = if let i = o then i.n else 0
global first int = {
  let r = inbox ()
  select { recv r i => size i; default => 0 }
}
fn main = {
  let a = spawn coro load 1
  let b = spawn coro load 2
  let c = spawn coro load 3
  let d = spawn coro load 4
  let i = try await a
  let o = await d
  print i.n (size (await b)) (size o) "\n"
  let t = spawn coro text
  var h = Held { 1, try await t }
  let w, r = channel Text 1
  let _ = send w Blank
  h.text = try recv r
  print h.n "\n"
  let j = try (if i.n > 0 then await c else None)
  print j.n first "\n"
}
