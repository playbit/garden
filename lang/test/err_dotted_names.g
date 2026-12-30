-- expect: E007 unused:1 Unresolved std.nope (final)
-- expect: E007 started:1 Unresolved std.nope (final)
-- expect: E007 headed:1 Unresolved std.nope (final)
-- expect: E007 plain:1 Unresolved std.nope (final)
-- A dotted name is looked up before anything is checked. One that nothing
-- declares is refused also in a generic function that nothing calls, and
-- where the call around it would be refused.
type Pair = rec a int
fn unused x T = std.nope x
fn started x T = { spawn coro std.nope 1 }
fn headed x T, p Pair = { p.a std.nope }
fn plain = std.nope 1
fn main = { }
