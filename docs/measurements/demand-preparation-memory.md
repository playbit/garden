# 2027-01-01, preparing a program with tables that grow, MiB and milliseconds

**An empty program is prepared in a VM of 112 MiB, where the
[prototype](demand-preparation.md) took 184 and the whole-tree reader 104.
The four programs of `src/` measured here need less than with the whole-tree
reader.** The times are the prototype's.

The prototype made three tables with an entry for each token, 36 MiB for the
most tokens of a unit. A cell pays for all of a Memory when it makes it. Now
what the names refer to is a Memory that at least doubles when a file does not
fit, and the definitions they belong to are on a data stack.

| | Commit | What it does |
|---|---|---|
| Whole tree | `c53e96d40` | Parses and declares every file, then binds what a root reaches |
| Prototype | `3981338c2` | Parses a file when a lookup consults it |
| Now | `3d9d48b50` | The same with tables that grow |

The machine, VM, workload and scripts are those of the [entry before](demand-preparation.md#setup).
Other builds kept the Mac at a load average of 60 to 90.

## Memory

The least VM in which the test cell prepares the program, in steps of 8 MiB.
Two runs gave the same.

| Tree and program | Whole tree | Prototype | Now |
|---|---:|---:|---:|
| A prelude and an empty `main` | 104 | 184 | 112 |
| The compiler, in a tree of its own files alone | 184 | 240 | 184 |
| Hello in `src/` | 328 | 216 | 152 |
| Sketch | 336 | 224 | 160 |
| The compiler | 352 | 272 | 208 |
| Home | 360 | 296 | 248 |
| These four at once | 368 | 344 | 312 |

In steps of 2 MiB the first row is 104 for the whole tree and 108 now, twice.
The table of definitions is still sized for its limit, 1 MiB. One
program at a time falls by 48 to 72 MiB from the prototype, more than the 36 of
the tables. What the rest was is not known.

A build also needs a compiler cell, which now copies the program's records
once, up to 8 MiB. This is the least VM for a whole build with one job, in
steps of 16 MiB, each found once with `tools/native-build.py --memory`.

| Tree and program | Whole tree | Now |
|---|---:|---:|
| A prelude and an empty `main` | 160 | 176 |
| Hello in `src/` | 368 | 192 |
| Sketch | 368 | 224 |
| Home | 512 | 512 |

Compiling Home sets its peak, not preparing it.

## Time

In the guest, from the framed tree to the finished records. Seven requests of
each kind in each VM, turn and turn about. The fastest of each, since the
medians moved by half under the load.

| Program | Whole tree | Prototype | Now |
|---|---:|---:|---:|
| Hello | 556 | 3.7 | 3.7 |
| Sketch | 609 | 52 | 53 |
| The compiler | 1,182 | 383 | 374 |
| Home | 1,210 | 525 | 513 |

The [chains through many files](demand-preparation.md#walking-again) took no
longer than in the prototype either: fastest of nine 30, 58 and 38 ms now
against 30, 62 and 38, and 36, 21 and 16 for the whole tree, from sending the
tree to receiving the records.

These do not compare with the entry before, which ran on a quieter Mac.
