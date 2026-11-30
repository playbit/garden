-- expect: ok
-- run: monotime: waited <ms> ms, at least 20 ms true
-- run: monotime: deadline met true, order true
-- run: monotime: 1500 ms is 1 sec
-- monotime gives a MonoTime (lang.md 2, "The ABI, generated", "Points"): a
-- deadline is a reading and a span, the time waited the difference of two
-- readings, and a count for printing a division by a unit.
fn wait span Duration -> Duration = {
  let start = monotime ()
  let deadline = start + span
  while monotime () < deadline { }
  monotime () - start
}

fn main = {
  let start = monotime ()
  let waited = wait 20ms
  print "monotime: waited " (waited / 1ms) " ms, at least 20 ms " (waited >= 20ms) "\n"
  let now = monotime ()
  print "monotime: deadline met " (now - start >= 20ms) ", order " (now > start) "\n"
  let span = 1500ms
  print "monotime: " (span / 1ms) " ms is " (span / 1sec) " sec\n"
  exit 0
}
