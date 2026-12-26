# Replaying the Home document comparison

Use a separate worktree at the measurement PR head. The measured Garden
base is `9e0bc5035`. To repeat after main changes, check out that base
and copy just this directory into `tools/`. Run from the Garden root on
a [Garden build Mac](../../docs/running.md#build-dependencies), using
Python 3.9 or later with assertions enabled.

```sh
set -eo pipefail
gmake -j4 build
./run.sh incognito=1 _build/tests/hello.bin
python3 -Bu tools/home-constants/run.py | tee _build/home-comparison.log
python3 -B tools/home-constants/summary.py _build/home-comparison.log
trial=$(awk '$1 == "g" && $2 ~ /^_build\/home-study-/ {print $2}' _build/home-comparison.log)
python3 -B tools/home-constants/count.py "$trial/src"
python3 -Bu tools/home-constants/memory.py
```

Keep the generated binaries until after summarizing. Compare
`$trial/shots` with `$trial/../text/shots`. Each capture has a PNG
and the corresponding scene tree. The runner creates its own source trees
and new stores. It starts the Mac runner locally in windowless
`offscreen=1` mode for UI input and scene captures. The memory probe
opens a window with `background=1`. Never run these private Home binaries
against a personal store. They use the normal document cell identities.

## What runs

1. `fixed.g` stands in for the adapter with a few exact input/result pairs.
   `clock_test.g` and `picker.g` exercise controls and outgoing bytes.
   No checker, drawing, disk observation or timing is inferred from this pass.
2. The text pass uses the built Home binary and today's format tests.
   In both full passes `observe.g` drives the real document cells on a
   temporary disk across two boots, with a second desktop's state in another
   cell. The restore reads a retained revision and republishes those bytes
   against the current revision of the same file.
3. The G pass patches a copy under `_build`. `unit.patch` exposes the
   Whole checker's result to `checked.g`. `checks.g` reads each of the
   [14 original inputs](cases/) separately, embedded by the runner with
   the final newline. The other cases are inline in the tests.
   The same two control tests run again through the actual checker.
4. In each UI pass `ui.py` imports the private program sources so the
   guest can build child programs. It edits ordinary documents through
   Home and its text editor, using the agent port. Clock alternates
   −480 and −420. Evening alternates blue and yellow for Accent and
   Highlight, first by saving text and then through the picker.
   The script repairs bad text, applies the reviewed theme and checks
   the desktop after another restart. It prints milliseconds from the
   save shortcut to the first scene tree with the expected value.
5. `palette-merge.py` is a copy of the separate Source control from
   [#821](https://github.com/playbit/garden/pull/821).
   It uses fresh host graph stores. No Home edit passes through it.
6. `memory.py` makes two extra reader binaries and pauses each for two
   seconds with its result or checker table live. Compare the MiB held
   by cell 0 at the two markers. Exclude those runs from timings.

See [the measurements and decisions](../../docs/measurements/home-constants.md).
