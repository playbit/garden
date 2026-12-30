-- expect: E007 full:0 Unresolved @n (pending)
-- expect: E007 typed:1 Unresolved @Nope (pending)
-- expect: E007 started:1 Unresolved @nope (pending)
-- expect: E007 head:1 Unresolved @nope (pending)
-- expect: E007 itself:1 Unresolved @it (pending)
-- A full name is a name in every place, also where a count, a type or a
-- function stands.
fn full x arr @n int = { }
fn typed = {
  let xs = buffer @Nope
  print xs.len
}
fn started = { let _ = spawn coro @nope 1 }
fn head = { let _ = @nope.a 1 }
fn itself = print @it
fn main = {
  full 1
  typed ()
  started ()
  head ()
  itself ()
}
