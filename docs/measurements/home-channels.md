# 2026-12-31, channels that Home holds, live records

Home could run out of its 96 channel records. It took five projects and a sixth
open drawing on an ordinary desktop. By the counts below it takes three
projects with a vault, a model and the peer port. The cell ends then, and the
desktop restarts. Home now holds two records fewer for each project, and a cell has 144.

[Garden VM on the M5 Max](README.md#november-2026-mac-setups) with 4 GiB,
EL0 without nesting, offscreen, `network=0 service=0`, a disposable store.
Main is `00a4ba1e7`. A temporary counter in `app_fixed_channel`
(`lang/native/coro.c`) printed each new high of live records, with the calls
that made them. It is not in the tree. The counted Home was built natively with
160 records, so that it could show what it needs.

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
unchanged one that `gmake` builds through C.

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

- **The account.** Init takes `gardenap=` or `peer=`, not both. By reading the
  source the account adds 2.
- **An agents' test.** Only a person can allow one, and a boot with a person's
  script builds nothing. By reading the source it adds 3, as a run does.
- **Two paired Gardens.** What a pairing needs is in the cell with the port.
  Home's 6 for that cell, the port and its secrets are in the boot above.
- **A test on a Playbit worker** (playbit/garden#1061, not merged). By reading
  its source it adds 3 with the service and 4 during a run.
- **All of it at one moment.** With these, a model turn during a run and a
  program being prepared, the sum is about 135.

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

TIMES
