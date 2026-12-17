# Replaying the isolated boot volume study

[Measurements and interpretation](../../docs/measurements/isolated-boot.md).
The original run used Garden `ce071c76`. This replay uses the same
production sources at `0c631bb4`. For a later checkout, copy just this
directory into a fresh export of that revision. The test relies on the
slot layout and console output at that revision.

Use an Apple silicon Mac with a short APFS checkout path without spaces,
the [Garden dependencies](../../docs/running.md#build-dependencies),
[Linux build dependencies](../../linux/build.sh), Homebrew QEMU 11.0.3
with its EDK II firmware files, LLVM 23, zstd, gzip, mtools 4.0.50 and
Python 3.14 with assertions enabled. Use disposable files exclusively.
**Never run the test init on hardware.** It accepts privileged actions
from the virtual console, assumes the exact fixture geometry and can
replace a guest boot partition. There is no authentication.

From the checkout root, start without an existing `_build/boot-study`.
Allow room for a Linux source tree, builds and several GiB of VM files.

```sh
set -eu
export PATH="/opt/homebrew/opt/llvm/bin:/opt/homebrew/opt/lld/bin:$PATH"
gmake -j12
sh tools/boot-study/rebuild.sh
cd _build/boot-study
python3 -u prepare.py
python3 -u exercise.py
```

* [rebuild.sh](rebuild.sh) uses a private copy of the kernel recipe,
  its pinned tarball and a case-sensitive scratch image. It prints file
  sizes for both compression choices. [options.py](options.py) builds
  [probe.c](probe.c) into each test archive with the two EFI paths.
  If interrupted or macOS reports the image busy, eject the scratch mount at
  `_build/boot-study/_build/linux-build/src` before discarding the run.
* [prepare.py](prepare.py) confirms revision A and stages B using a
  temporary Mac VM profile. A later management boot gets only the raw
  store extracted from a stopped disk copy and stages C.
* [vm.py](vm.py) creates disposable GPT disks and private variable
  flash. Each QEMU launch has no NIC. Only action `r` attaches a
  read-only replacement volume. The probe installs the entries (`i`),
  arms one (`a` or `b`), simulates approval (`c`), runs Garden (`g`)
  or powers off (`x`). [shared.py](shared.py) uses the EDK II shell on
  a scratch copy for the single-volume control's alternate filename.
* [exercise.py](exercise.py) checks logged writes, surrounding bytes,
  the running probe, root hashes and committed visits. It constructs
  the twelve interrupted copies and two post-publication controls
  separately. Only the mixed-file control expects a timeout, with
  either a firmware shell or a synchronous exception and no probe.
  The empty store must refuse launch and power off normally.
  Look for `All checks passed`. Inspect `.uart` for firmware, `.log` for
  guest output and `.fs` for QEMU block writes. Sizes, hashes, timings
  and firmware fallback behavior can vary with the build and platform.

The `trust` run measures fit and starts the probe only. The counter
still uses the checkout's bootstrap path. The test neither implements
the installation owner's decisions nor tests transfer between machines.
Keep generated images and logs out of version control.
