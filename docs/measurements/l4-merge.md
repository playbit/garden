# 2026-11-12, L4, the merge of two commits of the source graph: 10 and 1,000 definitions apart, and 500 conflicts

docs/source.md 5: a merge walks from the two heads to their base by
generation, merges the three trees by namespace object into the
compiler's model, reads the merged tree, and for a clean merge checks it
and writes the automatic commit; a merge that is not clean writes a
merge session and its conflict entries instead. These are its costs on
a generated tree of 2,000 definitions, `fn f<n>x<i> -> int = <i>;` in 20
namespaces of 100, imported and committed, with two refs branched from
that commit and one commit on each. Nothing in `sv` or the cell runtime
changed. The usual machine, shared with other sessions, its load average
3.9 to 4.4 through the sitting.

The three cases:

- **10 apart:** each side changed the text of 5 definitions, one in each
  of 5 namespaces, the two sides' in different definitions. Clean.
- **1,000 apart:** each side changed 500, 25 in every namespace, the two
  sides' in different definitions. Clean.
- **500 conflicts:** both sides changed the same 500, differently. A
  merge session: the merged tree, 500 conflict entries, status 3.

Each operation is a process, `lang graph <store> <operation>`, on a copy
of the prepared store made before the clock starts: it locks the store,
reads its file whole, runs the operation and writes the file back when
it changed. Timed around the process by a Python loop, seven rounds, the
two builds and the three cases turn and turn about within a round; the
median and the range. "The build's compiler" is `_build/lang` as `make`
builds it, Apple's clang at `-O1` with ASan and UBSan; "`-O2`" is the
same sources built by Apple's clang with no sanitizer.

| operation | 10 apart, `-O2` | 1,000 apart, `-O2` | 500 conflicts, `-O2` | 10 apart, the build's | 1,000 apart, the build's | 500 conflicts, the build's |
|---|---|---|---|---|---|---|
| `sessions`: a process, the store read, nothing parsed | 3.4 ms (2.9 to 3.5) | 3.7 ms (3.6 to 3.9) | 3.7 ms (3.5 to 3.9) | 12.1 ms (11.9 to 13.0) | 13.0 ms (12.6 to 13.3) | 13.0 ms (12.5 to 13.4) |
| `check` of a head: the tree read and checked | 59.9 ms (59.2 to 60.1) | 60.1 ms (59.1 to 61.1) | 60.4 ms (59.9 to 62.8) | 196.2 ms (193.1 to 197.3) | 195.4 ms (193.4 to 197.4) | 195.8 ms (193.0 to 198.7) |
| `merge x <the other head>` | 62.5 ms (62.0 to 63.1) | 63.9 ms (62.9 to 67.3) | 7.5 ms (7.0 to 7.9), with `mg` | 203.0 ms (197.6 to 208.5) | 205.0 ms (201.8 to 206.4) | 21.4 ms (20.6 to 22.2), with `mg` |

What to take from it:

- **A clean merge is a check and a few milliseconds.** The automatic
  commit is written only once the merged tree checks, and the check of
  2,000 definitions is 56 ms of the 62.5 at `-O2`. What the merge adds
  to a check of a head is 2.6 ms at 10 apart and 3.8 ms at 1,000 apart:
  the walk to the base, the three trees' namespace objects read, the
  merged tree read twice beside the check's own read (resolved, to find
  rebound names, and resolved again after the check, to render it), every
  definition rendered in full and the new objects written.
- **The distance between the heads barely shows.** At 10 apart the
  merge merges 5 of the 20 namespaces entry by entry and takes the other
  15 whole; at 1,000 apart all 20 are merged entry by entry, and the cost
  goes up 1.2 ms. Every operation reads its tree whole
  (docs/source.md 4), so the merge's cost is the tree's size, not the
  difference.
- **A merge that is not clean is not checked**, so the merge of 500
  conflicts is 3.8 ms above what every command costs, its 500 conflict
  entries and the session's entry among it. The check comes at the merge
  session's commit, as at any commit.
- **The walk** goes from each head to the base, one commit each here;
  it reads commits, parses nothing, and is not visible in these numbers.

**The store.** The 10-apart store is one block, 2 MiB, after its two
side commits; the 1,000-apart and the conflicting ones are three blocks,
6 MiB: each side's 500 edits wrote 500 definition objects and every
namespace again.

Not measured: a merge whose walk is long, two heads thousands of commits
apart, which nothing makes yet; a merge with a rebound name; and a tree
the size of the OS 9 desktop of docs/measurements/l3c-source-graph.md,
whose check, 83 ms at `-O2`, would be a clean merge's floor.
