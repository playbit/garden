# 2026-11-15, a handle of 16 bits of index and 47 of generation that goes round: tests/hello, tests/ping and a CAP_CLONE and CAP_DROP pair

A handle had its slot index in bits 0..31 and its generation in bits
32..62, and `sv` ended when a table had made 2^31 handles. It now has
the index in bits 0..15 and the generation in bits 16..62, and a
table's generations go round at 2^47 - 1 (cell/sys.h, `SYS_HANDLE`;
sv/cap.c, `cap_alloc`). Every op that takes a handle decodes it
(`cap_lookup`), now with a shift of 16 and a mask of 16 bits, the same
24 instructions as before; every slot filled takes the table's next
generation, with a check of its range and a compare for the end where
there was one compare, `cap_alloc` six instructions longer. `serve`,
the doorbell's loop, lies 40 bytes later in `sv`.

The usual machine (README.md): the Garden image, Linux 7.3.3, 4 KiB
host pages, 4 CPUs, 2,048 MiB, nested under Virtualization.framework,
every boot `incognito=1`. Before: main at b84ad30. After: this change
on it. Each from its own initramfs, booted turn and turn about in one
sitting, the order flipped every round; other sessions' work ran on the
Mac, the load average 5.3 to 7.7 where it was read, higher than in
other entries, so the absolute numbers are higher than README.md's.
`tests/hello` and `tests/ping` with `tests/pong` are each build's own
images from its initramfs, with no share. Seven rounds, of which the
fourth is left out: a build of mine ran beside it.

The pair is a scratch cell that is not in the tree: one Memory
capability cloned and the clone dropped, 500 pairs pushed to a
doorbell, the clone's handle reckoned before its result is read (the
table's first free slot and its next generation), 8,000,000 pairs timed
with the counter, the count checked against a real clone at the end. It
was built against each build's own `cell/sys.h`, since the encoding is
what changed, and linked with this change's runtime objects, which
decode no handle; round 1's cell for main had been built against this
change's header by mistake, its handles reckoned wrong, and is left out
with its round. The longer pass of `NOP`s is `tests/hello`'s batched
pass made twenty times as long in a scratch cell, five passes of
20,000 doorbells of 1,000 pushed `NOP`s, since `tests/hello` prints
whole nanoseconds; eight boots of each, turn and turn about.

| Measure | Before | After |
|---|---|---|
| `tests/hello`, sync, µs per round trip, six boots | 31.23 to 32.76, median 31.82 | 30.98 to 35.47, median 31.43 |
| `tests/hello`, batched, ns per op, in whole ns, six boots | 33 to 36, median 34.5 | 33 to 38, median 34 |
| `tests/hello`, exits | 1,001,037 | 1,001,037 |
| the longer pass of `NOP`s, the best of five passes, ns per op, eight boots | 32.91 to 33.82, median 33.56 | 32.72 to 33.81, median 33.33 |
| `tests/ping` with `tests/pong`, 1,000 round trips standing, µs per round trip, six boots | 102.3 to 128.6, median 104.2 | 101.5 to 127.9, median 103.4 |
| the same, the send and the `WAIT` in one doorbell | 61.9 to 67.0, median 62.8 | 61.4 to 68.2, median 63.0 |
| the same, counted | 102.0 to 127.4, median 106.1 | 102.0 to 118.1, median 105.2 |
| a `CAP_CLONE` and the `CAP_DROP` of the clone, pushed, ns a pair, five boots | 83.4 to 88.2, median 84.9 | 84.8 to 88.3, median 85.7 |

Nothing moved beyond the boots' spread. The ring's numbers, which
decode no handle, and the ping's, which decode one at every send and
every `WAIT`'s endpoint, are the same before and after. The pair, which
is a lookup and an allocation each, is 0.8 ns more after on average
over the five rounds taken two by two (-0.9 to +2.3), inside the
spread of either column; the six instructions `cap_alloc` gained would
be about that. The longer pass says that `serve`'s 40 bytes moved the
batched op by no more than the boots differ.

What the widths mean, at the pair's 86 ns: a cell that does nothing
but clone and drop makes 2^47 - 1 handles, and so comes round to a
generation its table gave before, in 140 days. Main's end at 2^31 is
about three minutes of this cell (167 s in the run of rsms/garden#202,
`sv: bug: capability generations exhausted` and the kernel's panic);
one run of it at the real width made 2,164,261,009 handles in 191 s,
past that end, and exited 0, `sv` running on. Every capability a message brings takes a generation of
the receiver's table the same way, so a cell that floods another with
capabilities, at no more than that receiver drops them, needs months of
it to bring that table round, and nothing ends then.

## A sender's events once its handle has left

The same change has `sv` name no handle in a TAKEN or CLOSED once the
handle the send went through has left the sender's table (sv/cell.c,
`sends_forget`): every Channel capability with SEND that leaves a table
walks the cell's notes and its endpoint's peer's queue. `tests/churn`'s
2,000 Channels made and both ends dropped, three doorbells a round,
from the initramfs of this change without that walk and with it, four
boots of each in turn, the load average 5.0 to 5.3:

| Measure | Without | With |
|---|---|---|
| a Channel made and both ends dropped, ns a round | 94,721 to 98,933, median 96,837 | 94,430 to 98,917, median 95,770 |

The walk is a loop over no note and an empty queue in a round like
this, and does not show.

Not measured: a Raspberry Pi 5; a receiver's table under a flood of
capabilities from many cells, beside its own work; a drop with notes
owed or a queue of pending sends to walk.
