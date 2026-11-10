# Time: the wall clock and the time zone

Status: built. A short sleep of the Mac has been seen once, and a pause
of the VM many times (section 7); a long sleep and a change of the Mac's
clock or zone under a running instance have not. The numbers are in
docs/measurements.md, "the wall clock from the host".

A cell reads the wall clock with `SYS_OP_TIME` (cell/sys.h). Its users
are the tree store's hybrid logical clocks (docs/kvt.md 2), where a
merge is last writer wins by clock, and whatever shows a person a date.
This document says where that clock comes from on each host, how it is
kept right, and how the time zone of the person at the machine reaches
a cell.

## 1) The clock

**The wall clock is the kernel's `CLOCK_REALTIME`, on every host.**
`sv_wall_ns` (sv/main.c) is one `clock_gettime`, and `SYS_OP_TIME`
returns it in nanoseconds since 1970-01-01 UTC. Time still enters a cell
only through the ring (docs/concurrency.md 5.2). The monotonic clock,
`SYS_OP_CLOCK`, and everything timed with it (frames, the flush tick,
input) are another clock and nothing here moves them.

What keeps the kernel's clock right is a **time source**, and that is
the part that differs by host:

| Host | At boot | While running |
|---|---|---|
| Hardware (the Raspberry Pi 5, later) | the kernel's RTC driver sets the clock before init starts | the kernel counts; a network source, when there is one, steps it as section 3 does |
| The Mac, a VM under Virtualization.framework | `sv` asks `vzrun` over the time port and steps the clock to the answer before any cell runs | `vzrun` says when the Mac's clock may have moved against the guest's, and `sv` asks again |

The Garden kernel on the Mac has no RTC driver and needs none
(section 8, decision 2). A guest's clock has two faults there that
hardware does not have. Nothing sets it: it starts at 1970. And the
counter it counts with stops whenever the VM does not run, so a pause of
the VM or a sleep of the Mac leaves it behind by that long for good.

## 2) What exists because Garden runs in a VM

- `sv/time.c` and `sv/time.h`, the time port's reader: about 300 lines.
- Its two calls in `sv/main.c`: `time_open` when the line has
  `time=host`, and `time_readable` in the main thread's wait.
- `tools/vzrun/time.swift`, and in `tools/vzrun/main.swift` the port,
  the word `time=host` and `pause=`.

Without `time=host` none of it runs and `sv` serves the kernel's clock
as the kernel has it, which is the whole of the hardware path. `sv`
holds the zone on both (section 5); on hardware it stays UTC until
something there sets it.

## 3) The time port

Port 4 of `vzrun`'s console device, named `garden-time`, is
`/dev/vport<n>p4` in the guest. `vzrun` attaches it always and puts
`time=host` on the kernel's line, which tells `sv` to use it. `sv` ends
with a message when the word is there and the port, or its first
answer, is not within a second.

- **An ask** is 8 bytes from `sv`: its monotonic clock in nanoseconds,
  which is never 0 and never repeats, across a restart of `sv` too.
- **A record** is 64 bytes from `vzrun`, `struct time_record` in
  sv/time.h, little-endian:

  | Offset | Bytes | Field | |
  |---|---|---|---|
  | 0 | 8 | `wall_ns` | the Mac's clock, ns since 1970 UTC, read last and written at once |
  | 8 | 8 | `asked` | the ask this answers, or 0: a notice |
  | 16 | 4 | `utc_offset_s` | seconds east of UTC in force then, daylight saving included |
  | 20 | 4 | `reserved` | 0 |
  | 24 | 40 | `zone` | the IANA name, NUL-terminated and padded |

- **An answer** is a record with `sv`'s 8 bytes. An answer to an ask
  `sv` does not have out, one of its life before a restart, is dropped.
- **A notice** is a record with `asked` 0, sent unasked. `sv` takes its
  zone and asks; with an ask out already it asks once more after that
  one's answer, which may have been read before what the notice is
  about. `sv` never uses a notice's time: nothing says how old it is.
- A record that is not one (a reserved field set, a name without its
  NUL, an offset past 18 hours, a time before 2026) ends `sv` with a
  message: `vzrun` is the host, and a host that says nonsense is a bug.
- A notice that finds an ask ten seconds old and unanswered replaces
  it: `sv` says so and asks again.

