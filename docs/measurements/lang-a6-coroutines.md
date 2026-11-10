# 2026-11-07, lang A6, coroutines and channels in a cell

The compiler emits the coroutines and channels of docs/lang.md 4 inside
one cell: a coroutine started by `go` is a state machine over a frame in
a table of fixed-size slots, a channel is a record and a buffer in the
cell's own tables, and the scheduler is a run queue in generated C
(docs/lang_plan.md A6). Nothing under `cell/` or `sv/` changed, so every
C app is the same image as at M4 step 3. Same machine and image as A5:
Apple M5 Max, macOS 27.2, the Garden image under Virtualization.framework
with nested virtualization, our kernel with 4 KiB pages and
`thp_anon=2M:always` from `run.sh`; `CNTFRQ_EL0` is 24 MHz, so one tick
is 41.7 ns and a per-round-trip number is an average. `apps/pingpong.g`
takes the number, three boots, each image alone in its boot: two
coroutines exchange 1,000,000 values over two unbuffered channels, so a
round trip is two sends that each wait for their receiver, two handoffs
and two returns to the scheduler. The exit count `sv` prints is the
check on `WAIT`: a program in one cell makes no exits beyond its writes,
its exit and the two the runtime makes at init.

| Measurement | Result, three boots |
|---|---|
| 1,000,000 round trips between two coroutines over two unbuffered channels | 388,486, 395,425 and 391,864 ticks: 16,187, 16,476 and 16,328 µs; 16.18, 16.47 and 16.32 ns per round trip |
| `apps/pingpong.g`, 58,832 bytes | the lines at its top; 16 exits: 12 writes, the exit, the runtime's 2 at init; 0 `WAIT`s; exit 0, 18 to 19 ms wall |
| `apps/fetch.g`, 58,688 bytes | `fetch: 100 200`, `fetch: ok`; 9 exits: 6 writes, the exit, 2; 0 `WAIT`s; three boots the same |
| `apps/actors.g`, 58,696 bytes | `actors: 10 20 30`, `actors: the worker ended`; 12 exits: 9 writes, the exit, 2; 0 `WAIT`s; three boots the same |
| `apps/closed.g`, 54,192 bytes | `closed: sending on a closed channel`, `main:4 send on a closed channel`, then the BRK fault record; three boots the same |
| a deadlocked program (main awaits a coroutine parked on a recv, a third parked in a select on two channels) | `fatal: every coroutine is asleep`, then `main: await of sink`, `picker: select on channel 2, 3`, `sink: recv on channel 1`; exit 2 |
| `apps/hello.g` after, 54,048 bytes | 31,138 ns per sync round trip, 32 ns batched, 1,001,035 exits |
| `apps/tree.g`, `apps/memory.g`, `apps/grow.g`, `apps/panic.g` | the lines at their tops: unchanged |
| `apps/hello` and every other C app | unchanged images: nothing under `cell/`, `sv/` or `build.sh`'s C path changed |

A round trip between two coroutines costs 16.3 ns, about 390 cycles of
work that is all inside the cell: four calls into the generated
runtime, two direct handoffs through the channels' queues (the sender
copies 8 bytes to where the parked receiver's frame expects them and
wakes it), two returns to the scheduler and two switches back into the
coroutines at their resume points, with every local of both coroutines
a field of its frame. No `WAIT` happens, since nothing in A6 waits on a
completion-queue event: the scheduler's quiescence rule has the branch
and no producer until A7's messages. This is the number the mailbox's
in-cell path has to match: `apps/ping` with `apps/pong` through `sv`
cost 102,389 ns a round trip at M4 step 2, six thousand times more, so
an in-cell channel that goes through `sv` would be a different language.
hello.g is inside M1's range with the same exit count; its C is
unchanged except that the emitted header names A6, since a program
without coroutines gets no scheduler and no frame. Every image in the
language is 4.4 KiB larger than at A5 for the reason every image is since
M4 step 3: `cell/scene.c` and `lib/sha256.c` are in the runtime.
