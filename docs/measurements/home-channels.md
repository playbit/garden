# 2026-12-31, channels that Home holds, live records

Home could run out of its 96 channel records. It took five projects and a sixth
open drawing on an ordinary desktop. By the counts below it takes three
projects with a vault, a model and the peer port. The cell ends then, and the
desktop restarts. Home now holds two records fewer for each project, and a cell
has 152.

[Garden VM on the M5 Max](README.md#november-2026-mac-setups) with 4 GiB,
EL0 without nesting, offscreen, `network=0 service=0`, a disposable store.
Main is `00a4ba1e7`. A temporary counter in `app_fixed_channel`
(`lang/native/coro.c`) printed each new high of live records, with the calls
that made them. It is not in the tree. The counted Home was built natively with
160 records, so that it could show what it needs. The fullest boot counts the
same with main at `c9e9c4a73` merged, which has the page for hosted tests. It
also counts the same with main at `38c4d307a`, on January 1.

## The fullest boot

One boot with the gateway, Source, the clipboard, the vault, the peer port with
the cell for paired Gardens, and `tests.llm_probe` as the model. Each row adds
to the one above. A number is the highest count so far, which includes what was
held only for a moment.

| | Main | Now |
|---|---:|---:|
| First screen | 43 | 42 |
| One project | 49 | 47 |
| Eight projects, which is the most | 84 | 68 |
| Six drawings, which is the most | 126 | 110 |
| A review | 130 | 114 |
| A run, whose window finds no room | 133 | 117 |

Main's first three rows are from the boot that made the projects, and the rest
from the next one on that store. Here a model turn and the Appearance page
raised no row, as they came after the run. Alone a turn adds 3, 82 to 85.

Those stores were fresh. Home keeps a session of two records with the file of
each settings document it follows, and has none before the document is saved.
The same boot again, now with the clock and the colors saved and a theme of
one's own in use:

| | Now |
|---|---:|
| First screen | 43 |
| Eight projects | 72 |
| Six drawings | 114 |
| A review | 118 |
| A run | 121 |
| A model turn, with the Appearance page open | 122 |

Two documents hold 4 for good. The page follows the theme as well and holds 2
while it is open. Main would reach 137.

An ordinary desktop, with no vault, model or peer port and nothing saved:

| | Main | Now |
|---|---:|---:|
| First screen | 33 | 33 |
| Three projects | 49 | 43 |
| Three projects and six drawings | 90 | |
| Five projects | 59 | 49 |
| Five projects and five drawings | 93 | 83 |
| Five projects and six drawings | the cell ends | 90 |

With main's own 96 records the last row ended Home with `channel: more than
G_CHANNELS_MAX channels live at once`, both in the counted Home and in the
unchanged one that `gmake` builds through C. `tests/home-settings.py` now opens
six drawings and then makes eight projects. Main's Home ends there at the fifth
project.

## A test on a Playbit worker

Home with an account in memory and a hosting service in its own cell, as
`tests/home-hosted.py` starts it (playbit/garden#1061), with one project and no
drawing. That service holds only the other ends of Home's channels.

| | Now |
|---|---:|
| Signed in | 37 |
| The page is open | 43 |
| A test runs, or ran | 45 |

So a run adds up to 8. The way to the service and the two channels that wake
its keeper are 3 more, in every boot with the access point's client. A build of
the test first, in a boot without the project, went no higher than 42.

## Who holds them

| | Each | At most |
|---|---:|---:|
| An open drawing | 7 | 42 |
| A project, on main | 5 | 40 |
| A project, now | 3 | 24 |
| Home itself, with everything in that boot and its settings saved | | 48 |

A project's five were its root, its orders, the way to link it, and two sender
ends that `watch` only kept because they were in scope for as long as the
project's cell runs.

## What was not measured

- **The account with everything else.** Init takes `gardenap=` or `peer=`, not
  both. By reading the source the account adds 2, and the hosted test's 11 need
  it. Home holds 6 for the peer port, which such a boot has not.
- **An agents' test.** Only a person can allow one, and a boot with a person's
  script builds nothing. By reading the source it adds 3, as a run does.
- **Two paired Gardens.** What a pairing needs is in the cell with the port.
  Home's 6 for that cell, the port and its secrets are in the boot above.
- **All of it at one moment.** A model turn during a run, an agents' test, the
  account, a hosted test and the page of a saved theme make 121 into 142. Two
  brief uses can fall on the same moment, by reading the source. Starting a
  program from its hash holds 2, preparing another Sketch to try holds 2 and
  trying closed drawings with it holds 3. That is 149.
- **Keep Offline.** No drawing in these boots had its program kept. By reading
  the source Home holds 1 from the first time it asks init about one
  (`sys.home.devices`), and 1 more for each answer that it waits for, a check
  and a Keep Offline. That makes 152 in all, or 146 without the peer port, as
  init has it today. Other brief uses may have been missed.

## Why both changes

Without the two dead ends per project Home would still pass 96, and 114, which
is the most that the native runtime's stack reserve of 48 KiB allows. Dropping a
channel drops what is queued in it, so the deepest chain that the build allows
for grows by 208 bytes a record (`tools/native-stack.py`). At 152 records it
is 57,008 bytes. `RUNTIME_STACK` is now 60 KiB, enough for 173, with 4,432 bytes
to spare for changes to the runtime. With 96 records 48 KiB left about 3.8 KB.
56 KiB would have been enough too, with 336 bytes to spare.

| Cost | |
|---|---:|
| Static memory of a native program with channels | 7,168 bytes |
| Static memory of one built through C | 6,720 bytes |
| Reserved stack of each native coroutine | 12 KiB |
| The same in the fullest Home, 28 coroutines | 336 KiB |

The reserve counts toward a cell's share. A page of it is resident only once
touched. A coroutine whose stack is erased when it ends erases the reserve too,
which was not measured. Garden's own programs are built natively since January 1
(playbit/garden#1084), so this holds for each of them.

Holding fewer alone would mean two or three fewer for each drawing as well.
Those are the two ends of its window, its two request channels and the relay
that empties its input before it closes, and each has a use.

## Time

A longer table costs nothing at a switch since
[December 25](native-pulls.md). The scheduler looks only as far as the
highest record a cell has used. It still looks through the whole table when a
message arrives from another cell.

Two kits from one tree, one with main's 96 records and 48 KiB and one with 152
and 56 KiB, in alternating pairs of one boot each. The reserve went to 60 KiB
afterwards, which a switch does not read. The Mac was under other
load, 81 to 84. Native builds, medians with the quartiles:

| | Pairs | 96 | 152 |
|---|---:|---:|---:|
| `tests.ping_pong` | 40 | 66.9 ns (65.0–68.5) | 67.5 ns (64.8–69.6) |
| `tests.ping`, two cells | 16 | 3,996 ns (3,474–4,199) | 3,915 ns (3,484–4,079) |
| `tests.hello`, synchronous | 10 | 1,273 ns (1,199–1,321) | 1,277 ns (1,210–1,365) |
| `tests.hello`, batched | 10 | 7 ns (6–7) | 6.5 ns (6–7) |

The difference within a pair has a median of 0.9, 4, -4 and 0 ns. The load
would hide a cost of a few percent in the two-cell figure. The walk there is 56
records longer.

An earlier round of the same with 144 records agrees. Built through C,
`tests.ping_pong` took 25.6 ns with 96 and 25.4 ns with 144 in it, 32 pairs. One
run of `tests.ping` with 96 records printed 7.6e15 ns there. Forty more runs of
that binary printed ordinary numbers, and the cause is not known.
