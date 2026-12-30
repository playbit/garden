# 2026-12-29, one search for the programs Home starts, seconds

**The first G file opened on a new Garden took 1.54 s instead of 4.64 s, and
the first New Project 0.29 s instead of 1.83 s.** Home starts its own programs
by code hash. For each one Source read all of `main`, checked it and hashed
functions until one matched, then read the tree again to build it. Now it
hashes every `main` first and remembers which definition each was, so
that only the first program is searched for.

| s, median and range of eight | Before | After | Paired difference |
|---|---:|---:|---:|
| New Project, to its files | 1.83 (1.75 to 2.04) | 0.29 (0.28 to 0.37) | 1.49 (1.46 to 1.75) |
| First G file, from **Open** to its controls | 4.64 (4.50 to 5.02) | 1.54 (1.50 to 1.56) | 3.12 (2.96 to 3.46) |
| Compiling the five programs of the whole run | 1.45 (1.42 to 1.55) | 1.45 (1.42 to 1.46) | |

The compiler does the same work. Three of the five programs are compiled
after the press on **Open**: the check of constants, the starter and the text
editor. The other two are the drawings volume, at the start of Home, and the
projects program, at New Project. The start of Home makes the one search that is left.
Its time is not in the table. Only the first open of a disk compiles, so later
opens and restarts are as before.

What Source remembers takes 64 KiB of its memory. Its binary grew from
1,296,648 to 1,297,480 bytes.

## Setup

"Before" is `025d20d3a`. "After" adds this change, and nothing else in the two
trees differs. Each was packaged with `host/macos/package.sh`. Apple M5 Max,
macOS 27.2, 16 KiB host pages, [the usual VM](README.md#the-usual-machine)
with installed Garden's own memory, EL0, no nesting. Every run installed a
new disk, made the project **Weather** and opened its `app.g`. The two took turns and swapped which
went first. The Mac was shared, with a load of 5 to 8.
The last line of the change came after the timing. It clears the diagnostics of
other programs once the requested one is found.
