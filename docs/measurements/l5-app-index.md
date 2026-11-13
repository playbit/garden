# 2026-11-13, L5, the app index: a commit with it and without, and apps from it and by the scan

docs/source.md 11: every advance of a ref folds the constants of `App`
at its new head after step 1 of the tree's check, each constant's
record laid out with its program's code hash, and writes the ref's
entries of the app index in root 1 of the graph's store; `apps` lists
them, rebuilding the index by that scan when its header does not name
the ref's head. These are its costs on the Mac, `lang graph` on a store
in a file. Nothing in `sv` or the cell runtime changed. The usual
machine, shared with other sessions, its load average 3.4 to 4.2
through the sitting.

Two trees:

- **`src/`**, 525 definitions and 27 programs, one app:
  `tests.clicker.APP`.
- **1,000 apps**: `src/prelude.g` and `src/scene.g`, then 20 namespaces
  of 50 apps, each a program, `fn run<i> = { let out, inbox = endpoint
  scene.Msg; exit <k>; };`, and a constant of `App` that names it;
  2,015 definitions and 1,000 programs.

Each tree is imported into a store and committed, then one definition is
put again in a session: on `src/`, `tests.clicker.what` with another
panic message, which `tests.clicker.main` reaches, so that the app's
entry changes; on the 1,000 apps, `m.a7.run12` with another exit
status, so that one entry of the thousand changes. The commit of that
session is what is timed.

Two builds, both Apple's clang at `-O2` with no sanitizer: "with", the
commit that brings the index (`lang: the app index, written with every
advance of a ref; apps`), and "without", the commit before it, which
has `prog`, the constants of a record and `App` but writes no index.
Each operation is a process, `lang graph <store> <operation>`, on a copy
of the prepared store made before the clock starts: it locks the store,
reads its file whole, runs the operation and writes the file back when
it changed. Timed around the process by a Python loop, seven rounds,
the builds and the two trees turn and turn about within a round; the
median and the range.

| operation | `src/`, without | `src/`, with | 1,000 apps, without | 1,000 apps, with |
|---|---|---|---|---|
| `commit` of one definition | 4,416 ms (4,326 to 4,480) | 4,421 ms (4,310 to 4,478) | 130.4 ms (128.3 to 135.8) | 134.8 ms (132.7 to 139.6) |
| `apps main` from the index | | 3.5 ms (2.9 to 3.6) | | 4.1 ms (3.9 to 4.2) |
| `apps main` by the scan, on the store "without" made, which has no index: step 1 of the check, the fold and the index written | | 5.9 ms (5.3 to 6.1) | | 8.9 ms (8.5 to 9.5) |

What to take from it:

- **The index costs a commit 4.4 ms at 1,000 apps**, 3 per cent: the
  fold, which hashes each app's program in the checker that step 1 of
  the check has already filled, and the ref's range of 1,000 entries
  read and the one that changed put again. On `src/`, with one app, it
  is below what the rounds resolve.
- **A commit is its tree's check.** The 1,000 apps are 1,000 programs,
  and step 2 of the check holds each to the whole-program checks, a
  function a `prog` names as a `main`: that is most of the 130 ms with or
  without the index.
- **`apps` from the index is a process and a range**: 3.5 ms with one
  entry, 4.1 with a thousand, the thousand lines decoded, sorted and
  printed among it. The scan, a store with no index, adds step 1 of the
  check and the fold: 2.4 ms on `src/`, 4.8 ms on the 1,000 apps, with
  the index then written; the next `apps` reads it.
- **The store** is one block, 2 MiB, in each case: the index of 1,000
  apps is 1,000 entries of 417 to 419 bytes in root 1, 418,300 bytes,
  and a header of 40.

**The check of `src/` is slow, and not because of this step.**
`lang check src` at `-O2` takes 4.2 s on main (`d32442b`, 522
definitions) and on this branch alike, where it took 1.85 s at `b8f4821`
with 324 definitions, while each program of `src/` checked alone takes
about 21 ms. So nearly all of a commit of `src/` is
step 3 of the tree's check, which checks every definition no program
reaches as a root of its own from a fresh `check_begin` of the whole
tree (docs/lang.md 2, "The tree's check"): roots times the tree, which
the 198 definitions added to `src/` since `b8f4821`, 110 of them
`src/wgpu/`'s, made 2.4 times as long. That is a
change of its own; this entry records it because every commit through
the graph pays it.

Not measured: the same with the build's compiler, under ASan and UBSan,
which is about three times slower throughout (docs/measurements/l4-merge.md)
and whose commit of `src/` is the same check; an index of thousands of
refs; a fold past its limits, 4,096 apps or 4 MiB of entries, which
refuses the advance.
