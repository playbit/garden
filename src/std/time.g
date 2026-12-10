-- std.time: letting time pass. A coroutine that only waits a while calls
-- sleep. A wait on channels that gives up at a deadline is a select's
-- until case (docs/lang.md, "Timers"), and many timers in one loop are
-- std.timer's. The clock itself is the prelude's monotime, with Duration
-- and its units.

-- Suspends the calling coroutine for d, and not the cell: its other
-- coroutines run meanwhile, and the cell waits when none can. It wakes no
-- sooner, and later by as long as the cell is busy and the host takes to
-- wake it. A d of zero or less returns at once and lets no other coroutine
-- run: that is yield (). A sleep is not cut short when the coroutine is
-- canceled, and tells it nothing: a dropped task whose loop only sleeps
-- runs on (docs/lang.md 4, canceling).
fn sleep d Duration = select { until (monotime () + d) => { } }
