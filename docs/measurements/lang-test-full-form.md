# 2026-11-29, lang/test.sh reads the full form back a tree at a time: the script's time and its runs of the compiler

`lang/test.sh` checks that a tree with every file in its full form is the
same tree. On main (aa532ad9) that is four runs of the compiler a file,
and every run parses the file's whole tree. This change gives `lang fmt`
and `lang full` a directory to render, every file under it in one run, and
has the script make and read back a tree's copy in six runs whatever the
tree holds. Nothing in `sv`, the cell runtime or a cell changed. The
checks are main's 788 and three more, the blocks of
`lang/test/tree_short/expect` that pin the new form.

The Mac of the usual machine, Apple M5 Max, 18 CPUs, macOS 27.2, shared
with other sessions, which ran builds of their own through the sitting:
the load average of the last minute is given for each run. Nothing was
booted, so there is no kernel of ours, no guest and no nesting in these
numbers: every one is a process on macOS, whose pages are 16 KiB.
Homebrew LLVM 23.1.5 is the cell compiler, GNU make 4.4.1, and
`_build/lang` is built by Apple clang 21.0.0 at `-O1` with ASan and UBSan,
the Makefile's `HOST_FLAGS`.

Two checkouts side by side, main's and this change's, each with the
`_build/lang` the Makefile built from its sources. Timed by
`/usr/bin/time -p` around the script, three runs each, the two turn and
turn about, main's first, one script at a time. The runs of the compiler
were counted in a run of their own, by a script in the compiler's place
that wrote a line and ran it.

| | before | after |
|---|---|---|
| real | 17.93 / 14.65 / 14.38 s | 14.41 / 11.98 / 12.12 s |
| user | 98.77 / 95.20 / 94.46 s | 31.98 / 29.51 / 29.92 s |
| sys | 44.06 / 45.31 / 46.34 s | 19.38 / 19.75 / 20.69 s |
| load average at the run's start | 13.5 / 13.4 / 11.5 | 14.2 / 12.6 / 12.9 |
| runs of the compiler | 2,377 | 1,232 |
| of them `fmt`, `full`, `check` | 963, 697, 345 | 391, 124, 345 |
| of them the full-form check's | 1,473: 49 trees tried, four for each of 333 files, two for each of 46 trees | 325: 49 trees tried, six for each of 46 trees |
| what it printed last | `lang/test.sh: 788 passed` | `lang/test.sh: 791 passed` |

Three of the after's runs and of its 791 are the new blocks. This
change's script and compiler on main's `lang/test/` print 788.

Where a run's time goes, one run of each with the clock read at every
line, seconds from the first. The load average was 11.5 at the start of
main's and 11.0 at the start of this change's.

| line | before | after |
|---|---|---|
| the programs | 0.00 | 0.00 |
| the trees | 1.76 | 1.76 |
| the two hashes | 2.68 | 2.68 |
| the full form, in a shell beside what follows | 3.43 | 3.36 |
| the app index of `src/` | 4.93 | 4.51 |
| the examples of the documents | 13.46 | 11.24 |
| the last line | 14.17 | 11.93 |
| the full-form shell ended | 11.98 | 7.02 |

One run of the compiler on `src/`, 208 files and 1.4 MB, alone, three
runs each:

| run | time |
|---|---|
| `lang full src src/prelude.g`, one file | 0.06 / 0.06 / 0.07 s |
| `lang full src src/`, every file | 0.10 / 0.09 / 0.09 s |
| `lang fmt src src/`, every file | 0.09 / 0.09 / 0.09 s |
| `lang check src` | 1.14 / 1.16 / 1.20 s |

What to take from it.

- The full-form check's runs no longer grow with the files. `src/` was
  834 runs, four for each of its 208 files and the two checks, and is six.
  The script runs the compiler half as often.
- The script takes a third of the CPU time, 51 s of user and system time
  for 141, the medians of the runs' sums. The check was most of what the
  script asked of the Mac.
- It ends 2.5 s sooner, 12.12 s for 14.65, the medians. The check ran
  beside the parts that go one command after another, and those are what
  the script waits for: the app index of `src/` took 6.7 s of the clocked
  run's 11.9 s. It took 8.5 s beside main's check, whose shell ended 8.6 s
  after it began where this change's ended after 3.7 s.
- Rendering every file of `src/` costs 0.03 s more than rendering one. The
  parse of the tree is the rest of a run, which is why a run a file cost
  what it did.
- Of the six runs of `src/`, the two checks are 2.3 s and the four
  renderings 0.4 s. The check of a tree and of its copy is now most of the
  full-form check's time.

Not measured: a Mac with nothing else running, another number of CPUs or
of shells, the app index by itself, and `make` as a whole.
