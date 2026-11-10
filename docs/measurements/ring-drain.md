# 2026-11-10, the ring drained at the doorbell and at a parked WAIT's resume only

docs/mailbox.md 3 and 4, decisions 19 and 17: `cell_thread` served
whatever was pending after every exit of a cell, so a slot pushed ahead
of its `WAIT` was served at a store to a closed space window, a load
from the doorbell page or a stop's kick, and the `WAIT` no longer found
its refusal in its own doorbell. Now `sv` drains at the doorbell's store
and when a `WAIT` that parked resumes; after every exit the loop tests a
flag of `sv`'s own where it compared the ring's head, in the cell's
memory, with its tail, and reads the head only at such a resume. Apple
M5 Max (Mac17,7), macOS 27.2, the Garden image (Linux 7.3.3)
nested under Virtualization.framework, 4 KiB host pages, 4 CPUs, every
boot on a clone of the store (`incognito=1`), three boots each, before
and after by turns on one kernel and one set of app images, only `sv` in
the initramfs differing. Before: `main` at 512580a, measured at PR 60's
head (41e9459), the same code. After: this change. The Mac was not idle: other sessions
booted Garden images and built beside these, its load average between 5
and 6 throughout.

| Measure | Before | After |
|---|---|---|
| `apps/ping` with `apps/pong`, standing, ns per round trip | 107,794 / 102,800 / 117,744 | 101,711 / 101,889 / 101,786 |
| the same, batched | 91,221 / 90,624 / 91,109 | 91,403 / 91,895 / 90,808 |
| the same, counted | 102,315 / 102,354 / 103,176 | 102,021 / 102,310 / 101,543 |
| ping and pong, exits per cell | 5,031 to 5,037 and 5,005 to 5,011 | 5,036 to 5,037 and 5,009 to 5,011 |
| `apps/hello`, sync, ns per round trip | 30,236 / 30,260 / 30,000 | 31,324 / 30,207 / 30,080 |
| `apps/hello`, batched, ns per op | 32 / 32 / 32 | 34 / 33 / 32 |
| `apps/hello`, exits | 1,001,035 | 1,001,035 |
| `apps/channel` beside `apps/wait`, exits | the new check fails | 261: two loads from the doorbell page and two doorbells more than PR 60's 257 |

Nothing moved: the exits are the same and the times are within what
three boots on a busy Mac spread. The 117,744 standing is one boot's
first pass, and a first set of hello boots, taken while another
session's work raised the load average to 18, is not in the table:
30,883 / 30,783 / 30,887 before and 36,989 / 31,525 / 30,942 after, the
36,989 the boot under that load; the table's set was taken after it, the
changed `sv` first in each pair. What a program can see of the change
is when a slot it pushed is served: at its doorbell, and never before.
