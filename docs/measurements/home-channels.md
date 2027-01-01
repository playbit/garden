# 2026-12-31, channels that Home holds, live records

Home could run out of its 96 channel records. It took five projects and a sixth
open drawing on an ordinary desktop. By the counts below it takes three
projects with a vault, a model and the peer port. The cell ends then, and the
desktop restarts. Home now holds two records fewer for each project, and a cell
has 144.

[Garden VM on the M5 Max](README.md#november-2026-mac-setups) with 4 GiB,
EL0 without nesting, offscreen, `network=0 service=0`, a disposable store.
Main is `00a4ba1e7`. A temporary counter in `app_fixed_channel`
(`lang/native/coro.c`) printed each new high of live records, with the calls
that made them. It is not in the tree. The counted Home was built natively with
160 records, so that it could show what it needs. The fullest boot counts the
same with main at `c9e9c4a73` merged, which has the page for hosted tests.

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
from the next one on that store. Opening the Appearance page raised no row. A
model turn adds 3, seen alone, 82 to 85. It came after the run here.

An ordinary desktop, with no vault, model or peer port:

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
| Home itself, with everything in that boot | | 44 |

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
  account and a hosted test make 117 into 136. Without the peer port, as init
  has it today, that is 130.

## Why both changes

Without the two dead ends per project Home would still pass 96, and 114, which
is the most that the native runtime's stack reserve of 48 KiB allows. Dropping a
channel drops what is queued in it, so the deepest chain that the build allows
for grows by 210 bytes a record (`tools/native-stack.py`). At 144 records it
is 55,328 bytes. `RUNTIME_STACK` is now 56 KiB, enough for 153.

| Cost | |
|---|---:|
| Static memory of a native program with channels | 6,144 bytes |
| Static memory of one built through C | 5,760 bytes |
| Reserved stack of each native coroutine | 8 KiB |
| The same in the fullest Home, 28 coroutines | 224 KiB |

The reserve counts toward a cell's share. A page of it is resident only once
touched.

Holding fewer alone would mean two or three fewer for each drawing as well.
Those are the two ends of its window, its two request channels and the relay
that empties its input before it closes, and each has a use.

## Time

A longer table costs nothing at a switch since
[December 25](native-pulls.md). The scheduler looks only as far as the
highest record a cell has used. It still looks through the whole table when a
message arrives from another cell.

Two kits from one tree, one with main's 96 records and 48 KiB and one with 144
and 56 KiB, in alternating pairs of one boot each. The Mac was under other load,
75 to 88. Medians, with the quartiles:

| | Pairs | 96 | 144 |
|---|---:|---:|---:|
| `tests.ping_pong`, native | 40 | 59.8 ns (58.2–62.3) | 60.3 ns (57.9–62.1) |
| `tests.ping_pong`, through C | 32 | 25.6 ns (24.3–26.5) | 25.4 ns (24.3–26.7) |
| `tests.ping`, native, two cells | 16 | 3,613 ns (3,297–3,947) | 3,519 ns (3,326–3,730) |
| `tests.hello`, native, synchronous | 10 | 1,517 ns (1,358–1,903) | 1,401 ns (1,348–1,597) |
| `tests.hello`, native, batched | 10 | 7 ns (7–9) | 7 ns (7–8) |

The difference within a pair has a median of 0.2, 0.0, -23, 0.5 and 0 ns. The
load would hide a cost of a few percent in the two-cell figure. The walk there
is 48 records longer.

One run of `tests.ping` with 96 records printed 7.6e15 ns. It is one of the 16
above. Forty more runs of that binary printed ordinary numbers, and the cause
is not known.
