-- tests.timer: a cell's timers (docs/lang.md 4, "Timers"; docs/m3.md 2,
-- "The deadline"): std.time.sleep, select's until case across cells, and
-- std.timer's set. A sleep wakes no sooner than it said. A set's heap
-- gives 64 timers started in no order back in theirs and refuses a 65th;
-- a stopped timer is never due; one that missed turns is due once and
-- then a period on. Then one loop waits on a channel and on a set at
-- once: a coroutine sends a value every 15 ms, a timer ticks every 10 ms
-- and another ends the loop at 100 ms, so both cases ran and neither
-- starved the other. A cell that answers after 5 ms is heard before a
-- deadline of a second, and one that answers after 500 ms is given up on
-- at 5: the cell waits for the other cell's message no later than its
-- deadline. A coroutine's sleep is kept while another's send and recv
-- wait on a cell: the answer comes only once the sleeper has woken and
-- sent the second number, so a cell that slept through the deadline in
-- the send's own WAIT would wait for good. A cell may sleep while a
-- message it has no room for yet heads its queue: two of 3 KB sent before
-- the cell started. It reads both after 20 ms. If it spins, exits on
-- the console, thousands where the others have ten, say it went round
-- its WAIT meanwhile. Last, a select until NEVER on
-- a channel nobody sends on is
-- the deadlock it would be without the case, which the runtime reports.
-- Exit 2, with the report.
-- run: timer: slept
-- run: timer: the heap, 64 in order
-- run: timer: stopped and missed
-- run: timer: the loop, <n> ticks and <n> values in 100 ms
-- run: timer: across cells, heard at <ms> ms and given up at <ms> ms
-- run: bedrock: cell <n>: stopped
-- run: timer: a sleeper woke under a send and its recv
-- run: timer: slept on a full queue
-- run: fatal: every coroutine is asleep
-- run:   main: select on channel <n>

fn main = {
  let t0 = monotime ()
  std.time.sleep 5ms
  assert monotime () - t0 >= 5ms
  print "timer: slept\n"
  heap ()
  misses ()
  loops ()
  cells ()
  rides ()
  jams ()
  let _, nothing = channel int
  select {
    recv nothing _ => panic "timer: a value from nowhere\n"
    until std.timer.NEVER => panic "timer: never came\n"
  }
}

-- 64 deadlines in an order no heap would have them in, 37 being prime to
-- 64, taken back at a now past them all.
fn heap = {
  use std.timer
  var ts = timer.Timers { }
  let base = monotime ()
  for i in 0..timer.LIMIT {
    let id = try timer.start ts (base + i * 37 % 64 * 1ms) 0
    assert id == i + 1
  }
  if let _ = timer.start ts base 0 then panic "timer: a 65th timer\n"
  assert timer.next ts == base
  var last = base
  for _ in 0..timer.LIMIT {
    let soonest = timer.next ts
    assert soonest >= last
    last = soonest
    let id = try timer.due ts (base + 1sec)
    assert base + (id - 1) * 37 % 64 * 1ms == soonest
  }
  assert timer.next ts == timer.NEVER
  if let _ = timer.due ts (base + 1sec) then panic "timer: an empty set had one due\n"
  print "timer: the heap, 64 in order\n"
}

fn misses = {
  use std.timer
  var ts = timer.Timers { }
  let base = monotime ()
  let once = try timer.start ts (base + 1ms) 0
  let often = try timer.start ts (base + 10ms) 10ms
  timer.stop ts once
  assert timer.next ts == base + 10ms
  if let _ = timer.due ts (base + 9ms) then panic "timer: due before its time\n"
  assert try timer.due ts (base + 10ms) == often
  assert timer.next ts == base + 20ms
  assert try timer.due ts (base + 55ms) == often
  assert timer.next ts == base + 65ms
  if let _ = timer.due ts (base + 55ms) then panic "timer: the turns it missed made up\n"
  timer.stop ts often
  timer.stop ts often
  assert timer.next ts == timer.NEVER
  print "timer: stopped and missed\n"
}

fn feed tx wchan int = {
  loop {
    std.time.sleep 15ms
    if !send tx 1 then return
  }
}

fn loops = {
  use std.timer
  let tx, rx = channel int
  let f = spawn coro feed tx
  var ts = timer.Timers { }
  let t0 = monotime ()
  let quit = try timer.after ts 100ms
  let tick = try timer.every ts 10ms
  var ticks = 0
  var values = 0
  var done = false
  while !done {
    select {
      recv rx v => values = values + v
      until (timer.next ts) => {
        let now = monotime ()
        loop {
          if let id = timer.due ts now then {
            if id == tick then ticks = ticks + 1
            if id == quit then done = true
          } else break
        }
      }
    }
  }
  assert monotime () - t0 >= 100ms
  assert ticks >= 1 && ticks <= 10 && values >= 1 && values <= 6
  drop rx
  try await f
  print "timer: the loop, " ticks " ticks and " values " values in 100 ms\n"
}

fn adder asked rchan int, answer wchan int = {
  let a = try recv asked
  let b = try recv asked
  try send answer (a + b)
}

fn nudge d Duration, ask wchan int = {
  std.time.sleep d
  try send ask 2
}

-- main's send and the recv after it are one doorbell that ends in a WAIT
-- (lang/crtbedrock/send.c g_bedrock_then) when nothing else of the cell would run
-- first, as nothing would with nudge asleep.
fn rides = {
  let ask, asked = channel int
  let answer, answered = channel int
  let _ = try spawn cell adder asked answer
  let n = spawn coro nudge 5ms (clone ask)
  yield ()
  try send ask 1
  let sum = try recv answered
  assert sum == 3
  try await n
  print "timer: a sleeper woke under a send and its recv\n"
}

type Big = rec bytes arr 3000 byte, n int

fn hoard rx rchan Big, done wchan int = {
  std.time.sleep 20ms
  let a = try recv rx
  let b = try recv rx
  assert a.n == 1 && b.n == 2
  try send done (a.n + b.n)
}

-- What a channel holds when its rchan goes to a cell comes unasked: the
-- first Big fills the page the runtime stashes such values in, and the
-- second waits at the head of the cell's queue while the cell sleeps.
fn jams = {
  let tx, rx = channel Big 4
  try send tx Big { n = 1 }
  try send tx Big { n = 2 }
  let done, sum = channel int 1
  let _ = try spawn cell hoard rx done
  assert try recv sum == 3
  print "timer: slept on a full queue\n"
}

fn late d Duration, answer wchan int = {
  std.time.sleep d
  if !send answer 1 then return
}

fn cells = {
  let a, heard = channel int 1
  let _ = try spawn cell late 5ms a
  let t0 = monotime ()
  select {
    recv heard _ => { }
    until (t0 + 1sec) => panic "timer: a second without the answer due at 5 ms\n"
  }
  let soon = monotime () - t0
  assert soon >= 5ms
  let b, unheard = channel int 1
  let _ = try spawn cell late 500ms b
  let t1 = monotime ()
  select {
    recv unheard _ => panic "timer: the answer due at 500 ms came by 5\n"
    until (t1 + 5ms) => { }
  }
  let gone = monotime () - t1
  assert gone >= 5ms && gone < 500ms
  print "timer: across cells, heard at " (soon / 1ms) " ms and given up at " (gone / 1ms) " ms\n"
}
