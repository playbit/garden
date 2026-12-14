-- expect: E034 f:1 Select select has no cases
-- expect: E034 u:1 Select select has more than one until case
-- expect: E008 w:1 Type expected MonoTime, got Duration
-- expect: E010 h:1 Literal n is not a count from 1 to 65535: a literal or a constant
-- expect: E008 taskcase:1 Type await on task int
-- The concurrency forms the checker refuses (lang.md 4 and 5): a select
-- with no cases, one with two until cases, a deadline that is a span and
-- no reading of the clock, a channel whose count is not a literal or a
-- constant.
fn f = { select { }; }
fn u t MonoTime = { select { until t => { }; until (t + 1ms) => { } }; }
fn w d Duration = { select { until d => { } }; }
fn h n int = { let tx, rx = channel int n; }
fn taskcase t task int = { select { await t _ => { } } }
