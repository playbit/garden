# Comparing on-demand preparation with the whole tree

The scripts and raw results behind the evidence for experiment A of
https://github.com/playbit/garden/pull/1073. They stay on this branch.
Drop this directory if the change lands.

| Name | Commit | What it is |
|---|---|---|
| base | `c53e96d40` | Main before the change. Its `src/` is the workload for both |
| next | `3981338c2` | The prototype, before main was merged into it |

Both were built by the native compiler of `c53e96d40`, and both build
with the same object bundle. Each has two images in `_build/exp/NAME/`:
`image.cpio` holds `/batch`, as `tools/native-build.py` boots it.
`cell.cpio` holds the test cell `tests.compiler.prepare.main` in its place.

## Setup

From the repository root, with `gmake -j6 native-seed` built at `base`:

```sh
mkdir -p _build/exp/base _build/exp/srcs
git archive c53e96d40 src | tar -x -C _build/exp/srcs && mv _build/exp/srcs/src _build/exp/srcs/base
cp _build/native/seed/image.cpio _build/native/seed/batch.bin _build/exp/base/
cp _build/native/seed/image.list _build/exp/base/image.list
python3 tools/namespace-loading/pair.py build base _build/exp/srcs/base
```

Then check out `next`, run `gmake -j6 native-seed` and

```sh
sh tools/namespace-loading/mk.sh next
python3 tools/namespace-loading/pair.py build next
```

## Runs

Each alternates base and next in one sitting. [Results](results.txt)

| Command | What it measures |
|---|---|
| `meas.py prep 5` | Time in the guest to prepare each program, repeated and with one edit |
| `meas.py mem` | The least VM, in 16 MiB steps |
| `meas.py e2e 5` | `tools/native-build.py` from start to binary |
| `meas.py bulk 3` | Hello and Home with files added that neither uses |
| `N=3 full.py base next` | Every program of `src/`, and whether the results are equal |
| `fan.py` | A definition that names up to 1,000 files, and a chain of as many |
| `long.py base next` | A body of up to 8,000 lines |
| `CELL=next parts.py` | `tests/compiler/prepare.py` in parts, at once |
