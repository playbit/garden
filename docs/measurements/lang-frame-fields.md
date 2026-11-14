# 2026-11-13, the tree's check: a coroutine frame's field names in a set, `lang check src` and a commit of it

The tree's check (docs/lang.md 2, "The tree's check"; lang/run.c,
`run_tree`) is what `lang check src` runs and what every commit,
fast-forward and merge of the source graph runs before it may move a
ref (docs/source.md 6). On main at aa75dad, `src/` of 803 definitions
and 30 programs, it took 5.7 s at `-O2`. Nothing in `sv` or the
cell runtime changed. The usual machine, shared with other sessions,
its one-minute load average 7.6 to 10.7 through the sitting.

**Where it went.** Step 3, a root of its own from a fresh
`check_begin` of the whole tree for each definition no program reached,
was taken for the cost when docs/measurements/l5-app-index.md was first
written. It was not there. A build of main's compiler with a clock
around each pass of each root of steps 2 and 3 (`root_checks`), one run
of `lang check src` at `-O2`:

| | roots | `check_begin` | resolve | check | stacks | coroutines | the emitter's refusals |
|---|---|---|---|---|---|---|---|
| step 2, every program | 30 | 1.2 ms | 1.1 ms | 1.2 ms | 1.6 ms | 0.3 ms | 5,875 ms: `tests.wgputest.main` 3,779, `tests.wgpubench.main` 1,214, `tests.gpugradient.main` 793, `apps.compositor.main` 85, the other 26 together 5.0 |
| step 3, every definition no program reached | 26 | 0.7 ms | 0.05 ms | 0.08 ms | 0.3 ms | 0.02 ms | |

The cost was the emitter, which step 2 runs on every program for its
refusals, its C written nowhere, and on four programs only. `lang
check src <program>` runs no emitter (lang/run.c, `run_program`), which
is why a program checked alone took some 21 ms and the cost looked
like step 3's.

**Why the emitter.** Inside a coroutine root every variable is a field
of the frame, and each new field searched the frame's text so far for
its name, so that a name two sibling scopes declare is renamed the
second time (lang/emit.c, `cvar`). The `main` of each of the four is
a coroutine root with a large frame: 21,926 fields and 468 KB of text
in `tests.wgputest.main`, 20,872 of them temporaries of the wgpu calls
inlined into it, 12,672 and 264 KB in `tests.wgpubench.main`, 10,177
and 212 KB in `tests.gpugradient.main`, 3,271 and 70 KB in
`apps.compositor.main`, against 170 or fewer in every other program.
The searches read some 5 GB for `tests.wgputest.main` alone, and a
sample of a run found 2,081 of its 2,124 stacks in `strstr` and
`strncmp`.

**The change.** The frame's field names in a set, open addressing over
the offsets of the names in the frame's text, 2^17 slots of 4 bytes:
more than the 1 MiB of a frame's text can hold fields, a field's line
being 9 bytes or more, so it never fills. It is emptied at each
coroutine root. The C of each of the 30 programs of `src/`, the
renamed fields among it, and what `lang build` writes for each of the
120 texts of the compiler's tests, 49 of which build and 21 of those
with a coroutine frame, is byte for byte what main's compiler writes.
The emitter is 512 KiB larger: the memory of a run that builds, which
the tree's check and every operation of the source graph take
(lang/run.c, `run_pass_bytes`; lang/graph.c), is 49,092,768 bytes,
from 48,568,480.

**Method.** Each operation is a process, timed around it by a Python
loop, seven rounds, the four builds turn and turn about within each
round, in the opposite order every other round; the median and the
range. The operations: `lang check src`; `lang graph <store> commit` of
a session into which `src/` was imported, on a fresh copy of the
prepared store made before the clock starts, which is the tree's check
and the commit's writes; and `lang build src tests.wgputest.main`, its
C to `/dev/null`. "Main" is the compiler at aa75dad, "the change" the
same with this change; "`-O2`" is Apple's clang at `-O2` with no
sanitizer, "the build's compiler" the same sources built as `make`
builds `_build/lang`, at `-O1` with ASan and UBSan.
The change was then put on main at fd32e0d, 808 definitions and 31
programs, whose #165 adds a program and changes the emitter: the C of
the 31 programs and of the 120 texts is again byte for byte main's,
and three runs of `lang check src` at `-O2` turn and turn about took
5,888 and 57.1 ms, medians.

| operation | main, `-O2` | the change, `-O2` | main, the build's compiler | the change, the build's compiler |
|---|---|---|---|---|
| `lang check src`, the tree's check | 5,660 ms (5,533 to 5,867) | 56.5 ms (52.2 to 60.8) | 7,821 ms (7,636 to 8,154) | 163.5 ms (152.1 to 279.9) |
| `lang graph <store> commit` of `src/` | 5,696 ms (5,535 to 6,390) | 57.7 ms (51.9 to 78.6) | 7,865 ms (7,552 to 8,376) | 172.9 ms (155.5 to 189.1) |
| `lang build src tests.wgputest.main` | 3,711 ms (3,527 to 3,793) | 23.5 ms (21.9 to 26.1) | 4,870 ms (4,842 to 5,104) | 71.1 ms (67.3 to 85.7) |

What to take from it:

- **The tree's check of `src/` is 57 ms at `-O2`, from 5.7 s**, and
  164 ms with the build's compiler, from 7.8 s. A commit through the
  source graph is that check and the commit's writes, 58 and 173 ms.
  The build of `tests.wgputest.main`'s C, which `tools/build-app.sh`
  and `make` run, is 24 ms, from 3.7 s.
- **Of the 57 ms**, the change built with a clock around each of
  `run_tree`'s three steps, the median of seven runs: step 1, every
  definition checked once and the apps folded, 1.5 ms; step 2, every
  program checked and emitted for its refusals, 52 ms, most of it the
  four programs whose C is 1.3 to 6.3 MB; step 3, 26 roots, 1.2 ms.
  The rest is the process and the tree read and parsed.
- **Step 3 needs nothing yet.** Each of its roots begins a check of
  the whole tree, about 45 µs a root on `src/` at `-O2` and this load.

Not measured: a tree whose definitions no program reaches number in
the thousands, where step 3's `check_begin` a root is the tree's size
again (the `Decision:` above `run_tree` puts it at 180 µs a root with
4,000 such definitions, under the sanitizers); `src/` has 26.
