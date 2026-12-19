# Scene compatibility experiment

Reproduce the [measurement](../../docs/measurements/scene-compatibility.md)
from the repository containing this directory, with the measured base
in a separate worktree. Fetch main through the merge of
[#526](https://github.com/playbit/garden/pull/526) first. The script
takes the five collection files from that merge. It prepares disposable
copies under `_build` and leaves production trees alone. The overlay
uses the project compiler and linker. Start with fresh output for
each run as it has no incremental source dependencies.

## Minimum level at INFO

```sh
study="$PWD/tools/scene-compat"
git worktree add --detach ../garden-scene-study d7e5ef7cc
cd ../garden-scene-study
gmake
python3 "$study/prepare.py" _build/compat --controls
gmake -f Makefile -f "$study/study.mk" \
  _build/compat/{old,plain,level}/sys.compositor.bin \
  _build/compat/{old,level}/sys.home.drawings.bin \
  _build/compat/old/tests.probe.bin \
  _build/compat/plain/tests.{supplied,probe0,probe1,probe2}.bin \
  _build/compat/level/tests.{open,replace}.bin
./run.sh incognito=1 _build/compat/level/tests.open.bin
./run.sh incognito=1 _build/compat/level/tests.replace.bin
```

`old` uses the original operations. `plain` has the opening check with
zero as its ceiling. `level` applies [level.patch](level.patch) to the
collection sources. All three use kind 4. The independent probes require
levels 0, 1 and 2. Level 2 must always fail before sending anything.

```sh
for host in old plain level; do
  for minimum in 0 1 2; do
    ./run.sh incognito=1 network=0 compositor=0 gpu=2 \
      _build/compat/$host/sys.compositor.bin \
      _build/compat/plain/tests.probe$minimum.bin _build/apps/gpu.g.bin
  done
  ./run.sh incognito=1 network=0 compositor=0 home=1 gpu=2 \
    _build/compat/$host/sys.compositor.bin \
    _build/compat/plain/tests.supplied.bin _build/apps/gpu.g.bin
done
```

Compare the console with the table in the measurement. Check the
consumed tail and the full ring preceding first use of level 1.
Require `incompatible before publish` without any `probe: sending` on
mismatch. The supplied kit test needs level 1. Guest faults can also
end in a successful runner exit. Repeat with `_build/tests/badring.bin`
and `_build/tests/scenebench.bin` in place of the probe for native
controls. For independent starts, use a fresh instance per host.

```sh
host=level
name=scene-compat-level
_build/garden boot -n "$name" offscreen=1 incognito=1 network=0 service=0 \
  compositor=0 gateway=1 gpu=2 _build/compat/$host/sys.compositor.bin \
  _build/apps/gateway.g.bin _build/apps/gpu.g.bin
for writer in _build/compat/old/tests.probe.bin \
              _build/compat/plain/tests.probe{0,1,2}.bin _build/tests/badring.bin; do
  _build/garden load -n "$name" -w 6 "$writer" client
done
_build/garden halt -n "$name"
```

Read `_build/$name.console` before halting the instance.
The negative probes report incompatibility in the console and exit
without presenting.

## Earlier controls

`--controls` includes the earlier exact match and storage experiments.
Only the rejected comparison patch changes the OpenFile declaration
in a disposable tree. To add the incompatible directory rows, also
pass `--exact-collections /path/to/checkout` at preparation with
the original PR #526 revision
`2212d012832b252a0ddcf4dbfa8e6537a708c098` checked out there.
This revision predates the singleton correction and may require fetching
the original commit separately.

```sh
gmake -f Makefile -f "$study/study.mk" \
  _build/compat/{old,gate,ink}/{sys.compositor,tests.probe,sketch.window,sketch.named,sys.home.drawings}.bin \
  _build/compat/ink/tests.admission.bin _build/compat/old/fingerprint.bin \
  _build/compat/{old,lazy,split,wide,ink}/tests.scene_ink.bin \
  _build/compat/{lazy,split}/{sys.compositor,sys.home.drawings}.bin \
  _build/compat/{split,ink}/tests.scene_states.bin _build/compat/split/tests.transparent.bin
./run.sh incognito=1 _build/compat/split/tests.transparent.bin
./run.sh incognito=1 _build/compat/ink/tests.admission.bin
```

If prepared with `--exact-collections`, build the two extra hosts
and writers too. The six singleton controls used the older directory
of two words, one drawing starting at offset 2, and index zero.
Generate that writer in each disposable tree while keeping the
original two-drawing probe.

```sh
for writer in dir both; do
  tests=_build/compat/$writer/src/tests
  sed -e 's/prepare path art 3/prepare path art 2/' \
      -e '/let second =/d' -e 's/assert second.end/assert first.end/' \
      -e 's/store art 0 (u32 3)/store art 0 (u32 2)/' \
      -e '/store art 8 /d' -e 's/rowfirst = 1/rowfirst = 0/' \
      "$tests/probe.g" > "$tests/single.g"
done
gmake -f Makefile -f "$study/study.mk" \
  _build/compat/{dir,both}/{sys.compositor,tests.probe,tests.single}.bin
for writer in dir both; do
  for host in old "$writer" ink; do
    ./run.sh incognito=1 compositor=0 gpu=2 \
      _build/compat/$host/sys.compositor.bin \
      _build/compat/$writer/tests.single.bin _build/apps/gpu.g.bin
  done
done
```

| Directory | Format in RING | State | Outline |
|---|---:|---|---|
| old | 0 | existing | bands |
| lazy | 0 | implicit zero, same records | bands |
| split | 0 | separate ink and source arrays, same records | bands |
| gate | 2 | existing | bands |
| ink | 3 | compact | bands |
| both | 4 | compact | directory |
| dir | 5 | existing | directory |
| wide | 6 | ink only, kind 4 on the wire | bands |

Format 1 promises no states or outlines. To test that promise, build a
second native fixture with `m.cell = 1` on RING in `tests/badring.c`
or `tests/scene_client.h`. Keep an unmodified copy for the control.

Choose host and writer independently in the exact controls. A matched run prints
`probe: shown` after the correct tail comes back. A mismatch must print
`incompatible` before any `probe: sending` line. Check the guest console.
The runner can return success after a fault.

```sh
host=ink
writer=old
./run.sh incognito=1 compositor=0 gpu=2 \
  _build/compat/$host/sys.compositor.bin \
  _build/compat/$writer/tests.probe.bin _build/apps/gpu.g.bin
```

To exercise a pinned rebuild, import the old tree into an empty
`_build/lang graph` store as in [roundtrip](../../lang/roundtrip.sh).
Keep the output of `commit`, move main by importing and committing the
ink tree, then export the original commit to `_build/compat/rebuild/src`.
Build `sketch.window.bin`, `sketch.named.bin` and `tests.probe.bin` in
that directory and compare each to its retained counterpart with `cmp`.

Use the rebuilt probe in the independent launch loop too.

## Retained drawing

Use a private volume as in [Home drawings](../../tests/home-drawings.py).
Hold the launcher path fixed and copy each host to it between boots.
Make Pine with the original Sketch and save a nonblank stroke. For
offline replay boot with `network=0 buildport=0` and supply the volume,
pinned opener and named view via `prog0` through `prog2`. Repeat with
their rebuilt copies. While the drawing is open, load a probe above
the host ceiling, compare the canvas cell, bounds and pixels, and
exercise the palette hover again. Run
`sys.home.drawings.audit` under the same launcher label with the volume program
as a dependency. It reads Pine, Oak and Elm, including the pinned prefix.
Mounting advances the private launcher's allocation range.
