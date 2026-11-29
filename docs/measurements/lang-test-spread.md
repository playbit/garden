# 2026-11-28, lang/test.sh spread over the CPUs: the time of the compiler's tests and where it goes

`lang/test.sh` ran one command after another and printed one line, its
last. On main (65c4c2b3) that is a minute and three quarters at the end of
`make` with nothing printed, which reads as a hang. This change has it
print a line as each part starts and deals the programs, the trees and the
files of the full-form check out to as many shells at once as the Mac has
CPUs. Nothing in the compiler, `sv`, the cell runtime or a cell changed,
and the checks are the same 788.

The Mac of the usual machine, Apple M5 Max, 18 CPUs, macOS 27.2, shared
with other sessions, two of which ran builds of their own through the
sitting: the load average of the last minute is given for each run. Nothing
was booted, so there is no kernel of ours, no guest and no nesting in
these numbers: every one is a process on macOS, whose pages are 16 KiB.
Homebrew LLVM 23.1.5 is the cell compiler, GNU make 4.4.1, and
`_build/lang` is built by Apple clang 21.0.0 at `-O1` with ASan and UBSan,
the Makefile's `HOST_FLAGS`. Timed by `/usr/bin/time -p` around the
script, three runs each, the two turn and turn about, in the order run.
"Before" is main's script on the same `_build/lang` and the same tree.

| | before | after |
|---|---|---|
| real | 119.94 / 102.43 / 105.11 s | 16.36 / 13.90 / 15.47 s |
| user | 82.96 / 71.87 / 71.79 s | 91.87 / 87.39 / 91.03 s |
| sys | 28.38 / 24.22 / 26.36 s | 42.15 / 39.68 / 42.93 s |
| load average at the run's start | 20.6 / 16.2 / 9.4 | 14.4 / 6.9 / 6.7 |
| what it printed | `lang/test.sh: 788 passed` | six lines as the parts start, then the same line |

The script runs the compiler 2,341 times, counted by a script in its
place, and the C compiler 94 times. Where main's script spends its time,
from one run of 104 s with the clock read between its parts:

| part | time |
|---|---|
| the 178 programs, `lang/test/*.g` | 17.0 s |
| the 49 trees' expect files | 7.3 s |
| the two hashes | 1.9 s |
| the app index of `src/` and its limits | 6.5 s |
| the full form of `src/` reads back, 199 files | 61.0 s |
| the full form of 45 trees of `lang/test/` reads back, 125 files | 9.8 s |
| the examples of `docs/lang.md` and `docs/lang_research.md` | 0.8 s |

What to take from it.

- Most of the time is one check. The full form of `src/` reads back with
  four runs of the compiler a file, and each run parses all of `src/`,
  199 files and 1.4 MB: 798 runs at 77 ms. Its cost grows with the files
  times the tree. `docs/measurements/host-asan-start.md` has the whole
  script at 10 s on 2026-11-10, when it ran the compiler 433 times.
- Spread, the script takes a seventh of the time and a third more CPU:
  134 s of user and system time for 98, the medians. The system time
  grows most, 42 s for 26.
- What it waits for now is the part that stays one command after another.
  One run with the time of each line: the programs start at 0 s, the
  trees at 1.9 s, the two hashes at 2.9 s, the full form in its own shell
  at 3.7 s, the app index at 5.3 s, the examples at 14.2 s, the last line
  at 14.9 s. The app index takes 8.9 s beside the full form's shells and
  6.5 s alone. It is three commits and a merge of `src/` through the
  source graph, 1.2 s each when timed alone.

Not measured: a Mac with nothing else running, another number of CPUs or
of shells, and `make` as a whole.
