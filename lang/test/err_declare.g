-- expect: E032 stub:0 Undefined stub has no body
-- expect: E032 monotime:0 Undefined monotime has no body
-- expect: E008 span:1 Type expected Duration, got MonoTime
-- expect: E008 timeout:1 Type expected MonoTime, got Duration
-- expect: E008 mixed:1 Type MonoTime + int has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- expect: E008 twice:1 Type MonoTime + MonoTime has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- A standalone text supplies bodies for its own functions. Builtin
-- declarations live in the prelude and standard device namespaces
-- (lang.md 2, "The ABI, generated"). And monotime gives a MonoTime, a reading and no span: a timeout is
-- no deadline, a reading is no number to add to one, and two readings do
-- not add.
fn stub x int -> int
fn monotime -> MonoTime
fn span -> Duration = monotime ()
fn timer deadline MonoTime -> bool = monotime () >= deadline
fn timeout = { let _ = timer 10sec; }
fn mixed n int -> MonoTime = monotime () + n
fn twice -> MonoTime = monotime () + monotime ()
fn main = { exit 0 }
