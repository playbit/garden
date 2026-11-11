# 2026-11-10, L2, the two hashes of every program in `src/`

docs/lang.md 2, "The two hashes": `lang hash src apps.<name>.main`
reads and parses the whole tree, resolves and checks the program, and
prints the text hash and the code hash of its root, which is the
program's hash. The tree is 17 files and 41,532 bytes, sixteen programs.
Nothing in `sv` or the cell runtime changed. The usual machine, shared
with other sessions: its load average read 3.2 to 3.6 through the
sitting, from work that was not this. Timed around the process by a
Python loop, seven runs a program, the median and the range; the
hashing alone by `clock_gettime` around the two calls in a copy of
`lang/main.c` that is not in the tree, the median of seven. "The build's
compiler" is `_build/lang` as `make` builds it, Homebrew LLVM's clang
at `-O1` with ASan and UBSan; the `-O2` column is the same sources built
by Apple's clang with no sanitizer.

A node is a type, a constant, a global or a function instance the
program reaches; the bytes are their bodies, which is what SHA-256 runs
over once, and a few times more for the members of a cycle.

| program | nodes | bytes hashed | references | `lang hash`, the build's compiler | `lang check`, the same | `lang hash` at `-O2` | the hashing alone at `-O2`: text, code |
|---|---|---|---|---|---|---|---|
| `apps.actors.main` | 16 | 2,974 | 43 | 71 ms (70 to 80) | 71 ms | 3.6 ms (3.3 to 119.1) | 7 µs, 19 µs |
| `apps.answer.main` | 15 | 2,388 | 35 | 71 ms (70 to 72) | 71 ms | 3.5 ms (3.4 to 3.6) | 5 µs, 18 µs |
| `apps.ask.main` | 15 | 2,465 | 42 | 70 ms (69 to 72) | 70 ms | 3.6 ms (3.4 to 3.7) | 6 µs, 18 µs |
| `apps.clicker.main` | 76 | 15,761 | 284 | 71 ms (71 to 72) | 71 ms | 3.7 ms (3.5 to 3.9) | 14 µs, 53 µs |
| `apps.closed.main` | 14 | 2,368 | 40 | 71 ms (70 to 85) | 71 ms | 3.5 ms (3.2 to 3.6) | 4 µs, 17 µs |
| `apps.cogrow.main` | 18 | 3,416 | 48 | 70 ms (69 to 72) | 71 ms | 3.4 ms (3.3 to 3.6) | 5 µs, 20 µs |
| `apps.fetch.main` | 22 | 3,158 | 61 | 71 ms (70 to 73) | 72 ms | 3.6 ms (3.4 to 3.7) | 6 µs, 21 µs |
| `apps.grow.main` | 17 | 3,783 | 49 | 71 ms (70 to 72) | 71 ms | 3.5 ms (3.4 to 3.7) | 8 µs, 20 µs |
| `apps.hello.main` | 16 | 3,241 | 43 | 71 ms (69 to 72) | 71 ms | 3.4 ms (3.3 to 4.0) | 7 µs, 18 µs |
| `apps.memory.main` | 14 | 3,012 | 52 | 72 ms (71 to 72) | 71 ms | 3.5 ms (3.3 to 3.6) | 7 µs, 19 µs |
| `apps.panic.main` | 1 | 104 | 0 | 69 ms (69 to 72) | 71 ms | 3.5 ms (3.4 to 3.6) | 3 µs, 7 µs |
| `apps.ping.main` | 19 | 3,585 | 70 | 71 ms (71 to 72) | 71 ms | 3.5 ms (3.2 to 3.6) | 9 µs, 21 µs |
| `apps.pingpong.main` | 16 | 3,184 | 42 | 71 ms (71 to 72) | 71 ms | 3.6 ms (3.2 to 3.8) | 8 µs, 18 µs |
| `apps.readonly.main` | 14 | 2,561 | 40 | 71 ms (69 to 72) | 71 ms | 3.5 ms (3.2 to 3.6) | 5 µs, 20 µs |
| `apps.stacksout.main` | 15 | 2,509 | 35 | 71 ms (71 to 72) | 71 ms | 3.6 ms (3.4 to 3.7) | 4 µs, 18 µs |
| `apps.tree.main` | 18 | 3,851 | 69 | 71 ms (69 to 72) | 71 ms | 3.5 ms (3.4 to 3.6) | 8 µs, 25 µs |

| All sixteen, a process each, seven times | |
|---|---|
| the build's compiler | 1130 / 1143 / 1143 / 1146 / 1148 / 1152 / 1154 ms |
| at `-O2`, no sanitizer | 43 / 44 / 44 / 44 / 44 / 45 / 46 ms |

The hashing is 10 to 67 µs a program at `-O2`, and 20 to 143 µs in a
build with ASan and UBSan (Apple's clang, the same seven runs:
`apps.panic.main` 6 and 14 µs, `apps.clicker.main` 32 and 111 µs). It is
no part of what a hash costs: the 70 ms of the build's compiler is the
process, as `lang check` beside it shows, and the 3.5 ms at `-O2` is the
reading, parsing and checking of the tree.

Most of the build's 70 ms is not the compiler's work either. Main's
compiler (95cf03d) and this one, each built both ways and run turn and
turn about, seven runs, on `apps.hello.main`:

| `lang check src apps.hello.main`, with ASan and UBSan at `-O1` | main | here |
|---|---|---|
| built by Homebrew LLVM's clang, as `make` builds it | 70 / 71 / 71 / 71 / 72 / 72 / 205 ms | 71 / 71 / 72 / 72 / 72 / 72 / 72 ms |
| built by Apple's clang | 13 / 13 / 13 / 13 / 15 / 15 / 16 ms | 13 / 13 / 13 / 13 / 13 / 15 / 134 ms |

So this step added nothing measurable to a check or a build
(`lang build` of `apps.clicker.main`: 74 to 75 ms both, and 16 ms both),
and about 58 ms of every run of `_build/lang` is the start of Homebrew
LLVM's sanitizer runtime, which Apple's does in a few. That is every
`lang` the `Makefile` runs, sixteen a build and several hundred in
`lang/test.sh`. Not changed here.

The runs of 119, 134 and 205 ms are single runs among seven, on a
machine doing other work.

Not measured: a tree larger than `src/`; `lang hash` in a cell, which
is G1's; the Pi.
