-- expect: E032 stub:0 Undefined stub has no body
-- expect: E032 monotime:0 Undefined monotime has no body
-- expect: E008 span:1 Type expected Duration, got MonoTime
-- expect: E008 timeout:1 Type expected MonoTime, got Duration
-- expect: E008 mixed:1 Type MonoTime + int has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- expect: E008 twice:1 Type MonoTime + MonoTime has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- A fn without a body is a builtin's declaration, and the prelude's alone
-- (lang.md 2, "The ABI, generated"): a text's own has a body, whatever its
-- name. And monotime gives a MonoTime, a reading and no span: a timeout is
-- no deadline, a reading is no number to add to one, and two readings do
-- not add.
fn stub x int -> int
fn monotime -> MonoTime
fn span -> Duration = monotime ()
fn timer deadline MonoTime -> bool = monotime () >= deadline
fn timeout = { let late = timer 10sec; }
fn mixed n int -> MonoTime = monotime () + n
fn twice -> MonoTime = monotime () + monotime ()
fn main = { exit 0 }
