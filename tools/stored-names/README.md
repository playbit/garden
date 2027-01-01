# Reading a stored program by its name

Experiment C of [the three comparisons](../../docs/source_plan.md#measuring-namespace-loading),
on `dbbf751a5`. A prototype kept for its evidence. It is not proposed for main.

`share_named` in [lang/share.c](../../lang/share.c) finds a name's source hash
through the namespaces above it and reads that closure with the reader of pinned
requests. [apps/source.c](../../apps/source.c) uses it for a named build, a draft
build and the runtime build, in place of two calls of `graph_tree_read`.

Run from the repository root after `gmake`:

```sh
tools/stored-names/host.sh
tools/stored-names/host.sh mutants
git worktree add --detach ../ctl dbbf751a5 && (cd ../ctl && gmake)
python3 tools/stored-names/bench.py ../ctl 3 tests.hello.main sketch.main sys.home.main > timings.txt
python3 tools/stored-names/table.py timings.txt
python3 tools/stored-names/guest.py ../ctl
```

| File | What it does |
|---|---|
| `host.sh`, `cases.c` | Both reads of small trees: unresolved and retired names, errors, recursion, children, moved refs, text-only trees, and every object, entry and edge missing or altered. Also under ASan and UBSan. |
| `host.sh`, `probe.c` | Both reads of every program in `src/`, compared up to the compiler's frozen input. `count.py` adds the counters. |
| `host.sh mutants` | The cases with four planted bugs. |
| `bench.py`, `table.py` | Build and browse times in both images, with the SHA-256 of each executable. |
| `guest.py` | The same edits and builds in both images, across a restart. |

[results/](results/) holds the output the measurement entry cites. Differences
between `tree` and `named` are marked `DIFFER` there, and `host.sh` shows three:

- A prelude that declares a builtin this compiler lacks. Intended.
- **A hole.** `print` reaches the prelude's printers without naming them. A
  record that leaves one out is refused by the whole read and builds here.
- A constructor whose type the record leaves out gets another diagnostic.

`home-overlapped.txt` is a round of Home that another boot overlapped. The
medians leave it out. `import.txt` is one import into each image.