While the host's end of the port is not connected, the console driver
gives a read 0 bytes and takes no write; it takes none either while the
host leaves a queue of asks unread. `sv` says so once (`sv: time: the
host's end of the time port is closed or takes no ask`), makes no ask,
and goes on:
the notice the host sends when it is back asks. Its main thread turns
without sleeping for as long as that lasts, as it does for the other
ports. Nothing has shown the framework doing that: it did not in the one
short sleep of the Mac that was tried (section 7).

**The step rule.** `sv` knows when it asked and when the answer came,
`rt` apart on its monotonic clock. The Mac read its clock at some
moment in between, when `sv`'s wall clock said a value in
`[now - rt, now]`. If the Mac's time is inside that range the kernel's
clock may be exactly right, and it stays. If it is outside, the clock is
wrong for certain and steps, with `clock_settime`, to the Mac's time
plus `rt / 2`: the middle of what it may be, at most `rt / 2` off. So
the clock is never moved by the port's own jitter, and a slow answer
(a busy guest) costs accuracy for that sample and nothing else.

```mermaid
sequenceDiagram
  participant M as the Mac's clock
  participant V as vzrun (time.swift)
  participant S as sv (sv/time.c)
  participant K as the kernel's CLOCK_REALTIME
  Note over S: boot, time=host
  S->>V: ask: 8 bytes, sv's monotonic clock
  V->>M: read
  V->>S: record: wall_ns, asked, offset, zone
  S->>K: clock_settime(wall_ns + rt / 2)
  Note over S: the first line, then the cells start
  Note over M,V: the Mac wakes, its clock or zone is set, or a minute passes
  V->>S: notice: a record with asked = 0
  S->>V: ask
  V->>S: record
  S->>K: step, only if wall_ns is outside [now - rt, now]
```

`sv` prints the first answer, `sv: time: the host's, <ms> ms since
1970, zone <name> <offset> s, round trip <n> us`, then a line for every
step of 10 ms or more (`sv: time: stepped +5249.989 ms, round trip 278
us`) and for every change of zone. Smaller steps are a minute's drift
and are not said.

## 4) When vzrun sends a notice

- The Mac woke (`NSWorkspace.didWakeNotification`).
- The Mac's clock was set (`NSSystemClockDidChange`).
- The Mac's time zone changed (`NSSystemTimeZoneDidChange`).
- The VM was resumed after `pause=` (section 7).
- **Every 60 seconds**, on a timer that needs none of the above. Two
  things need it. The Mac's clock is steered by network time and the
  counter the guest counts on is not: on the development machine they
  differ by 6.6 parts in a million, 0.57 s a day: 0.4 to 0.6 ms in a
  period there. The clock's error is then at most a period's drift on
  top of a round trip, since an answer leaves an error smaller than its
  round trip alone. And a daylight saving change sets no clock
  and changes no zone, so nothing announces it: it reaches the guest
  with the next record, up to a minute late.

The three notifications are delivered on the main run loop, which
`vzrun` runs with or without a window. `vzrun` reads the zone afresh
for every record, so a notification that never came costs a period at
most.

## 5) The time zone

- **What crosses:** both the offset in force now and the IANA name. The
  offset is what turns the clock into local time. The name is what a
  person calls the zone and what stays true across a daylight saving
  change. Garden has no time zone database, so a cell cannot compute the
  offset at any other moment than now from the name.
- **How a change arrives:** in the next record, asked for or not. `sv`
  keeps the last one. A cell is not told: it reads the zone when it
  needs it, and no program yet needs to hear of a change.
- **How a cell reads it:** `SYS_OP_TIME` with `a` the address of a
  `struct sys_zone` (cell/sys.h), which `sv` fills; `a` = 0 is the
  clock alone. One op for both, so that the time and the offset that
  applies to it come from one exit and cannot straddle a change.
  `cell_time_zone(&zone)` in the runtime; local time is the result plus
  `zone.utc_offset_s`.
- **On hardware** there is no host to ask: the zone will be a setting
  the person makes, and whatever holds it will set what `sv` serves.
  Until then it is `UTC` with offset 0.

## 6) A step, and what it does to the hybrid logical clocks

The clock steps forward after a pause or a sleep, by as long as that
was, and by the drift, a fraction of a millisecond a minute on the
development machine. It steps back when the guest ran fast against the
Mac, by the same small amounts, or when the person or network time set
the Mac's clock back, by as much as that.

