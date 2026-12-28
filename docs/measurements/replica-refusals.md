# 2026-12-27, saves and copies the replica explorer had never seen refused

[Lines reached](replica-exploration.md#coverage) said that the
[replica explorer](../sim.md#replicas) covered 73 to 92 % of the code for
branches. The lines it did not reach were mostly the ones that refuse. Counted
that way, no save of an open file had ever been refused, because the explorer
opened and saved in one step. It now also keeps files open while others save,
and copies files between branches.

The filesystem is that of `ed21884b9` for the outcomes, `d33b36613` for the
planted bugs and `cf17a47b5` for the seeds. No VM and no cell. "Before" is the
explorer of the same commit. The Macs were shared.

## Outcomes reached

The same clang coverage as before, with one counter shared by all devices, so
that one whose power goes still counts (`%c` in `LLVM_PROFILE_FILE`). An outcome
is a place in the emitted C that returns or picks a status. The run is the
build's.

| | Before | Now |
|---|---:|---:|
| `checkclose`, which decides on a save of an open file | 5 of 26 | 11 of 26 |
| Functions of the service that never ran | 188 of 493 | 184 of 493 |

What is left in `checkclose` is about accounts, links to other files and limits.
Of the functions that never ran, most are for accounts, private contents and
files larger than one block.

## Planted bugs

Each was put into a copy of the source. A copy without one passed. The
explorer finds 51 of 55, up from 34 of 36. Eight of the new ones are from reviews.
The explorer let five of those through until its checks were made stricter.

| New bug | Found by 1,000 seeds | By a kept scenario |
|---|---|---|
| A file changed since it was opened is saved over | yes | yes |
| A new file is saved over another of its name | yes | yes |
| `EXCLUSIVE` is forgotten | yes | yes |
| A new file ignores a folder made on its way | no | yes |
| An open file is saved over a save that lost to the one shown | yes | yes |
| Any save since the file was opened is a conflict | yes | yes |
| A copy between branches loses the file's kind | yes | yes |
| A copy replaces a folder that has files | yes | no |
| A copy is acknowledged before it is durable | yes | yes |
| A refused copy takes away contents that other files share | no | yes |
| A file is saved over another one of its name | yes | yes |
| Two saves of other files refuse a save | yes | yes |
| A file changed and changed back is saved over | yes | yes |
| A copy brings a file that its source does not have | yes | no |
| A copy writes in memory that it was given to read | yes | yes |
| A moved file can't be saved over | yes | no |
| A publication that brings only other files refuses a save | no | yes |
| Two devices move a file to the same place, and it can't be saved over | no | no |
| A file that got its old revision back is saved over | no | no |

Two of the four that it does not find are
[as before](replica-exploration.md#planted-bugs). The last two in the table are
allowed. To tell the first of them from a change of the kind and back, the devices
would have to list more. The second loses nothing, as the file is what the
program opened.

## Cost

| Mac mini, M4 Pro, shared | Time |
|---|---:|
| Kept scenarios, each order and a stop at each write: 10,530 scenarios | 34.6 s, 233 s CPU |
| `explore 1 1000` | 7.2 s, 44 s CPU |
| `explore`, 100,000 new seeds, half on each of two minis, at the lowest priority | 14 and 29 min |

Nothing failed in the 100,000. They are 2,755,785 operations with 36,527 power
cuts. Of the saves of open files, 22,709 succeeded, 6,365 were a `Conflict`,
1,086 `Occupied` and 963 `Missing`.

The same machine and flags as [the first entry](replica-exploration.md), whose
6,512 kept scenarios took 23.1 s.
