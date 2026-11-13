# 2026-11-12, L3c, the source graph on the Mac: an import, a put and its check, the store, the full forms

docs/source.md 4 and 6: every operation of `lang graph` reads its tree
whole from the store into the compiler as a unit of files in memory,
and every write is that tree edited and read again, its definitions
rendered in full and hashed, the new objects written. These are the
costs of that on two trees: `src/` as of this change, 17 files and
43,067 bytes, and the largest tree written so far, the OS 9 desktop of
PR 89 (not on main), 50 files and 606,957 bytes. Nothing in `sv` or the
cell runtime changed. The usual machine, shared with other sessions,
its load average 1.2 to 1.5 through the sitting.

Each operation is a process: `lang graph <store> <operation>`, which
locks the store, reads its file whole, runs the operation, and writes
the file back through a rename when it changed. Timed around the
process by a Python loop, seven rounds, the two builds and the two trees
turn and turn about within a round, a fresh store each round; the
median and the range. "The build's compiler" is `_build/lang` as `make`
builds it, Apple's clang at `-O1` with ASan and UBSan; "`-O2`" is the
same sources built by Apple's clang with no sanitizer.

| operation | `src/`, the build's compiler | `src/`, `-O2` | the OS 9 tree, the build's compiler | the OS 9 tree, `-O2` |
|---|---|---|---|---|
| `sessions`: a process, the store read, nothing parsed | 10.9 ms (10.6 to 11.3) | 2.6 ms (2.5 to 3.3) | 11.2 ms (10.8 to 11.5) | 2.6 ms (2.5 to 2.7) |
| `import` of the tree into an empty session | 14.3 ms (13.9 to 14.7) | 4.5 ms (4.4 to 7.0) | 55.0 ms (53.6 to 57.9) | 20.7 ms (20.6 to 21.4) |
| `import` of it again, no object new | 12.5 ms (12.4 to 12.8) | 3.5 ms (3.4 to 5.4) | 30.6 ms (29.8 to 31.1) | 10.9 ms (10.7 to 11.4) |
| `put` of one new definition, `fn twice` | 13.0 ms (12.8 to 13.8) | 3.8 ms (3.5 to 4.9) | 34.5 ms (34.1 to 35.8) | 12.9 ms (12.6 to 13.3) |
| `check` of the session after the put | 20.2 ms (20.0 to 20.9) | 6.5 ms (6.1 to 7.1) | 214.8 ms (212.6 to 221.6) | 82.7 ms (79.1 to 83.8) |
| `commit` of the import, which is a check | 21.0 ms (20.7 to 21.3) | 6.9 ms (6.7 to 8.0) | 214.8 ms (212.9 to 217.7) | 84.4 ms (76.0 to 85.7) |
| `show` of one definition | 12.0 ms (11.8 to 12.4) | 3.1 ms (2.8 to 3.4) | 26.7 ms (26.5 to 27.3) | 9.6 ms (9.5 to 9.6) |
| `export` to an empty directory | 14.1 ms (13.4 to 14.4) | 4.4 ms (4.2 to 4.8) | 40.0 ms (39.5 to 40.8) | 16.4 ms (15.9 to 16.8) |
| `lang check` of the directory, beside them | 20.1 ms (19.8 to 20.6) | 6.4 ms (6.1 to 6.9) | 209.6 ms (207.0 to 215.8) | 81.3 ms (79.4 to 83.1) |

What to take from it:

- **The import of `src/`** is 4.5 ms at `-O2` and 14.3 ms with the
  build's compiler, of which 2.6 and 10.9 are what every command costs
  before it parses anything: the process, the sanitizers' start
  (docs/measurements/host-asan-start.md) and the store's 2 MiB read. So
  reading `src/`, parsing and resolving it, rendering its 124
  definitions in full, hashing them and writing 137 objects is about
  2 ms. The OS 9 tree is 18 ms at `-O2`.
- **A put** costs a read of the whole tree and a write of what changed:
  1.2 ms above the floor for `src/`, 10 ms for the OS 9 tree, which is
  14 times the text. Nothing in it is incremental, as docs/source.md 4
  says, and at these sizes nothing needs to be.
- **The check is the cost of a write that is a commit**, and it is the
  tree's check of `lang check`, the same within the noise: the graph
  adds the read of the objects, a tenth of a millisecond for `src/` and
  1.4 ms for the OS 9 tree at `-O2`. A put does not check.

**The store.** After the import and the commit:

| | `src/` | the OS 9 tree |
|---|---|---|
| definition objects, bytes | 118, 33,194 | 1,680, 713,235 |
| namespace objects, bytes | 19, 19,218 | 54, 122,586 |
| pages the store took | 39, 156 KiB | 421, 1,684 KiB |
| the file | one block, 2 MiB | one block, 2 MiB |

`src/` has 124 definitions and 118 definition objects: six are a text
that another namespace holds too, and are one object. A put takes about
8 pages of a store holding `src/` and 12 of one holding the OS 9 tree:
the copy-on-write of the leaf pages of the definition, of each namespace
above it and of the tree's branch entries the re-chunk changes, and the
session's entry in root 1. So the compaction of docs/source.md 4, "The
store's pages", comes every 65 puts or so once the store has four
blocks: 200 puts left the file of `src/` at 4 blocks, 8 MiB, and that of
the OS 9 tree at 5.

**A tree's full forms against its files**, for the unit's megabyte
(`SRC_MAX`, docs/source.md 12): the sum of `lang full <tree> <file>`
over the files, which is what the unit holds when the graph reads the
tree.

| | files | full forms | more |
|---|---|---|---|
| `src/` | 43,067 bytes | 46,855 bytes | 8.8 % |
| the OS 9 tree | 606,957 bytes | 763,716 bytes, 73 % of the megabyte | 25.8 % |

At the OS 9 tree's rate a tree whose files pass about 833 KiB does not
fit the unit. Its full forms are longer than when the note counted them
(22 per cent, 738 KiB): the tree grew since, in references to other
namespaces, which the full form writes from the root.

Not measured: a store of more than one tree's history beyond 200 puts;
`diff` and `log`, which read objects and parse nothing; the graph in a
cell, which is G1's.