A tree's clock (docs/kvt.md 2) takes the larger of its own physical
part and the wall clock, and counts when the wall clock is not ahead.
So a step back never moves a tree's clock back: it holds its
millisecond and its counter runs, 65,535 transactions, until the wall
clock passes it again; one more is `KVT_E_CLOCK`. A step back of a
millisecond is invisible. One of an hour leaves a tree that many
commits for the hour, and its writes of that hour stamped up to an hour
late, which is what last writer wins makes of a clock that was wrong.
A step forward costs nothing. `sv` steps and does not slew: a clock
that is known wrong is right at once, and `SYS_OP_TIME` does not promise
a clock that never goes back. An interval is timed with `SYS_OP_CLOCK`.
The wall clock is for what two Gardens must agree on, and a program
that subtracts two readings of it (`apps/kvrbench`, across two
instances) has a step in its number when one fell between them.

## 7) Test

`apps/time` prints the clock once a second for twelve seconds: as
nanoseconds, as a date in UTC, and as the time of day in the zone, with
its offset and name; and a line when the wall clock moved against the
monotonic clock by a millisecond or more.

- `./run.sh _build/apps/time.bin`: `sv`'s first line, then twelve lines
  a second apart, in the Mac's zone. `TZ=Asia/Kolkata ./run.sh ...`
  shows another zone without changing the Mac's.
- `./run.sh pause=5 _build/apps/time.bin`: `vzrun` pauses the VM three
  seconds in, for five. `sv` says `stepped +5249.989 ms`, the cell says
  `the wall clock stepped +5249 ms`, and the lines go on at the Mac's
  time.

A sleep takes the Mac itself. One was tried, the lid closed for 53
seconds with an idle instance running: `sv` stepped the clock twice,
+6,080.716 and +3,782.757 ms, both within twelve seconds of the wake, a
cell's clock then read as the Mac's, and the port was never found
closed. The minute's timer can fire once in that time, so at least one
of the two steps came from a notification; which one is not known,
since `sv`'s lines carry no time. Not tried: a sleep of hours, and a
change of the Mac's clock or zone while an instance runs.

## 8) Decisions

What else was considered is in parentheses.

1. **The kernel's clock is the wall clock, and a source steps it.** One
   read on both hosts, nothing to carry across a restart of `sv`, and
   the kernel's own messages are dated right. (`sv` keeping a base of
   its own beside the monotonic clock and adding: a second path beside
   `CLOCK_REALTIME` for hardware, and a base to hand to the next life
   on the kernel's line.)
2. **No RTC driver in the Mac's kernel.** Virtualization.framework
   gives the guest a PL031, and four configuration lines read it in
   0.1 ms of boot: to a whole second, 498 ms ahead in the one run
   measured, where the port's answer is within half its round trip,
   about 0.1 ms. It would not notice a sleep either, and the zone needs
   the port anyway. (The PL031 for the boot and the port for the rest:
   two sources for one clock.)
3. **`sv` asks; the host only says when.** An answer has a measured
   age, a record pushed unasked does not, and one written while the VM
   was stopped is as old as the stop. (`vzrun` pushing the time, as
   Apple's containerization does every 30 seconds: simpler by an ask,
   and every delivery delay becomes clock error.)
4. **Step, only when wrong for certain.** (Stepping to every sample:
   the clock would jitter by the port's delay, backward half the time.
   Slewing with `adjtimex`: a clock known to be wrong stays wrong for
   longer, for a property nothing needs.)
5. **A word on the line, `time=host`.** `sv` knows whether to wait for
   the port, and fails with a message when it is missing. (Looking for
   the port and using it when found: a port that appears late would be
   a clock at 1970 and no message.)
6. **Notices on wake, on a set clock and zone, and each minute.** The
   minute is the bound when a notification is missed, the drift's
   correction and how a daylight saving change arrives. (A period
   alone: the clock wrong for up to a period after every wake, when
   the writes that matter are made. A timer in `vzrun` at the next
   daylight saving transition: exact, for a minute twice a year.)
7. **The zone through `SYS_OP_TIME`.** (An op of its own: two exits for
   one local time, and a change between them. An event to every cell on
   a change: no program waits for one.)
