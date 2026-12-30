-- expect: E007 unused:1 Unresolved std.nope (final)
-- expect: E007 started:1 Unresolved std.nope (final)
-- expect: E007 headed:1 Unresolved std.nope (final)
-- expect: E007 plain:1 Unresolved std.nope (final)
-- expect: E007 block:1 Unresolved std.nope (final)
-- expect: E007 counted:1 Unresolved std.nope (final)
-- expect: E007 field:1 Unresolved std.Box (final)
-- A dotted name is looked up before anything is checked. One that nothing
-- declares is refused also in a generic function that nothing calls, and
-- where the call around it would be refused.
type Pair = rec a int
fn unused x T = std.nope x
fn started x T = { spawn coro std.nope 1 }
fn headed x T, p Pair = { p.a std.nope }
fn plain = std.nope 1
fn block x T = run std.nope
fn counted x T = one std.nope 1
fn field x T = std.Box.a
fn run body (fn) = body ()
fn one x int = { let _ = x }
fn main = { }

-- C reads no further into such a function. A field of a name it does not know
-- and a name bound twice are both let be.
fn unread x T = {
  let y = nope.a
  let y = 1
}
