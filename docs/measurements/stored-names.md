# 2026-12-31, reading a stored program by its name, objects, tokens and time

Experiment C of [the three comparisons](../source_plan.md#measuring-namespace-loading).
A build of `tests.hello.main` after an edit took 23 ms when Source read only
that program, against 1,338 ms today. Home's took 3.8 s against 4.9 s, since
Home reaches a third of the tree and is then compiled. Every executable was
the same.

**Do not ship it.** To refuse every record that a whole read refuses, the
prototype repeats G's name lookup in C. The G frontend must do that lookup
itself. Without it one inconsistent record builds the wrong program.
[What to do instead](#recommendation)

The control is `dbbf751a5`. The prototype is [`b33e4e11a`](https://github.com/playbit/garden/tree/b33e4e11a/tools/stored-names)
on `claude/stored-names-prototype`, with its commands and results.

## What it does

`share_named` opens the namespaces above the name and takes the source hash the
last one holds. It reads that closure with the
[reader of pinned requests](../../lang/share.c). Three checks tie the closure
to the tree:

1. Each member has the source hash that the tree gives its full name.
2. Members stand in the tree's order, which numbers them and orders errors.
3. A name that resolves to nothing is looked up in the tree, outward from where
   it is written. Finding a definition there refuses the build.

Nothing is cached and no stored format changes.

## What a build reads

One count per program on the Mac host, which is exact. `src/` held 15,364 definitions in 725
namespaces. Objects and bytes
are those of the first read, before the cache is asked. Peak tokens and nodes
are of one unit, which a build parses four times on both sides.

| Program | Objects read | Bytes read | Peak tokens | Nodes | Model text |
|---|---:|---:|---:|---:|---:|
| Any, whole tree | 31,454 | 15,612,889 | 2,459,267 | 1,523,623 | 9,679,859 |
| `tests.hello.main` | 66 | 45,046 | 887 | 590 | 5,307 |
| `sketch.main` | 1,551 | 510,769 | 70,357 | 43,635 | 277,454 |
| `sys.home.main` | 14,375 | 5,642,524 | 833,983 | 500,753 | 3,189,782 |
| `sys.home.session` | 14,842 | 5,849,202 | 865,388 | 519,193 | 3,304,805 |

Later steps read the closure again on both sides. A whole build read 31,538
objects for Hello today and 150 by name, and 57,910 and 40,831 for Home.

## Time and memory

Through `garden src` on the Mac, CLI included. Milliseconds, medians of three
boots with the range. "Kept" found its executable in the cache (nine requests).

| Step | Hello, whole | Hello, by name | Sketch, whole | Sketch, by name | Home, whole | Home, by name |
|---|---:|---:|---:|---:|---:|---:|
| First build | 1,536 (1,476–3,138) | 67 (65–76) | 1,822 (1,790–1,842) | 476 (459–656) | 4,349 (4,008–5,032) | 4,207 (4,063–4,378) |
| Kept | 494 (474–733) | 14 (9–22) | 486 (451–540) | 36 (30–68) | 563 (492–904) | 328 (282–429) |
| Draft after an edit | 1,338 (1,326–1,380) | 23 (20–25) | 1,717 (1,708–1,779) | 372 (368–412) | 4,938 (4,167–5,020) | 3,760 (3,688–3,893) |
| Older commit after a restart | 1,489 (1,487–1,494) | 71 (68–80) | 2,074 (1,767–2,164) | 457 (417–1,113) | 4,883 (4,658–5,378) | 3,635 (3,559–4,002) |
| `show` right after a build | 390 (386–416) | 447 (432–469) | 383 (364–398) | 439 (434–470) | 494 (342–519) | 441 (424–461) |
| `show` again | 11 (10–16) | 9 (8–11) | 10 (9–13) | 10 (9–11) | 10 (7–59) | 12 (10–15) |
| Source's memory, MiB | 290 | 206 | 290 | 208 | 290 | 234 |

**Browsing does not get faster.** Any build drops the tree that browsing keeps,
so the next `show` reads it whole in both. For Hello and Sketch it took about
55 ms longer by name, probably because nothing had read the tree in that boot yet.
Source's memory is what it held after a restart and one build, before any
browsing. Importing `src/`
took 3.0 s in both, one run each, and is in no row.

## The answers compared

- **All 382 programs in `src/`**, on the host: the same status, source hash,
  code hash, requirements, compiler input and diagnostics.
- **Small trees**, on the host and under ASan and UBSan: unresolved and retired
  names, a broken unrelated program, a reachable error, several errors in
  order, recursion, persistent data with a required initializer, a changed
  child, a moved ref, an older commit and text-only trees.
- **Both images**, 28 steps: the same edits, builds and errors, a build of the
  runtime, `main` moving while it is built, and a restart. Executables are
  compared by SHA-256.
- **Damage**: each stored object missing or altered, and each entry and edge
  swapped or removed, in three programs. Out of 619 damaged trees no build gave
  a different program. Those that still built had their damage outside the
  closure.

Two differences are intended. Damage or an error elsewhere in the tree no
longer stops a build. The cases show it once without damage: a prelude that
declares a builtin this compiler lacks fails every program today, and by name
fails only its callers.

Three planted bugs were each seen by several cases. Without check 1, 107 cases
differed. Without check 2, 58 did. Without check 3, 9 did. Eight of those nine
changed only the diagnostic. In the ninth, the tree defines a function with a
builtin's name while the caller's record has no reference to it. A
[definition hides a builtin](../source.md#13-decisions), so the whole read refuses that tree.
Without the check it built a program that calls the builtin.

## Older forms

A **text-only** definition, kind 1, records no references. Only the
[whole tree](../store.md) says what its names mean, so the prototype reads
it whole. Today's builds then refuse to compile it, since the
[build's own closure reader](../../lang/share.c) needs bound definitions. A
named build of such a tree works only if its executable is already in the cache.
Every other stored form supports the direct lookup.

## What could be deleted, and what still needs it

| Whole-tree read | By name |
|---|---|
| `source_build`, a draft root and a ref's root in [apps/source.c](../../apps/source.c) | **Deletable**, two calls |
| `graph_hash` of one definition in [lang/graph.c](../../lang/graph.c) | Possible with the same lookup. Not tried |
| `find_tree`, where init asks by code hash | Needed. No namespace records a code hash |
| `graph_tree_valid`, before a commit or a merge moves a ref | Needed. It is the check of the whole tree |
| `session_tree`, `move` and a directory's import | Needed. Structural writes rebind every name |
| `graph_show`, `graph_definition`, `graph_find`, `graph_list`, `graph_namespace` | Needed by browsing and discovery |
| `graph_check`, `graph_export`, `graph_diff`, `graph_tree`, the merge | Needed by whole checks and review |

**No retained-tree bookkeeping goes with the two calls.** Builds never use the
tree that browsing keeps. `read_kept` and `read_root` serve `show`, `find` and
`list`. `read_resolved` and the branch of `read_begin` that parses a kept tree
again exist because `graph_hash` reads without resolving. They could go if it
also moved. `closure_kept` serves builds by code hash.

## Recommendation

**Stop here.** The prototype adds 314 lines of C to delete two calls. Nearly half
are check 3: the outward walk, qualifiers, units and builtins. That is the
[lookup the G frontend needs](../source-build.md#load-namespaces-on-demand),
where an absent name is an answer too. Leaving the check out weakens stored-data
verification.

Keep the cases as acceptance for the G implementation. When it can take a stored
tree's namespaces as its directory entries, it resolves each name as it binds
it, and check 3 is the lookup itself. Then delete the two calls with it.

The cost of waiting is about a second for each build of a small program from
the stored graph. If that matters before the G frontend is ready, decide on
this code for that reason, with all three checks.

## Method

An Apple M5 Max, macOS 27.2, 16 KiB Mac pages. Garden VM with Linux 7.3.3,
4 KiB Linux pages, four vCPUs, 2,048 MiB and EL0 cells without nesting. Other
builds kept the Mac's load around 70 to 110, so compare the two columns of a
program and not the absolute times with other entries.

Both trees were built by `gmake` with the same toolchain. Each imported the
same `src/` into a fresh disk once. Every session then booted a clone of it.
Three rounds ran the programs turn about, with the other image first in the
second. One Home session overlapped another boot by mistake, so that round of
Home was run again for both images. All runs are in the
[results](https://github.com/playbit/garden/blob/b33e4e11a/tools/stored-names/results/timings.txt).
[Commands](https://github.com/playbit/garden/blob/b33e4e11a/tools/stored-names/README.md)
