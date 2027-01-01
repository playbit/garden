# 2026-12-30, holding a kept drawing's programs, ms to its first frame

[Keep Offline](../home.md) kept a program's source
and assets. It now also holds the binaries that open the drawing. This compares
main at 52c794a23 with the change at 015dbcc8e.

The quantity is the time from sending Return on a closed drawing in Home to
the first tree that shows its page, polled through the agent port. It includes
two or more runs of the `garden` command, tens of ms together. Each sample is
a fresh boot of a clone of one installed disk with three drawings, whose
program was kept with Home's own control. The builds alternated, and swapped
order every pair. "Collected" ran `garden collect` before that boot. "No
compiler" is an image without the compiler and its grants. No boot had a
network.

| Before the open | main, median (range) | jobs | change, median (range) | jobs |
|---|---:|---:|---:|---:|
| Nothing removed | 92 (57 to 107) | 0 | 85 (56 to 103) | 0 |
| Collected | 644 (599 to 704) | 2 | 82 (71 to 97) | 0 |
| Collected, no compiler | refused, 2 of 2 | 0 | 82 (56 to 102) | 0 |

Twenty-four samples a build in the first row and eight in the others, except
main without a compiler. Two earlier sets of eight for the first row had the
change 14 and 16 ms slower, so it was measured again with more. That set has
it faster in 18 of 24 pairs. The change makes no claim there. The two jobs are the editor
and the separate view program it can start.

Machine: the [M5 Max Garden VM](README.md#november-2026-mac-setups) with cells as
EL0 processes, on AC power, with an offscreen display at 60 Hz. The Mac was
shared, with a load average of 9 to 12.
The cases are those of [tests/home-offline.py](../running.md#reopen-kept-drawings-offline).
