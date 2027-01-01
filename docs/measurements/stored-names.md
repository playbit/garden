# 2026-12-31, reading a stored program by its name, objects, tokens and time

Experiment C of [the three comparisons](../source_plan.md#measuring-namespace-loading).
A build of `tests.hello.main` after an edit took 23 ms when Source read only
that program, against 1,338 ms today. Home's took 3.8 s against 4.9 s, since
Home reaches a third of the tree and is then compiled. Every executable was
the same.

**Do not ship it.** It accepts some inconsistent records that a whole read
refuses. Closing that gap takes the rest of G's name lookup, which the
prototype already repeats in part, in C. The G frontend must do that lookup
itself. [What to do instead](#recommendation)

The control is `dbbf751a5`. The prototype is [`6fb488842`](https://github.com/playbit/garden/tree/6fb488842/tools/stored-names)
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

Check 3 is incomplete. It misses what `print` reaches in the prelude without
naming it, and constructors, which are no namespace entries. Nothing is cached
and no stored format changes.

## What a build reads

One count per program on the Mac host, which is exact. `src/` held 15,364
definitions in 725 namespaces. Objects and bytes are those of the first read,
before the cache is asked. Peak tokens and nodes are of one unit, which a build
parses four times on both sides.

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
boots with the range. "Kept" found its executable in the cache (nine
requests). `show` again is six requests.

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
took 3.0 s in both, [one run each](https://github.com/playbit/garden/blob/6fb488842/tools/stored-names/results/import.txt), and is in no row.

## The answers compared

- **All 382 programs in `src/`**, on the host: the same status, source hash,
  code hash, requirements, compiler input and diagnostics. One whole read of the
  tree served as the control for all of them. Hello, Sketch and both Home
  programs also took every step of a build on both sides.
- **Small trees**, on the host and under ASan and UBSan: unresolved and retired
  names, a broken unrelated program, a reachable error, several errors in
  order, recursion, persistent data with a required initializer, a changed
  child, a moved ref, an older commit and text-only trees. No case has a
  namespace that names a binary.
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

**Two are not intended.** Each is a record that leaves out something its tree
defines:

- A `print` whose record lacks a printer of the prelude that this `print` does
  not call, such as any of them when it prints only a literal. The whole read
  refuses it. By name it built.
- A constructor whose type the record lacks. Both refuse it, but by name as an
  unresolved name and not as an inconsistent record.

No program in `src/` has such a record, and none of the other comparisons could
have shown this.

Of four planted bugs, three were each seen by several cases. Without check 1,
107 cases differed. Without check 2, 58 did. Without check 3, 9 did. Eight of
those nine changed only the diagnostic. In the ninth, the tree defines a
function with a builtin's name while the caller's record has no reference to it.
A [definition hides a builtin](../source.md#13-decisions), so the whole read
refuses that tree. Without the check it built a program that calls the builtin.
No case saw the fourth, which accepts members that the tree lacks. Those trees
fail anyway when their hashes are made again.

## Older forms

A **text-only** definition, kind 1, records no references. Only the
[whole tree](../store.md) says what its names mean, so the prototype reads
it whole. Today's builds then refuse to compile it, since the
[build's own closure reader](../../lang/share.c) needs bound definitions. A
named build of such a tree works only if its executable is already in the cache.
The other stored forms that the cases cover support the direct lookup.

## What could be deleted, and what still needs it

| Whole-tree read | By name |
|---|---|
| `source_build`, a draft root and a ref's root in [apps/source.c](../../apps/source.c) | **Deletable**, two calls. Text-only trees then need a decision |
| `graph_hash` of one definition in [lang/graph.c](../../lang/graph.c) | Possible with the same lookup. Not tried |
| `find_tree`, where init asks by code hash | Needed. No namespace records a code hash |
| `graph_tree_valid`, before a commit or a merge moves a ref | Needed. It is the check of the whole tree |
| `session_tree` and `move` | Needed. Structural writes rebind every name |
| `graph_show`, `graph_definition`, `graph_find`, `graph_list`, `graph_namespace` | Needed by browsing and discovery |
| `graph_check`, `graph_export`, `graph_diff`, the merge | Needed by whole checks and review |
| `graph_tree` | Only a [measuring tool](../../tools/measure-preparation.c) and the model test call it |

**No retained-tree bookkeeping goes with the two calls.** Builds never use the
tree that browsing keeps. `read_kept` marks it for `show`, `find`, `list` and
`hash`. `read_root` names it, and also names the closure that `closure_kept`
keeps when init asks for a program by code hash and source hash. `read_resolved`
and the branch of `read_begin` that parses a kept tree again exist because
`graph_hash` reads without resolving. They could go if it also moved, but a hash
would then drop the tree that the next `show` could have used.

## Recommendation

**Stop here.** The prototype adds 314 lines of C to delete two calls. Nearly
half are check 3: the outward walk, qualifiers, units and builtins. Printers
and constructors would add more. That is the
[lookup the G frontend needs](../source-build.md#load-namespaces-on-demand),
where an absent name is an answer too. Leaving any of it out weakens stored-data
verification.

Reading the whole tree whenever a name is unresolved would save some of that
code. It would still need the lookups of builtins and printers, where the record
leaves no name unresolved.

Keep the cases as acceptance for the G implementation. When it can take a stored
tree's namespaces as its directory entries, it resolves each name as it binds
it, and check 3 is the lookup itself. Then delete the two calls, and decide
whether a cached text-only program must still be found.

The cost of waiting is about a second for each build of a small program from
the stored graph.

## Method

An Apple M5 Max, macOS 27.2, 16 KiB Mac pages. Garden VM with Linux 7.3.3,
4 KiB Linux pages, four vCPUs, 2,048 MiB and EL0 cells without nesting. Other
builds kept the Mac's load around 70 to 110, so compare the two columns of a
program and not the absolute times with other entries.

Both trees were built by `gmake` with the same toolchain. Each imported the
same `src/` into a fresh disk once. Every session then booted a clone of it.
Three rounds ran the programs turn about, with the other image first in the
second. One Home session overlapped another boot by mistake, so that round of
Home was run again for both images and the [overlapped one](https://github.com/playbit/garden/blob/6fb488842/tools/stored-names/results/home-overlapped.txt)
is in no row. The other runs are in the
[results](https://github.com/playbit/garden/blob/6fb488842/tools/stored-names/results/timings.txt).
[Commands](https://github.com/playbit/garden/blob/6fb488842/tools/stored-names/README.md)
