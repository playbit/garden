-- expect: E034 f:1 Select select has no cases
-- expect: E035 g:1 Timer sleep waits for a timer op in sv, which has none
-- expect: E010 h:1 Literal n is not a count from 1 to 65535: a literal or a constant
-- The concurrency forms the checker refuses (lang.md 4 and 5): a select
-- with no cases, sleep until sv has a timer op, a channel whose count is
-- not a literal or a constant.
fn f = { select { }; };
fn g = { sleep 10; };
fn h n int = { let tx, rx = channel int n; };
