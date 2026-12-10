-- std.timer: a cell's timers. A cell has one deadline, its WAIT's
-- (docs/m3.md 2), and a coroutine one, the until case of its select
-- (docs/lang.md 4, "Timers"). Timers shares one out among many: a set of
-- timers kept as a binary heap, the soonest first, owned by the loop that
-- waits for them. The loop waits until next, beside whatever else it waits
-- for, and then takes what is due, one timer a call:
--
--     var ts = std.timer.Timers { }
--     let blink = try std.timer.every ts 500ms
--     let quit = try std.timer.after ts 10sec
--     loop {
--       select {
--         recv inbox m => handle m
--         until (std.timer.next ts) => {
--           let now = monotime ()
--           loop {
--             if let id = std.timer.due ts now then {
--               if id == quit then return
--               if id == blink then toggle ()
--             } else break
--           }
--         }
--       }
--     }
--
-- A select tries its cases in order. An inbox that always has a message
-- keeps the until case above from being tried, and the timers wait:
-- where that can happen write until first, which reads the clock at
-- every turn of the loop.
--
-- A timer is named by the number its start gave, which no other timer of
-- the set is ever given. A coroutine that only waits a while needs none
-- of this: std.time.sleep d.

-- The most timers a set runs at once.
const LIMIT int = 64

-- The deadline that is never reached: a select's until case with it is
-- never ready and keeps no cell awake (docs/lang.md 4, "Timers"). It is
-- what next gives for a set that runs no timer.
const NEVER MonoTime = 0x7fffffffffffffff

-- One timer: when it is due, how long after that it is due again, 0 for a
-- timer due once, and its name.
type Timer = rec when MonoTime, period Duration, id int

-- A set of timers: a binary heap by when in the first count places of
-- heap, so that heap[0] is the soonest, and how many timers were ever
-- started, which is the last name given.
type Timers = rec heap arr LIMIT Timer, count int, made int

-- Starts a timer due at when, and every period after that unless period
-- is 0: its name, or None when the set runs LIMIT timers already.
fn start ts ref Timers, when MonoTime, period Duration -> opt int = {
  assert period >= 0
  if ts.count == LIMIT then return None
  ts.made = ts.made + 1
  ts.heap[ts.count] = Timer { when, period, ts.made }
  ts.count = ts.count + 1
  rise ts (ts.count - 1)
  ts.made
}

-- Starts a timer due once, d from now.
fn after ts ref Timers, d Duration -> opt int = start ts (monotime () + d) 0

-- Starts a timer due every d, first d from now.
fn every ts ref Timers, d Duration -> opt int = {
  assert d > 0
  start ts (monotime () + d) d
}

-- Stops timer id. One that is not running, as a timer due once that was
-- taken is not, is left as it is.
fn stop ts ref Timers, id int = {
  for i in 0..ts.count {
    if ts.heap[i].id == id then {
      remove ts i
      return
    }
  }
}

-- When the soonest timer is due, or NEVER with none: what the loop waits
-- until.
fn next ts ref Timers -> MonoTime = if ts.count == 0 then NEVER else ts.heap[0].when

-- Takes one timer due at now, the soonest: its name, or None when none
-- is due. A timer that is due again is put back a period after it was
-- due, or a period after now when that is past already: a cell that was
-- busy, paused or slow to wake misses turns and does not make them up.
fn due ts ref Timers, now MonoTime -> opt int = {
  if ts.count == 0 || ts.heap[0].when > now then return None
  let t = ts.heap[0]
  if t.period == 0 then remove ts 0 else {
    var when = t.when + t.period
    if when <= now then when = now + t.period
    ts.heap[0].when = when
    sink ts 0
  }
  t.id
}

-- The heap's order restored for the timer at i, which may be sooner than
-- the one above it: it rises until it is not.
fn rise ts ref Timers, i int = {
  var slot = i
  while slot > 0 {
    let above = (slot - 1) / 2
    if ts.heap[above].when <= ts.heap[slot].when then break
    let t = ts.heap[slot]
    ts.heap[slot] = ts.heap[above]
    ts.heap[above] = t
    slot = above
  }
}

-- The same for one that may be later than those below it: it sinks under
-- the sooner of the two until it is not.
fn sink ts ref Timers, i int = {
  var slot = i
  loop {
    var least = slot
    let left = 2 * slot + 1
    if left < ts.count && ts.heap[left].when < ts.heap[least].when then least = left
    if left + 1 < ts.count && ts.heap[left + 1].when < ts.heap[least].when then least = left + 1
    if least == slot then break
    let t = ts.heap[slot]
    ts.heap[slot] = ts.heap[least]
    ts.heap[least] = t
    slot = least
  }
}

-- The timer at i taken out: the last takes its place and finds its own.
fn remove ts ref Timers, i int = {
  ts.count = ts.count - 1
  if i == ts.count then return
  ts.heap[i] = ts.heap[ts.count]
  rise ts i
  sink ts i
}
