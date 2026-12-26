# Replaying the A9 typed-value measurement

Use an Apple silicon Mac with the [Garden build dependencies](../../docs/running.md#build-dependencies).
From the repository root at this PR, based on `ee39d390d`, run

```sh
gmake -j4
./run.sh incognito=1 _build/tests/hello.bin
python3 -B tools/typed-palette/merge.py
python3 -B tools/typed-palette/compare.py build
python3 -B tools/typed-palette/compare.py run
```

Use normal Python assertions. Run one copy per worktree. All boots are
headless. The run uses fresh shares and incognito clones of the build's
store. The merge test uses temporary host Source stores. Neither needs
a paired board, an account or a running desktop.

- `cases/` contains the 14 standalone inputs copied byte for byte from
  the pilot. [compare.py](compare.py) constructs the additional documents
  and pins the expected outcomes. The two constants in each timed reader
  contain the input text, not precomputed results. The test entry also
  checks Clock, including the allowed forward helper. Inspect the generated
  `_build/palette/record_*.g` files for the host record checks.
- Build copies `src/` under `_build/palette/`. The private hook substitutes
  one call for the normal report at the end of a successful Whole check.
  [read.g](read.g), [scalars.g](scalars.g), [record.g](record.g) and
  [reader.g](reader.g) are fragments of that namespace. The test and each
  measured reader are built separately. Every entry directory retains
  its generated C, ELF, binary, dependencies and `reach` listing.
- [image.mk](image.mk) links the repository's Bedrock objects with
  [one private RSS probe](rss.inc) inserted at task teardown. The small
  [initramfs](image.list) contains just Bedrock and the cell launcher.
  A new host share exposes only the selected binary or pair. No file
  service, compiler program, sources, network or display server.
  The tested readers themselves contain frontend code.
- Run checks 50 documents, a solo boot, a no-message close and the
  [agreement probes](agreement.g). Then it alternates six pairs over
  eleven rounds, checking the printed offset and exact palettes on
  every boot. Rows give cold µs, warm ns per update (zero means absent),
  child and parent VmHWM in KiB. Each pair retains its last log under
  `_build/palette/`. The summary prints median, minimum and maximum.
- To repeat the source count, exclude blank lines and lines beginning
  with `--` after trimming whitespace. Count a function from its
  declaration through the line before the next definition. For example
  `scalars` has 27 such lines and `clock_value` 22.

The [measurement entry](../../docs/measurements/typed-palette.md) describes
the comparison and its limits. This harness accepts controlled fixtures.
It has no document API, work budget beyond the input cap and existing
compiler limits, editor diagnostics contract or reentrant reader.
