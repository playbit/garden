# Building and running Garden

Run commands from the repository root. The Mac builds the aarch64 binaries,
then boots Garden under Virtualization.framework. For a native boot on the
[Pi 5](#raspberry-pi-5), the Mac prepares the image, including a fresh
store for the Home desktop.
[Development environment](project.md#9-dev-environment)

## Build dependencies

| What you're building | Tools on the Mac |
|---|---|
| Garden on Apple silicon, macOS 27 or later | `brew install llvm lld make` and the Xcode Command Line Tools. Keep LLVM and lld at matching versions. Use `gmake` or put Homebrew's GNU make 4 first on `PATH`. The build downloads the pinned [Linux](../linux/package) and [Dawn](../deps/dawn/package) packages and the [compiler seed](../tools/compiler/package). |
| A new Linux kernel package | GNU make and GNU sed (`brew install gnu-sed`), flex, bison, curl, shasum and hdiutil. The [kernel build script](../linux/build.sh) checks them, makes a case-sensitive volume and applies Garden's configuration and mapping interface. |
| Garden in a browser tab | `gmake TARGET=web`, after one `gmake`. Node, and a Chromium with WebGPU and JSPI. unkernel itself is built once in a Lima VM (`brew install lima`) by [host/web/vm.sh](../host/web/vm.sh): its build is Linux only and outside the Makefile. [Web host](web.md) |
| Host compiler and model tests | Apple's `xcrun clang` with trapping UBSan for `_build/lang` and both ASan and UBSan for native C unit tests. The compiler reads the runtime's source under `lang/crtbedrock/` with C23 `#embed`, which needs Apple clang 17 or LLVM 19 at the least. Homebrew LLVM cross-compiles the guest. `gmake fuzz` uses Homebrew LLVM's libFuzzer, and no build needs it. |
| Mac runner and CLI | Swift, Apple clang/clang++, codesign, curl and shasum. The Makefile fetches the pinned [Dawn package](../deps/dawn/package) once. Xcode 26 or later supplies `actool` for the app icon. |
| Standalone Garden.app and notarization | Packaging needs the icon, tar, ditto, codesign and a working VM. Notarization adds a Developer ID Application certificate and provisioning profile for Garden, a notarytool keychain profile, spctl, notarytool, stapler and network access. [Distribution](vzrun.md#9-gardenapp-by-itself) |
| Native guest compiler | The image carries the [G compiler](../src/sys/compiler/guest.g) as [a program](source-build.md#selecting-the-compiler), and the same compiler builds every G program of the image in a [VM of its own](#g-programs), which needs a Mac that can run one. No Linux toolchain or guest LLVM is involved. |
| A new Dawn package | Only when its pin or patches change, run [deps/dawn/build.sh](../deps/dawn/build.sh) with cmake, ninja, git, python3 and network access. |

On self-hosted GitHub Actions runners, Garden caches blobs in `$HOME/ci/blobs`.
Builds using that directory share the Linux, Dawn and compiler seed archives
from `blob.playbit.app` and `blob.garden` across checkouts on the same machine. Each archive
is locked and verified by SHA-256. On APFS, each workspace gets a
copy-on-write clone. Set `GARDEN_BLOB_CACHE` to choose a directory on a
runner or opt in locally. The normal host-test targets do not fetch these packages.

To update the Linux package, run `linux/build.sh` on Apple silicon. It writes
the binary and corresponding source archives under `_build/linux-build/`.
Set `url=file:///absolute/path/to/the/binary.tar.xz` and its printed
`sha256` in [linux/package](../linux/package), then run `gmake test`.
Publish both archives and put their addresses
in the pin as `url` and `source`.

## Build and boot

```sh
gmake
./run.sh _build/tests/hello.bin
```

`gmake -j` is supported. The default build formats sources and builds
Bedrock, launcher, system programs, the tests in C and the Mac tools.
It fetches the Linux kernel and creates the initramfs and a sparse 1 TiB store,
whose volume grows as it fills (docs/store.md, "The device").
Later builds reuse them. Build one test in G with
`tools/build-app.sh tests.hello.main`. It also builds the programs that
one can start, listed in `_build/tests/<name>.g.deps`.

`gmake full` also builds every test in G and runs the host tests. The recipes
below that name a `_build/tests/<name>.g.bin` expect one or the other.
`gmake test-programs` builds the tests alone, among them the ones under
`tests/fixtures/` and `tests/quic/`, which have source trees of their own and
no build one at a time. After an edit of a library or the runtime, a test
binary stays as it was until one of these builds it again.
`gmake test-host` runs the host tests alone. `gmake test` runs them and boots
disposable Garden instances for `hello` and the native QUIC vectors on macOS.
The Tests workflow checks formatting and runs `gmake test-host test-lang-docs`.
Pushes to main, default manual runs and same-repository pull requests use Garden's
`playbit-mac` runners with GNU make, LLVM and lld preinstalled. When none of
those is online as the run starts, its `plan` job chooses the
`playbit-mac-secondary` runners, and when none of those is either, GitHub-hosted
macOS. A busy runner is online. A run already queued stays with its pool:
cancel it and choose **Re-run all jobs**, which plans again. `plan` lists the
runners with the secret `CI_RUNNERS_TOKEN`, a fine-grained token with
**Administration: read** on this repository. Without it, or once it has
expired, the tests run on `playbit-mac` and `plan` fails, so the run is red
until someone creates a new token and stores it with
`gh secret set CI_RUNNERS_TOKEN --repo playbit/garden`. Pull requests
from forks use GitHub-hosted macOS and the Homebrew toolchain cache.
GitHub-hosted runs skip the minimal compiler VM, which needs virtualization.
A new commit on a pull request cancels the run of the one before it.
A separate [Bedrock conformance workflow](#bedrock-conformance-and-proofs)
runs on GitHub-hosted macOS when its inputs change.
To run Tests on `mbm1` or `mb-air-m3`, choose **secondary** under **Runner
pool** in the manual workflow, or run
`gh workflow run tests.yml --ref main -f pool=secondary`. `pool=hosted` uses
GitHub-hosted macOS. The
**primary** pool is the two slots on `pbmini2`. Each slot runs the host
tests with `gmake -j5` and limits each parallel group in `lang/test.sh` to
five workers. That leaves room on the 14-core Mac for a four-vCPU Garden
VM. Make and the script count workers independently.
Run `gmake test-lang-docs` locally to check the G examples in
`docs/lang.md`, or `gmake test` on a virtualization-capable Mac for the
guest tests.
`gmake build` skips formatting. With a changed compiler or runtime,
`gmake _build/app.env` rebuilds the compiler and runtime that
one-app builds need even if another app prevents a full build. If the bootstrap
runtime's code or exports change, run a full `gmake` for the target to
update Bedrock in an existing image. Rebuilding an identical
runtime keeps one-app builds working. After a file of
the image's catalog (the Makefile's `SYSTEM_ASSETS`) changes,
`tools/build-app.sh` refuses until a full `gmake` has checked that a
constant in `src/` holds its id and built the image again.

```sh
tools/build-app.sh tests/hello.c       # _build/tests/hello.bin
tools/build-app.sh tests.hello.main    # _build/tests/hello.g.bin
./run.sh _build/tests/hello.g.bin
```

`tools/build-app.sh` reads the toolchain and flags from `_build/app.env`.
A personal program such as `rsms.pong.main` builds to
`_build/programs/rsms/pong.g.bin`, and the full build builds it too.
Existing `apps.paint.main` and `tests.hello.main` keep their paths in
`_build/apps` and `_build/tests`. A binary’s path supplies its default cell
name and private store when loaded. The vault, `sys.vault.main`, builds
to `_build/apps/vault.g.bin`. The four renamed system programs
(Home, compositor, Garden AP client and native QUIC provider) keep their
original paths too. If a tree defines both the new and old name of one of
these four, the system program uses the original path and the other uses
its full namespace under `_build/programs`. In particular, `sys.ap.main` and
`sys.quic.main` build to `_build/apps/gardenap.g.bin` and
`_build/apps/quicprovider.g.bin`.

The host build also writes a sibling `.g.deps` file. For a separate
build use `python3 tools/programs.py --build DIR --inputs _build/native
tests.prog_spawn.main=parent.bin`. It compiles in a
[minimal Garden VM](source-build.md#building-outside-garden), or takes what
[another worktree built](source-build.md#programs-shared-between-worktrees), and writes
`DIR/parent.bin` and `DIR/parent.deps`. The first line gives the program
and structural boot hashes, then 1 if the program writes its one store.
Each subsequent line names a direct requirement as `prog <code hash> <name>` or
`binary <content hash> <name>`. These are build outputs for host
preparation. The executable and its trailer stay unchanged.

### G programs

Every G program is compiled by the [G compiler](../src/sys/compiler/guest.g)
in a Garden VM, for the image and for one app. C, Clang and LLD are used only
for C cells, the cell runtime and the seed of the compiler. A diagram shows
[how a program is checked, built and shared](source-build.md#programs-shared-between-worktrees).

[tools/programs.py](../tools/programs.py) takes a tree and `ROOT=PATH` pairs.
The Makefile runs it once per tree: `src/`, the QUIC vectors, the store
fixtures, the blob worker with its fixed clock and, for the web, the gradient
fixture. It takes a program that
[another worktree built](source-build.md#programs-shared-between-worktrees)
from the same source. A changed comment builds the programs that reach it
again, and one whose bytes stay the same keeps its time. A program the
compiler refuses fails the build with the compiler's reason after the others
are published, and the files it had before stay as they were. Nothing falls
back to C. The compiler in the VM is the one the last make built. After a
change in `src/sys/compiler`, `gmake native-seed` makes it again.

`gmake runtime-app APP=<program> RUNTIME_SRC=<file>` links a program with
another cell runtime by the same path.

### Several worktrees on one Mac

When other builds run on the same Mac, give each fewer jobs.

```sh
export GARDEN_TEST_JOBS=2
gmake -j2
gmake -j2 test-host
```

`-j` counts what make starts. `GARDEN_TEST_JOBS` is for `lang/test.sh`, which
otherwise starts a shell for each CPU. The two replica checks start up to eight
processes each, whatever these say, and take most of the CPU of `test-host`.
So a check that passed in one worktree is not run again in another with the same
program and scenarios. Make then prints where it passed. An equal check that runs
already is waited for. [Time and CPU](measurements/current/many-worktrees.md)

- While you edit, build one program with `tools/build-app.sh` and run one check,
  such as `gmake _build/lang.ok`. Run `test-host` once, before a pull request.
- Leave `test-host` at its normal priority. At `nice` 15 on a busy Mac the replica
  checks took ten times as long, and an equal check elsewhere waits for them. zsh
  adds 5 to what `&` starts. Put `unsetopt bg_nice` before the `&`, in each zsh
  script on the way.
- To run a check again that has passed, remove its stamp and turn the
  [shared programs](source-build.md#programs-shared-between-worktrees) off:
  `rm _build/replicas.ok; GARDEN_PROGRAM_CACHE= gmake _build/replicas.ok`.

### Bare starts

Run `./run.sh incognito=1 _build/tests/prog_spawn.g.bin`. On a line without
roles, the launcher reads each root's checked requirements. Names in
`_build/programs.mk.list` locate candidates. The program hash must match
the edge, and the target's trailer must match its own program and boot
hashes. A standalone leaf needs just its binary. A missing dependency is
a refusal. No catalogue or running compiler serves the line.

For test builds outside that list, run `python3 tools/selection.py 0 ROOT
--bind name=PATH`. Use one binding per extra definition or exact binary
pin. Pass the printed word as one argument to `run.sh`. The number is the
root's zero-based position. A native fixture uses `--fixture PATH` for
an explicit direct edge, including its own path for a self edge.
`python3 -B tests/start/bare.py` runs two diamonds together and checks
the distinct worker builds, malformed selections and installed-boot refusals.

These selections use the kernel command line, which must fit in 2,048
bytes with the runner's words and terminating NUL. Hosts send one
`selectN=` word per non-leaf root. Each comma-separated row has a kind
(`p` for a callable program, `b` for content), a hexadecimal direct mask,
a colon and the exact SHA-256 of its binary. A child appends a colon and
its guest path. Roots use the binary already named at position N.
For selections without an edge back to their root, row zero supplies a
scope only. Init can bind that root’s blobs as usual. Bedrock refuses a
selection with a callable worker that has blobs. For such a root the
launcher prints a note, leaves its selection out and has init start it.
The root then finds only the programs that `prog0=`, `prog1=` and so on
name, each with its `/garden/` path, as on a line with roles.
`tests.home_source` starts this way, because Home's code can start the
text editor.
Legacy init lines can use `progN=/garden/PATH` for their resource and
service fixtures. Installed boots reject both forms of test input.

### Starting a source revision

With a running instance whose source graph contains the program,
`_build/garden src build tests.hello.main` writes the checked binary to
`_build/source/<sha256>.bin` and prints its absolute path. An installed
Garden writes under its profile's `source/` directory. An optional final
argument selects the graph revision (default `main`). Run
`python3 tests/source-build.py` after `gmake` to exercise backend errors,
retry and boot without the port. Run `gmake test-compiler-parity` on Apple silicon to
build Hello and Home in a running Garden and compare every byte with
make's. It also checks the cached bytes, including after a reboot, and
that a cache hit starts no compiler.
After `gmake full`, run `python3 tests/build-cache.py` for init's hash-start path, including a
persistent hit, a program whose binary is 1.8 MiB and damaged entry
recovery on a disposable profile. Add
`--measure` to compare Hello and Clicker with the one-app SDK.
Run `python3 tests/sourceof.py --guest` to compare a session creator's
directory and graph binaries and check cache reuse and shared closure
replay on a disposable profile. The host cases run with `gmake full`.
Run `python3 tests/stop.py` to check the CLI and MCP against scripted
STOP replies, slot reuse and incomplete inspection.
After `gmake full`, run `python3 tests/label-replacement.py` for the 100-edit MCP loop,
full-name G and C starts, label pins and collection across a reboot.
Run `python3 tests/start/early.py` to feed the MCP client both fault
phases after DONE and during first-frame inspection over a local socket.
For exact routing across guest replacement, run
`swiftc host/macos/agentport.swift tests/macos/agent-completion.swift -o _build/agent-completion && _build/agent-completion`.
The starter tests below also hold back the reader for 32 completions.

To boot a root with another Bedrock binary in the same profile, halt the
instance and use `garden boot buildport=0`. This starts a fresh VM
without the installation's key or compiler, in both a checkout and an
installed Garden. Garden.app by itself still boots no
[packaged root](system.md#approving-a-system-on-one-instance) but its own,
and its vault stays locked until a start with the key.

`garden run` names the cell `<program>@<ref>`. This label must fit in 190
bytes, so that the inspector's record, which holds 191 bytes of a name,
shows it whole. A program with a longer name can run by its installed
source hash, or with an explicit label using `garden push` and
`garden start <binary-hash> <label>`. The guest path used by
`garden load` must fit in 231 bytes.

Only the full build builds `apps/source.c`. A run reads binaries from the
repository over virtio-fs, so an app edit needs no new initramfs. The
source tree and `lang` commands are in the [G primer](lang-primer.md).

`sealed=1` boots the same line with the share detached. `run.sh` adds
the named binaries, and each program their selection starts, to a copy
of the image that it removes after the run. They keep their names under
`/garden`. It refuses `input=` and `frames=`, which use the share, and
the VM ends with the script. The copy's digest is not the runner's, so
it never boots as a [verified installation](source-build.md#verified-installations).

```sh
./run.sh sealed=1 _build/tests/hello.bin
```

Read the console for the cell's exit and expected output. For hello, look
for `hello from cell`, both timing lines and `exit 0`. A normal guest power-off
returns zero once console output drains. The Mac runner returns 1 if it
cannot close the console stream or drain it within ten seconds of power-off.
If the runner exits 3 before Bedrock asks
for the time, check the Mac log using the command in the [early boot
diagnosis](vzrun.md#8-the-time-port).

## Raspberry Pi 5

For a board that is already set up, start with [connecting to a shared Pi 5](pi5.md).

`gmake pi5-hello` on the Mac uses the Linux package build tools above.
It builds a 4 KiB page kernel from the pinned Raspberry Pi tree with
Garden's shmem hook, [board drivers](../linux/pi5.config) and the same
Bedrock, launcher and C hello as the Mac image. The Pi kernel starts
from the same tiny configuration with built-in drivers and loadable
modules disabled. Bedrock runs as PID 1.
By default the 256 MiB store starts fresh in RAM on every boot.
Only the [persistent KMS build](#persistent-pi-5-store) includes an SD driver.
No trial includes an SSH server. The hello test is headless.

The Pi kernel uses the board's temperature thresholds for the Active
Cooler, with the first step at 50°C. A stationary fan on a cool Pi is
normal. Connect a USB keyboard before boot so the Input scan can find
it. On the Touch Display 2, tap or drag with one finger. Drag two
fingers over a scroll view to scroll it. Drag three fingers sideways
to pan the Home rail, including over a nested scroll view.
In Balloons, tap several letters together to pop them. To pan the
rail, start outside the game canvas.
Swipe four fingers up for Skyview, including from fullscreen, and
down to dismiss it. To restore a fullscreen window, drag its preview
onto a rail in Skyview.
You can also use an absolute pointer. Bedrock does not translate
relative mouse motion. The display target is the DSI panel, even with an HDMI
capture device attached.

For a **7-inch Touch Display 2** on CAM/DISP 1, substitute
`gmake pi5-display` below. All three targets write the same four filenames.
The display image uses the Pi OS overlays for RP1 DSI and the ILI9881
panel. This test image keeps up to 25 reads of the touchscreen ID
because it has no post-display retry. Garden init grants Display and
Input to [tests.panel](../src/tests/panel.g).
Look for GARDEN at the upper left and two orbiting discs. Drag a finger
across the glass to check that the mint trail follows it. The test runs
for one minute from its first drawing loop, then exits and powers off.
Use the console to check for `panel: first frame presented`, button events
and the final frame count.

For the **Home desktop** on the same panel use `gmake pi5-kms`.
This builds [Mesa 26.2.8](../host/pi5/runtime.sh) on
the Mac for surfaceless EGL, GLES and V3D. No Pi connection is needed
to build. Install Homebrew Bison, pkgconf, Ninja and LLVM. The script
uses Python 3 to create a private build environment under `_build/mesa`.
It verifies the source archive against its pinned SHA-256 before
unpacking. The graphics runtime uses the Debian sysroot below for
libdrm and the C and C++ runtimes. No GLVND, desktop GL, software
rasterizer, shader cache, Vulkan or LLVM is packaged with Mesa.

The build cross-compiles [native Dawn 7895](../host/pi5/kms/dawn.sh)
and its wire server. Install CMake, Ninja and Go, and put a Debian
trixie arm64 sysroot at `_build/kms/sysroot` with libc6-dev, linux-libc-dev,
libstdc++-14-dev, libdrm-dev, libegl-dev, libgles-dev and dependencies.
Preserve the sysroot's `lib -> usr/lib` symlink. The first build fetches
Dawn and its pinned dependencies. The renderer uses OpenGL ES on V3D.
The cross-build uses Clang's `-mcpu=cortex-a76 -O3` for the service,
Dawn, the wire and Tint. This target is specific to the Pi 5.
The graphics libraries run in a [separate process](m7.md#3-the-gpu-ring).

During image preparation
a disposable, headless Garden on the Mac imports a private copy of
`src/` into an empty 256 MiB store. By default the Pi boots from the SD card and
uses the copy of that store in the initramfs, `/initial.store`. Edits
and files made on the Pi disappear on reboot. There is no sync.

Init starts Home with its compositor, GPU, clipboard, filesystem,
local gateway and source cell. A gateway with Home as a client can
run without an operator port. In that case it receives no input writer.
Init starts the native G compiler for Source.
Use the touchscreen to open **Instances** and browse **Source → main**.
The Pi has no external agent connection or network services in this trial.
Look for `gpu: backend 8 adapter V3D` and `home: on screen`. Home stays
up. On exit Bedrock requests a restart into the normal system.

### Direct presentation

Use the one-shot installation below. The KMS target also needs
Zstandard (`brew install zstd`) to compress the root, seed store
and graphics libraries.

With `panel=2`, the DSI presenter imports no cell memory. It exports
two scanout buffers to the renderer, which converts the linear scene
to SDR and rotates it on V3D. The first KMS frame sets the CRTC.
Subsequent frames wait for page flip completion before reusing the
previous buffer. Look for `panel: KMS frame 2` on the console.

The Pi desktop shows the Garden mark when Bedrock first activates
the panel, before opening the store. Firmware, kernel startup and
initramfs unpacking precede the mark. The build rasterizes the Mac
icon's white SVG on black. The first desktop frame replaces it.
The KMS image sets `max_framebuffers=0` so firmware skips HDMI
display setup even with a KVM attached. Use the Debug Probe for
early logs. The standalone installer applies this only to Garden.

For [faster startup](measurements/pi5-v3d-boot.md), KMS prints kernel
warnings and errors on serial along with the Garden logs. Set
`loglevel=7` in the trial's `garden.txt` for kernel probe details.
The netconsole build keeps those details enabled.

The desktop expects the Touch Display 2 on DSI1. The kernel uses the
driver's [two initial ID reads](measurements/pi5-panel-probe.md).
The panel may still be powering up. After display setup
Bedrock checks the GT911 at `11-005d` and asks Linux to probe once more
if it has no driver. A USB pointer can register independently. Check
for the Goodix input device when diagnosing missing touch.

### Persistent Pi 5 store

Start with Raspberry Pi OS as the normal boot. For a KMS desktop
that keeps data, use the Pi OS layout with an ext4 root on
`/dev/mmcblk0p2`. Allow 2 GiB free there. After pairing as below,
build on the Mac and run the installer **once**, with Pi OS running.

```sh
gmake pi5-kms PI5_DEBUG=1 PI5_STORE=1
sh host/pi5/provision.sh
```

The installer checks the layout, verifies the seed digest and allocates
a private 1 GiB `/garden.store` over SSH (`PI5_HOST` defaults to
`rpi5.local`). It refuses to replace an existing path. Install the four
trial files from `_build/linux-pi5/debug/boot` as for the paired trial.
Use `sudo -n reboot '0 tryboot'` on Pi OS. Omit `PI5_DEBUG=1` for a
persistent build without remote control and use `_build/linux-pi5/boot`.

```mermaid
flowchart LR
  P[Pi OS] -->|tryboot| B[Bedrock]
  B -->|open private file then detach ext4| H[Home]
  H -->|commit and fsync| S["/garden.store"]
  H -->|orderly reboot| P
  B -->|missing or invalid store| P
```

This shares Pi OS's filesystem and SD card. There is no repartitioning.
Before starting cells, Bedrock mounts it read-write with device files,
executables and setuid disabled, opens just the store and detaches the
mount. A missing or blank store stops the trial without formatting.
On a paired build, `python3 host/pi5/debug.py reboot` flushes the store
and returns to Pi OS.
Back up the file from Pi OS while Garden is stopped. Rebuilding the
image leaves stored source and data alone. There is no automatic source
sync. Booting the default RAM build leaves the file untouched.

### Standalone Pi 5 and recovery

With standalone boot enabled, starting the Pi brings up Home. To get
back to Raspberry Pi OS, **briefly press and release the board's power
button** with Garden running. Bedrock flushes the store and restarts.
A keyboard power key or an injected key cannot do this. The paired
client's `reboot` takes the same shutdown path. In Pi OS, `sudo reboot`
starts Garden again.

On an installed editable image you can also [start from the touchscreen](#touch-only-recovery).

```mermaid
flowchart LR
  A["Start with boot_arg1 = 0"] -->|set next argument to 71| G["Garden on SD"]
  G -->|button, paired reboot or reset| R["Pi OS with boot_arg1 = 71"]
  R -->|clear argument, then reboot| A
```

Use a Pi 5 with [firmware support](https://www.raspberrypi.com/documentation/computers/config_txt.html)
for `boot_arg1`, `set_reboot_arg1` and `kernel_watchdog_timeout`. First
verify the [editable desktop](#edit-and-restart-the-pi-desktop-locally)
or the [fixed KMS desktop](#persistent-pi-5-store) from this revision.
Keep a backup of the card. Leave the four matching trial files in
`/boot/firmware` and start in Pi OS. From the Mac, run

```sh
ssh rpi5.local 'sudo -n python3 - stage' <host/pi5/standalone.py
ssh rpi5.local "sudo -n reboot '0 tryboot'"
```

Staging saves the Pi OS configuration as `garden/pi-os.txt` on the boot
partition and copies the image into `garden/`. Pi OS remains the default.
Verify Home and touch. For a paired trial, ping within three minutes.
Briefly press the board button. Once Pi OS is back, run the **same**
tryboot command again. This time the marker left by Garden must select
Pi OS. That exercises both paths through the candidate configuration.
Once SSH returns, run

```sh
ssh rpi5.local 'sudo -n python3 - enable' <host/pi5/standalone.py
ssh rpi5.local 'sudo -n reboot'
```

Enable checks the recovery boot arguments and the saved files before
replacing `config.txt`. The separate development `tryboot.txt` sets
`set_reboot_arg1=71` so its next restart also selects Pi OS. Preserve
that line when replacing the development files. Two images built with
`PI5_STORE=1` share `/garden.store`. Two built with `PI5_STORE=installed`
share the entire editable installation, including the boot selection.

The firmware arms a 15-second watchdog for the Garden kernel handoff.
Linux services it until the paired helper takes over, or indefinitely
for an unpaired image. A restart after a missing store or kernel panic
also selects Pi OS. A failure before the firmware sets the marker, a
power loss or a stuck app with a healthy kernel can still need manual
recovery.

To make Pi OS the default again, run from the Mac with Pi OS up

```sh
ssh rpi5.local 'sudo -n python3 - restore' <host/pi5/standalone.py
```

If neither system starts, power off and use another computer to copy
`garden/pi-os.txt` over `config.txt` on the card's boot partition.
Restore leaves the store and saved image in place. Keep the directory
private if paired. Archive it off the card before staging a replacement.

### Edit and restart the Pi desktop locally

To boot your selected desktop at power-on, start in Pi OS with its
original `config.txt`. Save any existing trial files first. For a board
already using standalone Garden, [restore Pi OS](#standalone-pi-5-and-recovery)
and archive the previous `garden/` directory before replacing its image.
Preserve the stores. If an editable profile already exists, use the
matching image and skip provisioning. Keep a separate backup of the
whole private profile before installing a different foundation.

On a fresh installation prepare the editable desktop once on the Mac.

```sh
gmake pi5-kms PI5_STORE=installed
sh host/pi5/provision.sh installed
COPYFILE_DISABLE=1 tar --no-xattrs -C _build/linux-pi5/boot -cf - garden8.img garden.cpio garden.txt tryboot.txt |
  ssh rpi5.local 'cd /boot/firmware && test ! -e garden && sudo -n tar --no-same-owner -xf - && sync'
ssh rpi5.local "sudo -n reboot '0 tryboot'"
```

For a paired board add `PI5_DEBUG=1` to the build and copy from
`_build/linux-pi5/debug/boot`. Verify Home, open local review, then
press the board button to return to Pi OS. Complete the [standalone
stage, recovery trial and enable steps](#standalone-pi-5-and-recovery)
with those four files. A cold power-on now uses the installed store.
Pi OS stays available through the board button.

The bootstrap imports a private copy of the checkout, commits
`sys.garden.main` to current and confirms it. Provisioning refuses to
replace an existing `/garden-dev`. Its two private files are the 1 GiB
store and its compiler authentication key. Provisioning creates both
outside the checkout and removes the temporary Mac profile on exit.
Keep the installed compiler and native services matched to the seed.
Subsequent G edits need neither reprovisioning nor a new Linux image.

This development build uses `sys.compiler` for G applications. The Mac
seeds the profile with the same Source binary that the Pi runs.
The compiler reads the stored closure, emits AArch64 and links with
the bundled support objects. The C frontend still checks admission.
There is no LLVM executable in this Pi image.

To [measure a full Home build](measurements/pi5-native-home.md), change
a value that affects the output each time. On UART, match the two
`native: build` records to the root and Home. Each `native us` line
reports microseconds by phase and output bytes. A previously compiled
program may already be present, in which case there is no compiler job.

1. Open **Sources → Garden → Refs → main**, select `sys.home.frame` and
   choose **Edit namespace...**. Change `BAR`, save and commit the draft.
   Tap **Keys** in the namespace editor to type without a keyboard.
   **Shift** affects the next character and **#+=** opens punctuation.
2. Open **Instances → This instance** and choose **Review System...**.
   Check the commit and choose **Request Review**.
   The request identifies the commit even if main later moves.
3. Touch both bottom corners together and lift, or press **F12**.
   Compare the commit on the Pi's review screen with the one in Home.
   **Prepare** (**F11**) builds that source on the Pi and replaces the
   trial slot. The running desktop stays selected. During a build, use
   **Close** (**F12**) to return to Home. Reopen review to see the result.
4. Review the resulting build. **Select** (**F10**) chooses it for the
   next start. Each button requires a new tap after its page appears.
   **Close** leaves the boot choice unchanged.
5. On the review screen, hold both top corners for one second and lift.
   Or hold **F12** and press **F9**. This flushes the store and restarts the
   development desktop. Save open work first. Linux stays up. Bedrock
   stops the cells and the local services, executes itself and waits
   for the old processes to exit before opening the selected desktop.
   The normal boot checks and fallback to the last good root still apply.
   The power button and paired reboot command still return to Pi OS.

Selection also survives a full shutdown. On the next start a changed
desktop has two attempts to confirm a live display. If its init exits
or it hangs for 20 seconds before confirmation, Bedrock restarts the
local services and retries without restarting Linux. After two failures
it boots the last good desktop. Once that desktop shows a frame, init
restores it as current so you can prepare a repair. The failed source
revision remains editable. If the store cannot commit the restoration,
the fallback still runs but selection stays unavailable.

Rollback changes which build runs. Both builds open the same data.
A [one-way schema change](source.md#updating-garden) can leave the
previous build unable to read that data even if the new desktop fails
before its first frame. Test such changes on an isolated copy of the
profile.

```mermaid
flowchart LR
    H[Home] -->|commit| G[Gateway]
    K[USB keyboard] -->|F12| O[Local review]
    T[Built-in touchscreen] -->|both bottom corners| O
    O -->|inspect| G
    G -->|commit and slots| O
    O -->|Prepare source| I[Init via gateway]
    I -->|build| C[Source and sys.compiler]
    C -->|trial build| I
    O -->|Select build| I
    I -->|current| S[SD store]
    K -->|F12 + F9| B[Restart Bedrock]
    O -->|hold both top corners| B
    B -->|read selection| S
    P[Cold start] -->|ordinary boot| S
    P -->|press both top corners at logo| M[Startup menu]
    M -->|Start Garden or timeout| S
    M -->|Previous desktop| V[Confirmed owner checks retained build]
    V -->|valid and committed| S
    M -->|Recovery| OS[Raspberry Pi OS]
    S -->|changed current| A[Start desktop]
    A -->|first frame and ready| D[Confirm current]
    A -->|first exit or timeout| A
    A -->|second exit or timeout| R[Start last good desktop]
    R -->|first frame and ready| U[Restore current]
```

The unpaired image has no Ethernet operator. The optional
[paired image](#paired-pi-5-development-image) accepts the same limited
debug commands as before. Injected input cannot approve a build or
invoke the restart chord.

### Touch-only recovery

On an editable Pi 5, start with your hands off the glass. **As soon as
the Garden logo appears**, press both top corners of the picture together,
about 8 mm in from each edge. Hold until the menu opens. Lift both fingers,
then tap and release one row. The [panel can miss contacts held through
startup](measurements/pi5-protected-home.md#touch-recovery-on-the-glass).
If Home appears, no row was selected. To reach Pi OS from a running
standalone desktop, briefly press and release the board power button.

Bedrock gives the gesture up to 2.5 seconds, including retries if the
touchscreen is missing from the first scan. Once the panel is present,
a confirmed desktop starts immediately. The first modeset for Home ends
gesture detection. The next page flip still confirms the foundation.
An earlier gesture stops the desktop and restarts Bedrock into the menu.
An unconfirmed or unreadable selection waits for the gesture before
charging an attempt or rejecting the selection. Only the built-in panel
can select a row.

* **Start Garden** continues the ordinary boot. Waiting ten seconds
  does the same. Opening the menu spends no boot attempt.
* **Return to the previous desktop** uses the [previous confirmed
  build](source.md#updating-garden). The current desktop must have
  been confirmed. Init checks the retained build and its dependencies
  before changing the selection. If the return is unavailable, the
  board restarts into Pi OS. Files and source drafts keep their latest
  contents. A build that cannot read newer data may still fail.
* **Start Raspberry Pi OS** uses the existing recovery boot. Reboot
  there to return to Garden.

Only a fresh Linux boot offers the menu. A local desktop restart skips
it, including the automatic retries of an unconfirmed selection.

### Trying a new Pi foundation

Use this supervised procedure to test a matching kernel, Bedrock, init,
compiler and desktop on an **installed editable** Pi 5. A is the working
installation. B has its own copy of A's store and profile key. A reboot
into A cannot see later writes to B, or vice versa. Keep a card backup.
Use a trusted Mac, checkout and SSH connection. The Mac temporarily holds
a complete private profile, including the installation's key.

```mermaid
flowchart TD
  A["Default A · garden / garden-dev"] -->|reboot| OS[Raspberry Pi OS]
  OS -->|copy halted profile over SSH| VM[Private Mac guest]
  VM -->|merge upstream into main and confirm| B["Staged B · garden-b / garden-dev-b"]
  B -->|tryboot| T[Test Home and compile on Pi]
  T -->|reset with marker 71| OS
  OS -->|normal start before adoption| A
  OS -->|review trace and adopt exact copy| D[Default B]
  D -->|reboot| OS
```

Start from [standalone Garden](#standalone-pi-5-and-recovery) with a
confirmed `main`, no different prepared trial and the original development
`tryboot.txt`. Save work and return to Pi OS. Keep at least 2 GiB free
on the Pi OS partition. On the Mac, review the checkout including local
edits. Stop other writers and builds. For a paired board run

```sh
gmake -j12 build pi5-kms PI5_STORE=installed PI5_DEBUG=1
background=1 python3 host/pi5/upgrade.py stage debug
```

Omit both `PI5_DEBUG=1` and `debug` for an unpaired image. Set
`PI5_HOST` to override `rpi5.local`. The offscreen guest merges the
checkout through Source's upstream history, stages the merged root,
activates it and checks the restarted management gateway. Budget space
for two temporary 1 GiB disks on the Mac. A fresh guest starts a
disposable copy with the saved profile key, checks management and
runs the frame sample. If the compiler reuses an existing binary,
staging stops before upload. Use a checkout with a new frame code
hash or toolchain for that trial. The check leaves the candidate's
cache untouched. Conflicts also stop the upgrade. The Pi checks A
again before publishing B in `tryboot.txt`. Its ordinary `config.txt`
and `garden/pi-os.txt` stay in place.

1. Start a [Debug Probe capture](pi5.md#debug-probe-and-kvm). Include
   exactly one firmware start, from before the following command until
   the sample Home opens. The firmware must log file loads on UART.
   Run `ssh rpi5.local "sudo -n reboot '0 tryboot'"`. Ping a paired
   trial within three minutes.
2. Check the actual desktop, personal edits and input. In **Sources →
   Garden → Refs → main → sys → home → frame**, choose **Run Snapshot**.
   Check that the sample opens inside a window. Keep the first trace
   with a fresh native compile. A subsequent run may reuse its binary.
   Stop capture before restarting. Save it privately as `trial.uart`.
3. Briefly press the board button or use paired `debug.py reboot`.
   The marker from B selects Pi OS through A's unchanged recovery
   settings. A hang may need a reset. After recovery, stay in Pi OS
   through review. A normal Garden boot can advance A and invalidate B.
4. Run `background=1 python3 host/pi5/upgrade.py review trial.uart`.
   This checks the firmware paths and exact command with its per-stage
   trial ID, running Bedrock, init, root,
   G binary, first frames, sample build and the selected root on a fresh
   copy. The UART record is operator evidence, not authenticated attestation.
   Review prints a token covering the firmware receipt and post-trial store.
   Only to make B the default, run
   `background=1 python3 host/pi5/upgrade.py adopt trial.uart TOKEN` with
   that exact token. Adoption repeats the checks, restores the development
   trial, then publishes B's configuration. Reboot normally.

From Pi OS, `python3 host/pi5/upgrade.py cancel` clears a pending upgrade
or switches back to A after adoption. Both profiles stay on disk.
The [permanent Pi OS restore command](#standalone-pi-5-and-recovery)
also works if B is damaged. If the firmware partition itself is damaged,
restore `garden/pi-os.txt` as `config.txt` from another machine.

This procedure reserves one candidate. It refuses to replace an existing
`/garden-dev-b` or `/boot/firmware/garden-b`, including a partial upload.
Back up and inspect both before moving them aside. A paired B contains
debug access just like a paired A. Keep the development board private.

### Sharing edits between two Pi foundations

Use this supervised path for a kernel or presenter change with identical
build grants, C owner, Source, toolchain and compatible writers. Keep
[isolated upgrades](#trying-a-new-pi-foundation) for changes to any of
those contracts. Use two trusted installed KMS boot directories built
against this checkout. Keep paired archives private. The staging Mac
temporarily holds a copy of the profile and its installation key.

```mermaid
flowchart LR
  P[Pi OS] -->|tryboot A| A[Kernel A]
  P -->|tryboot B| B[Kernel B]
  subgraph S[One shared profile]
    A -->|image digest| RA[A current, good, trial, previous]
    B -->|image digest| RB[B current, good, trial, previous]
    RA --> D[Live Source refs, drafts and files]
    RB --> D
    RA --> C[Retained binaries and assets]
    RB --> C
  end
```

Start in Pi OS with the original Garden default and its Pi OS recovery
marker intact. Choose the **source** profile explicitly. Here `b` means
copy `/garden-dev-b` once. Use `a` for `/garden-dev`. Do this with the
current confirmed main desktop, no pending trial, and a card backup.
There is no merge of two profiles that have already diverged.

```sh
python3 host/pi5/shared.py stage b /path/to/first/boot /path/to/second/boot
python3 host/pi5/shared.py b
ssh rpi5.local "sudo -n reboot '0 tryboot'"
# Edit on B, then restart into Pi OS.
python3 host/pi5/shared.py a
ssh rpi5.local "sudo -n reboot '0 tryboot'"
# Check the edit on A. Back in Pi OS, restore the prior one-shot setting.
python3 host/pi5/shared.py restore
```

Staging creates `/garden-shared` on ext4 and puts the images in
`garden-shared-a` and `garden-shared-b` on the firmware partition.
It refuses occupied paths. Both images
start with the same confirmed desktop. Installing a new desktop on B
changes B's launch choice alone. Returning to A starts A's Home and
shows the latest source, including a change that A hasn't installed.
Selecting an image never copies a profile or rolls back a ref. The
selector verifies the chosen image independently of the other one.

These are one-shot trials. A normal boot still uses the original,
isolated profile until the first adoption. Keep both images and the
shared profile together. Never strip its [header](store.md#shared-pi-desktops)
or open the inner volume with an older collector. To exercise the bank
transitions in disposable Mac guests after building, run
`python3 tests/pi5-shared.py`. The reset and evidence checks run with
`python3 tests/pi5-upgrade.py`.

#### Make a shared foundation permanent

Use the matching build and the [Debug Probe](pi5.md#debug-probe-and-kvm)
for this supervised step. Start a new capture before each trial. Arming
a bank gives it a new trial ID. Keep the capture private.

1. From Pi OS run `python3 host/pi5/shared.py a`, then
   `ssh rpi5.local "sudo -n reboot '0 tryboot'"`. Ping a paired trial
   within three minutes. Check Home, touch and your edits.
2. In Sources, open Garden → Refs → main. Choose an uncompiled program.
   Use **Run Snapshot** as the first window launched in this boot. Check its window.
   For example, try balloons. Save this single boot through
   the sample launch as `a.uart`. A cache hit will not pass review.
3. Return directly to Pi OS with the power button or paired reboot.
   Review the exact program you started. Review reads a private copy of
   the store in a fresh VM, checks the running selection against the
   capture and prints a token. Check the image digest and root before
   adopting. Reuse the same capture and replace TOKEN below.

```sh
background=1 python3 host/pi5/shared.py review a a.uart balloons.main
background=1 python3 host/pi5/shared.py adopt a a.uart balloons.main TOKEN
ssh rpi5.local 'sudo -n reboot'
```

Adoption repeats the checks, including the post-trial store digest,
both firmware choices and the profile key. It disarms the one-shot
trial before publishing the new default. The UART log is evidence
provided by a trusted operator. Keep the card under your control.
The Pi needs no Mac for ordinary startups or failure recovery.

Repeat for B with a new capture and another fresh program such as
`tide_clock.main`. The first adoption establishes the shared baseline.
A reset during the first trial returns to Pi OS. The original default remains
available on the next ordinary boot. Once A is established, the Pi
sends an unsuccessful B trial back to A. After B is adopted, it retains
A for one automatic fallback. The same rules apply with A and B reversed.

```mermaid
flowchart LR
  T[One-shot B] -->|Reset before adoption| A[Confirmed A]
  T -->|Clean exit| OS[Pi OS]
  OS -->|Review and adopt B| B[Default B]
  B -->|Failure reset| A
  B -->|Clean exit| OS
  A -->|Clean exit or second failure| OS
```

A plain warm reset carries the firmware marker. A trial with a shared
default sets 72 to return to that default. An adopted pair sets 73 for the retained image,
and a fallback sets 71 for Pi OS. A deliberate halt requests tryboot
and all three markers select Pi OS there. The startup menu still offers
Pi OS. Desktop retries within a foundation keep their existing policy.
A shared boot which never reaches a second page flip gets a 20-second
deadline from cell startup. A reset does not rewrite the default.
By default a later cold start retries the adopted foundation. To change it, trial
and adopt the retained bank or [restore Pi OS](#standalone-pi-5-and-recovery).
`shared.py restore` only disarms a trial. It leaves the shared store
and the selected default in place.

An early firmware hang may require a manual reset. Removing power clears
the marker. A broken card, a failure before the marker is set, or
incompatible data can still require the saved Pi OS configuration and
a backup. Keep `garden/pi-os.txt` and the original images intact.

#### Keep a fallback across power loss

The [independent loader experiment](../host/pi5/loader/README.md)
runs one Linux kernel on a disposable pair. The installed path below
continues to use the Linux selector.

On an adopted pair, enable the optional selector from Pi OS. Use the
same Mac cross-build sysroot as `pi5-kms`. The trial changes only the
one-shot boot, leaving the current ordinary boot in place.
Selector boots [skip camera discovery](measurements/pi5-selector-firmware.md).
The retained foundation and Pi OS keep their existing settings. Use
the installing checkout for recovery and `cold` commands on an older
installation. The tools verify the generated firmware settings exactly.

```sh
gmake pi5-selector
python3 host/pi5/shared.py cold trial
ssh rpi5.local "sudo reboot '0 tryboot'"
# Wait for Home, then return directly to Pi OS with the board button
# or the paired reboot command. Check UART for "selector: confirmed".
python3 host/pi5/shared.py cold enable
python3 host/pi5/shared.py cold status
ssh rpi5.local 'sudo reboot'
```

`enable` requires a second page flip on the trial, matching firmware
and both adopted images, and a direct recovery return with marker 74.
An ordinary failure followed by a clean exit from the retained image
carries 71 and cannot qualify the selector. Use `cold cancel`
to disarm an unfinished trial. On an enabled installation, the ordinary
boot starts a small independent Linux kernel with the other cores still
parked in firmware. Only this first kernel uses `mem=1G`. Garden gets
its own command line and the full board memory. The selector reads
the kernel and archive from the read-only boot partition in 1 MiB
[requests](measurements/pi5-selector-startup.md). It uses
one preallocated 4 KiB file, `/garden-shared/next`, on Pi OS ext4.
Only the exact preferred identity padded with zeros permits an attempt.
It clears, flushes and checks the record before reading the preferred
image. Missing, incomplete and mismatched records take the fallback.

```mermaid
flowchart TD
  Start[Ordinary boot] --> S[Selector, firmware reset target A]
  S -->|Missing or invalid ticket| A[Reset to retained A]
  S -->|Consume B ticket on SD| L[Check B kernel, archive and command]
  L -->|Failure| A
  L -->|kexec with temporary observer| B[Start B]
  B -->|Reset before display| A
  B -->|Second page flip| OK[Restore B ticket on SD]
  B -->|Power lost before confirmation| Start
  A -->|Another reset| OS[Pi OS]
  A -->|Power lost| Start
```

The preferred kernel runs its own initramfs with an additional
`rdinit` helper. It holds only the open ticket across the SD detach,
drops privileges in the observer and runs Bedrock as PID 1. The
observer checks the panel's existing presentation signal for a bounded
interval. It cannot open the store. This confirms display startup.
It does not test input or protect against a later crash. A deliberate
early recovery exit can also leave A selected.

The retained boot takes an extra firmware restart. The selector never
rearms B on that path. From Pi OS use `cold retry` to explicitly allow B
again after checking both images, or `cold retain` to make A the direct
default and leave protection. Run `cold retry` from the checkout used
to install the selector. It verifies both command lines exactly, including
the memory limit. To switch roles, trial and adopt B again.
The board button and paired reboot still return to Pi OS. The ordinary
[Pi OS restore](#standalone-pi-5-and-recovery) accepts a protected
configuration even if both shared foundations are missing.

Keep the original firmware backup. Power loss before consumption can
retry B, which has not started yet. This scheme depends on working
firmware, the selector and SD flushes. It cannot repair a damaged card.

### Pi 5 serial console

With the Pi powered off and the Raspberry Pi Debug Probe unplugged,
connect the cable with a white three-pin plug at each end from **U**
on the probe to **UART** between the Pi's two micro-HDMI ports.
Leave **D** empty. Connect the probe to the Mac with a USB data
cable, then power the Pi through its own USB-C supply. Keep the probe
on a USB port that stays powered when the Pi restarts.

Garden already sends the early console and ttyAMA10 to this header.
Find the new device with `ls /dev/cu.usbmodem*` on the Mac. Open it
before boot at 115200 baud, 8 data bits, no parity, one stop bit and
no flow control. For example, substitute the device path in
`screen /dev/cu.usbmodemXXXX 115200`. The console shows boot and
shutdown messages. Use paired Ethernet for control and reboot.

### Paired Pi 5 development image

Use a direct Ethernet cable. On the Mac, find the adapter's link-local
IPv4 address with `ifconfig` and choose a different unused address in
169.254/16 for the Pi. With the KMS prerequisites installed, run from
the repository root, substituting the Pi's address.
Use Python 3.13 or later with `ssl.HAS_PSK` on the Mac. Install
libssl-dev, zlib1g-dev, libzstd-dev and libbrotli-dev in the arm64
sysroot for the paired build. Only this build links the TLS bridge.
The client binds to the Mac's current link-local address on each
request. With several such adapters, select the cable by setting
`PI5_INTERFACE=en7` (use the interface from `ifconfig`).

```sh
mkdir -p _build/kms
python3 host/pi5/debug.py pair 169.254.199.55
gmake pi5-kms PI5_DEBUG=1
```

Pair once. The command refuses to overwrite `_build/kms/debug.key`.
Keep both that file and `_build/linux-pi5/debug/` private. The debug
initramfs contains the same key in plaintext, including its copy on
the Pi's FAT boot partition. Anyone who can read it can impersonate
either end. Use a trusted Pi and cable. To retire a pairing, replace
both the trial and any standalone copy with ordinary builds and discard
the private builds and key. A change of Mac address needs no rebuild. Wait for
the adapter to regain a link-local address after reboot.

Follow the one-shot installation below with `_build/linux-pi5/debug/boot`
as the source directory. Run the ping within three minutes of bridge
startup. Retry while Ethernet comes back up. The optional kernel
netconsole is a separate, unencrypted diagnostic and is unnecessary here.

```sh
python3 host/pi5/debug.py ping
python3 host/pi5/debug.py stats
python3 host/pi5/debug.py cells
python3 host/pi5/debug.py log 0
python3 host/pi5/debug.py tree
python3 host/pi5/debug.py shot _build/home.png
python3 host/pi5/debug.py tap 120 163
python3 host/pi5/debug.py multitap 240 410 610 290 1050 460
python3 host/pi5/debug.py drag 630 56 658 70
python3 host/pi5/debug.py move 600 300
python3 host/pi5/debug.py key 1
python3 host/pi5/debug.py reboot
```

Coordinates are landscape pixels from the top left. A tap sends a
left-button click marked as direct touch, hiding the arrow.
`multitap` takes 1–16 pairs of coordinates and sends all contacts
together, then lifts them together. It exercises direct-touch clients
without synthesizing pointer clicks or Home gestures. Move and
drag use mouse input and show it again. The tree reports visibility
in `cursor`. Keys use Linux input codes (1 is Escape). Screenshots
require a new filename. Stats count completed presentations, requested
surface copies and up to 256 recent intervals under 500 ms. Check
`p99Ms` and `maxMs` alongside the median during continuous motion.
These intervals include pauses for input shorter than the cutoff.
The logo check compares the centered fbdev pixels before KMS takes over.
The paired renderer samples Linux uptime when its inspector starts
(`readyMs`) and when the first two KMS presentations complete
(`firstMs`, `secondMs`). These millisecond readings use the
Linux monotonic clock and exclude firmware and time spent loading the kernel
and initramfs before Linux starts. They don't time Ethernet setup.

Reboot ends the session and returns to Pi OS. On a one-shot boot the
helper exits if no ping succeeds in time. A [standalone boot](#standalone-pi-5-and-recovery)
can also confirm startup with a completed KMS page flip, without a Mac.
The helper exits if a gateway command takes over 30 seconds.
Bedrock restarts the trial machine when the helper disconnects. When
`watchdog` is true the helper also feeds the Linux hardware watchdog.
A failure before it starts can still require a power cycle.
[How the bridge works](m6.md#paired-pi-5).

### One-shot installation

Start with a Pi 5 that boots Raspberry Pi OS from an SD card, with the
usual single boot partition mounted at `/boot/firmware`. Keep its firmware
and board device tree. For a [serial console](#pi-5-serial-console), connect
the [Debug Probe](https://www.raspberrypi.com/documentation/microcontrollers/debug-probe.html)
before powering the Pi.

For the first installation, check that the four names below are unused
and there is no `autoboot.txt` selecting alternate partitions. From the Mac
with SSH access and noninteractive sudo on the Pi, run

```sh
gmake pi5-hello
COPYFILE_DISABLE=1 tar -C _build/linux-pi5/boot -cf - garden8.img garden.cpio garden.txt tryboot.txt |
  ssh rpi5.local 'cd /boot/firmware && sudo -n tar --keep-old-files -xf - && sync'
```

After successful installation, run `ssh rpi5.local "sudo -n reboot '0 tryboot'"`.
The [one-shot boot](https://www.raspberrypi.com/documentation/computers/raspberry-pi.html#fail-safe-os-updates-tryboot)
loads `tryboot.txt` in place of `config.txt`. Look for `7.3.10-garden-pi5`
and the store path (`/initial.store` for disposable Home, `/sd/garden.store`
for persistent Home or `/dev/ram0` for a test).
For hello, check for `hello from cell`, both timings and
`cell 0: exit 0`.
The hello and panel tests power off. Start the Pi normally to return to Pi OS, or power
cycle if the trial hangs. The trial files can stay for another one-shot boot.

For a direct Ethernet cable, optionally pass
`PI5_NETCONSOLE=6665@PI_IP/eth0,6666@MAC_IP/MAC_ADDRESS` to any of these builds.
Use the wired IPv4 addresses and the Mac adapter's Ethernet address.
Listen on the Mac with `nc -u -l 6666` before the reboot. The kernel
starts sending as soon as the link is ready. Early messages can be
lost while the Mac recovers its address. Use the UART for a complete
log. With this option, ttyprintk sends Bedrock output to both consoles.
Use a private link since the datagrams are plaintext and may be lost.

## Running a draft in Home

After `gmake full`, run the offscreen walkthrough from the repository root.

```sh
python3 tests/home-editor.py --preview /tmp/home-run
```

The fixture boots Home, Source, the gateway, compositor, GPU and clipboard
with `service=0 network=0`, a new disk and the guest compiler. It imports a
small graphical program and starts the original with `garden run`. The
Mac supplies test input, reads the scene and saves screenshots. The test
removes its profile at the end.

To follow along on your own program, use **Source** to select a namespace
with a graphical `main`. Choose **Edit namespace...**, change the text
and click **Save draft**, then **Run**. Use **+** to activate either
client. In the preview's app menu choose **Inspect Cell**, then **Show
Source**. Change the type of a text argument, save and run again. Check
the diagnostic in the editor. Fix it, save and run. Reopen the same
namespace after restarting with the same store.

The fixture also queues a competing branch commit during compilation,
edits the same draft before inspecting the first preview, rejects a stale
Run and checks the original data through MCP and the Source page. It
queries the scene during the second cold build, fills all 64 application
pins for a warm Run and reuses the first
preview label after restart to check that the committed count is gone.
[Measurements](measurements/home-run.md)

To [try Home itself](home.md#trying-home-in-a-window), run
`python3 tests/home-editor.py --home /tmp/home-frame`. On a fresh disk
it stages the [local G desktop](#boot-home-from-a-local-g-root) and
waits for confirmation with `service=0 network=0`. It changes
`sys.home.frame.BAR` from 24 to 36 in Home and opens Notes inside
the preview. It checks the boot selection and the original cells,
then uses the operator port to stop only the preview. In Home it commits
the draft and chooses **Use this system on…** and **This instance**.
The operator [approves preparation and selection](#boot-home-from-a-local-g-root)
separately. Save a new draft at 37 while the original desktop runs.
The next boot shows the 36-unit caption buttons and reopens the draft at 37.
Returning offline to the 24-unit buttons keeps a new conversation, the
commit and an unfinished edit to 38. Both boots run with the compiler
port disabled.
[Window manager measurements](measurements/home-frame.md) · [Installed Run](measurements/installed-home-preview.md)

## Replace one cell's runtime

### Edit and build in Garden

From [Home’s editor](home.md#editing-the-shared-runtime), select a
running app, open **Edit runtime...**, edit the G source and press
**Build runtime**. Confirm the target and press **Restart cell**.
Run `python3 tests/home-editor.py` to check this path with the Mac
agent service disabled, editing across pages, committing a namespace
and refusing a stale edit.

Use a running verified installation with Source and the current
`src` tree imported at `main`. The example edits just one definition in a
draft. The original [three G functions](../src/sys/runtime.g) remain at
`main`. The app and runtime builds stay inside Garden.

```sh
garden() { op=$1; shift; _build/garden "$op" -n dev "$@"; }
garden src open main trial
garden src show trial sys.runtime.memcmp
garden src put trial sys.runtime <<'G'
fn memcmp x str, y str -> int = {
  for i in 0..x.len {
    if x[i] != y[i] then return if x[i] < y[i] then -1 else 7
  }
  0
}
G
runtime=$(garden src runtime trial)
garden start tests.counter.main edit runtime="$runtime"
garden start tests.counter.main edit
```

`tests.counter.main` commits a count and exits. The last command returns
to the bootstrap runtime and reads the next count. For a running app use
its existing label and repeat its start options. Init checks the pair
before retiring the old writer. The replacement reopens the same label's
committed state. Other cells keep their current runtime.

`garden src runtime [where]` builds all three definitions at a ref, session
or commit (default `main`). It prints the runtime's byte hash. A runtime
alone is collectible. Use `runtime=<hash>` immediately after the label,
followed by `at=<where>` to select an app revision other than `main`, then
the usual flags. This path accepts a named G app without a `bedrock`
declaration or direct `prog` dependencies. Catalog and boot starts are
unchanged. The printed `linked` hash names the app binary. Use it directly
for offline starts or pin it to keep a rollback build after replacement.

Run `python3 tests/source-runtime.py` after `gmake` for the live two-cell
example. It changes a specific array copy, switches back, rejects bad
inputs, and restarts from disk without Source or the compiler.

### Link on the host

Boot a local instance with the current Bedrock, init and gateway once.
For a running instance named `dev`, the following restarts the label
`edit` with a modified `memcmp`. Its positive result changes from 1 to 7.
Keep the old app hash to switch back. The witness keeps printing 1.

```sh
garden() { op=$1; shift; _build/garden "$op" -n dev "$@"; }
hash_file() { shasum -a 256 "$1" | cut -d' ' -f1; }
app=tests/fixtures/runtime-watch.c
a=$(gmake -s runtime-app APP="$app" | tail -n1)
garden push "$a/app.bin"
garden start "$(hash_file "$a/app.bin")" witness discard
garden start "$(hash_file "$a/app.bin")" edit
sed 's/? -1 : 1;/? -1 : 7;/' cell/runtime/mem.c > "$a/seven.c"
b=$(gmake -s runtime-app APP="$app" RUNTIME_SRC="$a/seven.c" | tail -n1)
garden push "$b/runtime.bin"
garden push "$b/app.bin"
garden start "$(hash_file "$b/app.bin")" edit
garden console -l 20
garden start "$(hash_file "$a/app.bin")" edit
```

Use a G entry such as `APP=tests.hello.main` or a standalone C source.
The host links just that caller and writes the pair in a fresh build
directory. The installed SDK, ordinary guest builds, boot and program catalog
keep their original runtime. A fork inherits the selected runtime.
A missing or malformed dependency fails before init stops a live label.

A successful start pins the app as `app/<label>`. Collection follows the
binary's runtime digest even after the cell exits. In the example above
rollback moves `app/edit` back to A. To keep B too, pin its **app** before
collection. The runtime needs no pin of its own.

```sh
edited=$(hash_file "$b/app.bin")
garden pin saved-edit "$edited"
garden collect
```

After rebooting the same persistent store with `buildport=0` and
`network=0`, run `garden start "$edited" edit` using the saved byte hash.
`garden binaries` lists each pin and its hash. A start by byte hash needs
neither Source nor the compiler. A cache containing authenticated compiled
rows still needs a verified installation for collection. See the
[cache contract](store.md#the-binary-cache).

Run `python3 tests/runtime-replace.py` after `gmake` to exercise live
replacement, collection and offline starts on a disposable disk.

## Choose a run

Run `./run.sh` to open Garden Home in a window. It boots init, Home, the gateway,
the source owner, the GPU cell, the clipboard, the filesystem and the llm
cell through `_build/garden boot`. The llm cell answers Home's threads with
the G model when the store holds it ([put it once](llm_plan.md#trying-it)).
On a store without it init starts no llm cell, and the
[agent service](m6.md#7-garden-on-the-mac) uses Claude Code on the Mac to
answer Home's threads. Use `_build/garden halt` to stop the instance.

Put options before binaries. Each binary starts one cell. Role indices count
binaries from zero. When a role is named, `run.sh` adds init last and init
wires the named cells. With no role, two test binaries can talk directly over
their boot channel. [Init and the roles](source.md#8-init-and-the-root-function)

| To exercise | Options or procedure |
|---|---|
| A single disposable boot | `incognito=1` runs on a copy-on-write clone of `_build/store.img` and discards it at power-off. Leave this off to verify a commit across boots on a test store. |
| A time limit for a test | `timeout=30` gives the run 30 seconds. Use a positive whole number of seconds. Runs with `display=` or `agent=1` have no default time limit. Other test runs default to 120 seconds. If the guest is still running at the deadline, the runner exits with status 3. |
| Memory limits | `mem=<MiB>` sets the VM's memory (default 2048). A gateway's `load` and `start` accept `ram=<MiB>` for the slot's share; init gives one that names none a half of the machine. A line without init gets `cellshare=2`, each cell Bedrock boots a half, unless it names its own `cellshare=<n>`. [Large-cell recipe](../tests/grown.c) |
| A window or screenshots | `display=800x600` (points) needs `gpu=<cell>`. With `frames=<n>` and the offscreen compositor, the first frames go in `_build/frames/` and their hashes on the console. `input=tests/clicker.input` replays timestamped events. [Display and input](vzrun.md#2-the-window-and-the-runner) |
| Persistence and recovery | `fork=<cell>` forks the selected heap and store for the lifetime of the run. `snapshot=<cell>` writes and later verifies a RAM snapshot. `discard=<cell>` allows a development start to reset incompatible persistent roots. These options require a run without role words. [Persistence](m2.md) |
| Home's model, the llm cell | `llm=<cell>` with `fs=` and `gpu=` starts the [llm cell](llm_plan.md): init gives it a Channel to the gpu cell as its client, and grants it its model, a blob constant, from the store, which the cell maps at its first read. A store without the model starts no llm cell, and the outside agent answers Home's threads. With `home=` it gives Home the right to open conversations with it. |
| Run the packaged app | `host/macos/package.sh` builds `_build/release/Garden.app`. Set `GARDEN_PROFILE` to a test directory to try its bundled disk. [Standalone app, version changes and signing](vzrun.md#9-gardenapp-by-itself) |

This offscreen run replays clicks and captures the resulting frames.

The default `./run.sh` boots Home as the display owner. To inspect a
disposable Home desktop and launch an unchanged scene binary:

```sh
_build/garden boot -n canvas-home offscreen=1 incognito=1 home=0 gateway=1 source=2 gpu=3 \
  _build/apps/home.g.bin _build/apps/gateway.g.bin _build/apps/source.bin _build/apps/gpu.g.bin
_build/garden load -n canvas-home _build/tests/color_atlas.g.bin client
_build/garden tree -n canvas-home
_build/garden halt -n canvas-home
```

A standalone compositor takes the same scene binaries:

```sh
./run.sh compositor=0 gpu=2 frames=250 input=tests/clicker.input \
  _build/apps/compositor.g.bin _build/tests/clicker.g.bin _build/apps/gpu.g.bin
```

For a continuous WebGPU workload, run [Balloons](../src/balloons.g).
Three letters float at a time. When one pops or floats away, the next
letter in A–Z takes its place. The sequence wraps and skips letters
still in the other lanes. The app builds the alphabet's meshes at
startup and draws the visible letters with a depth buffer
and [reflective foil shader](../src/balloons.wgsl). Each frame
acknowledgment lets it present another picture on the shared texture.
In Home, open `balloons.main` in Source and choose Run.

```sh
./run.sh incognito=1 background=1 display=1280x720 compositor=0 gpu=2 \
  _build/apps/compositor.g.bin _build/programs/balloons.g.bin _build/apps/gpu.g.bin
```

For a running desktop that accepts new clients, use the CLI. The inspector's
`tree` lists nodes. `shot` captures the display. `console` reads the cells'
output. The [CLI and MCP reference](m6.md#7-garden-on-the-mac) covers input,
cell control, named instances and the scope of each command.

```sh
_build/garden boot offscreen=1 incognito=1 compositor=0 gateway=1 gpu=2 \
  _build/apps/compositor.g.bin _build/apps/gateway.g.bin _build/apps/gpu.g.bin
_build/garden load _build/tests/ui_demo.g.bin client
_build/garden input -f tests/ui_demo.input
_build/garden tree
_build/garden shot
_build/garden halt
```

To exercise compositor recovery, run `python3 tests/desktop/recovery.py` after
the build. It opens a private named instance in the background. Leave part
of its window visible so macOS continues supplying drawables.
The test links a fault injector into the production compositor binary. F12
traps after Home and UI demo have drawn. It checks the Display loan slot and
object, each restarted cell's incarnation, the replacement's first frame,
the client's visible response to a click, and the counter and incarnation of
an unrelated running cell. The compositor sends malformed readiness messages
with a Memory attachment. The replicator holds the graphical client's heap
during the restart to exercise a busy start and admission of other work.
The test repeats the recovery with Home as the display owner on an offscreen
Display. It also holds Home’s own store busy so init must retry the
prepared boot with its writer loan intact. The restored Home must list
the client and route input to it. Each instance halts at the end.

For Home, use its [sample and live runs](home.md#8-trying-it) and the
[test input](../tests/home-live.input). When testing the agent service,
set `GARDEN_AGENT_HARNESS` to a stand-in before `garden boot`. The real
harness charges the person's account.

To check Home’s Show Source action with an older source graph, run
`./run.sh incognito=1 _build/tests/home_source.g.bin`. The console names
each part it passed and `exit 0`. The test exercises a
cell list that arrives first, fragmented program names, an in-flight ref change
and a thread query during a 35-message namespace save. It also checks
Home replacement during a request, Source closure and the difference
between accepting a stop and observing the old incarnation disappear.

`./run.sh incognito=1 _build/tests/home_look.g.bin` checks every color
Home derives from its seven base colors, and that dark palettes get light
icons and readable text on their accent. Expect `home_look: ok`.

For [live inspection](m6.md#observing-the-live-cell-list), run
`./run.sh incognito=1 first=0 _build/tests/live_cells.bin`. Expect
`live cells: ok` after one-record pages, a full CQ, pause, resume,
exit and slot reuse with the boot reader closed.

## Keep a development Garden on this Mac

### Use an installed development desktop

```sh
gmake
./run.sh dev installed
```

Repeat the second command to reopen the same Garden. By default the
profile is `~/.garden-dev-installed`, separate from `./run.sh dev`.
For another fresh Garden, use a checkout without a `dev-installed`
instance link and set `GARDEN_PROFILE` to a new directory outside it.
Use the same directory on every launch. Keep existing profiles on their
current boot.

The first launch imports a copy of `src/`, starts `main` and `upstream`
together, stages `sys.garden.main` and activates it. The shipped root selects
Home with [Drawings](#drawings-in-home). My Garden opens on its own.
Choose **Sources** to browse code or conversations. **+ → Project Tools**
opens the three-pane developer window.
Setup waits for the desktop to confirm and the temporary VM to stop
before publishing `disk.img`. Keep its private `build-cache.key` with it.
The temporary installation reuses an existing key.

Run the same command after a compatible rebuild. Existing installations
keep their selected desktop, including earlier versions with plain Home.
Checkout and installed Home share conversations, agent drafts, the source
graph and the public filesystem. Returning to checkout leaves Personal
in place. A profile explicitly using the separate Drawings grant keeps
its own files on that grant.
Editing the checkout, `main` or a draft leaves the selection alone.
Use the [review and choice workflow](#boot-home-from-a-local-g-root)
to change it. The shipped composition uses the external agent. See
[local model availability](#an-optional-model-on-the-installed-desktop).

```sh
_build/garden roots -n dev-installed
_build/garden halt -n dev-installed
./run.sh dev installed checkout    # checkout binaries on the same disk
_build/garden halt -n dev-installed
./run.sh dev installed             # back to the selected system
```

Both commands accept `background=1`. Leave part of the window visible
for Home to present its first frame, or use `offscreen=1` for tests.
Wait for shutdown before restarting.
An offline or fallback desktop can open without management access. If
verification fails, check `_build/dev-installed.console`, halt any running
instance, and restore the matching key and compatible build. The launcher
never reinstalls over an existing disk. Only the link
`_build/dev-installed.store.img` lives in the checkout.

`python3 tests/dev-installed.py` exercises first launch, failure and
retry, key reuse, unavailable compiler access and returning from the
checkout. It uses a private copy of the runner and a disposable profile.
See [installation and Personal timings](measurements/installed-drawings.md).

### Use the checkout desktop

After `gmake`, run `./run.sh dev`. Open Source in Home to edit a program.
The first launch imports a copy of this checkout's `src/` before opening
Home. Personal `main` and `upstream` start at the same commit. Reopening
leaves both refs alone. The named instance is `dev`. To run a program at your graph's
`main` from the terminal, for example, use
`_build/garden run -n dev tests.hello.main main`.

Quit Garden or run `_build/garden halt -n dev`. After updating the checkout
and rebuilding, run `./run.sh dev` again. Each launch uses the checkout's
kernel, Bedrock, compiler and Home binaries. Your refs, drafts and program
data stay on the same disk. This is the [binary boot](source.md#8-init-and-the-root-function)
used by `./run.sh`. It leaves the boot slots alone. The graph keeps its
own copy of the libraries and system source. For a language change, see
[how to export with the old build](source.md#7-the-mirror) before updating.
The [store compatibility contract](store.md) applies to this disk too.

The profile is `~/.garden-dev` or a separate directory you choose with
`GARDEN_PROFILE`. Keep it outside the checkout. The link
`_build/dev.store.img` points to its `disk.img` and can be recreated
after a clean build. To switch profiles, halt dev and remove just that
link. Use `./run.sh dev background=1` for tests. Plain `./run.sh` still
uses `_build/store.img`. The [packaged app](vzrun.md#9-gardenapp-by-itself)
keeps its own profile and disk version.

### Try the Home rail

After `gmake`, run `./run.sh dev`. Home opens on the rail. For the Drawings
workspace with its separate profile (`~/.garden-home2`), run
`./run.sh dev home2`. This starts [Drawings Home](../src/sys/home/drawings.g)
and seeds the source graph on first use. Allow time for the first build
of the files service. Use `background=1` or `offscreen=1` for tests with
that profile and `_build/garden halt -n home2` to quit.

This workspace starts the Garden AP client and uses Node.js to unlock
the development vault for sign-in and **Share**. It creates a private
`device.secret` in the profile on first use. Keep it with the profile.
To use an existing device secret instead, set `GARDEN_VAULT_SECRET` to
its path on every boot. **Copy Hash** works offline.

Press a tile to activate it. Option-Command-Left/Right activates the
neighboring tile. If needed, the rail scrolls just enough to reveal
it with a 100 ms ease-out. Command-Tab cycles forward through the
rail and Shift-Command-Tab cycles back when the host passes those keys
through. macOS usually keeps Command-Tab for its own app switcher.
Pan horizontally, or scroll vertically over a
caption, a gap or the space below the windows. Once the rail starts
moving it keeps that axis through momentum, even over a scrolling view.

Drag a caption to reorder. Hold the pointer near either edge to scroll
the rail, faster as you get closer. Release to settle the tile into place.
The rail has a quarter screen of extra room after the last tile. Drag the
grip to resize or double-click it to zoom the window on its left within
the rail. Double-click again to restore its width. Tap the caption for
commands. Use **+** to insert a browser or show an existing window,
even when the rail is empty.

Only the active tile shows controls. The cross or Command-W closes it.
The square or Shift-Command-F expands it into its own fullscreen space.
Control-Escape or Shift-Command-F returns it to the rail. Use
Control-Command-F for the Mac window's own fullscreen mode.

Hold Option and swipe vertically with two fingers to switch spaces.
Pause to hold both spaces in view. Lift past halfway or flick toward
the next space to finish. Drag back before lifting to stay put.
Outside Skyview, Option-Command-Up/Down switches spaces.
Control-Up/Down and Option-Control-Up/Down also work when macOS
passes them through. Each space holds a rail or a fullscreen
window. Each rail remembers its active window and scroll position. A pull
past either end stretches the space and springs back on release.

Press Option-Space to zoom out to Skyview, a live map of all spaces.
Left and Right select windows on a rail. Up and Down move between
spaces and remember the last selection on each rail. Press Return
to enter the selection, or click or tap a window. Right-click a
window or hold it for half a second to open its menu. Escape dismisses the menu.
With the menu closed, Escape or Option-Space restores the original
view. Scroll vertically or drag the background to see more than
four spaces. Scroll horizontally over a long rail to see its other windows.

Skyview's clock is informational. From a window, press
**Option-Command-Space** or select **Settings** in My Garden.
Choose **Date & Time** to adjust the clock's UTC offset for this Home
session. **Storage** shows the local drawing catalog and lets you
refresh files. **Account** opens Home's sign-in dialog. **Network**
demonstrates interface switches with sample data. Changing a switch
has no effect on the computer's connections.

Drag a space's number or the names beside it up or down to move the
whole space. Hold near the top or bottom to scroll while dragging.
Click **+** to add an empty rail or drag a window onto the
button to start a rail with that window. Drag a window along a rail
to reorder it. Drag it onto another rail to place it at the blue
insertion line. Drop between spaces or below the last space to create
a fullscreen space.
Drag a fullscreen window up or down to reorder its space, or onto
any rail to restore its window width. Control-Escape from fullscreen
returns the window to its original rail and slot.

Release to keep arranging, then press Return to enter the selected
window. Escape during a drag leaves the map without committing that
move. The original rail can move but always exists. Remove an added
empty rail with its cross once no fullscreen window needs its return slot.

To try an app that can exit fullscreen, run this in another terminal
from the checkout. Its row scrolls horizontally. In fullscreen, press
**Exit fullscreen** to return to the rail.

```sh
_build/garden load -n home2 _build/tests/fullscreen.g.bin client
```

### Update development source

After pulling, rebuild and reopen with `gmake && ./run.sh dev`. To bring
the checkout into [Source](source.md#updating-garden), use a fresh session
on `upstream`. Keep the checkout still during import. Stop on any error.

```sh
devsrc() { _build/garden src -n dev "$@"; }
devsrc open upstream incoming && devsrc import incoming src
```

If import prints a tree hash, `devsrc diff upstream incoming` shows what
changed since the last release you obtained. Commit the new release and
compare it with your personal tree.

```sh
if release=$(devsrc commit incoming "$(git rev-parse HEAD)"); then
  devsrc abort incoming && devsrc diff main "$release"
else
  printf '%s\n' "$release" >&2
  unset release
fi
```

If another writer advanced `upstream`, commit can leave conflicts in
`incoming` (status 3). Inspect `devsrc conflicts incoming`, resolve them
and retry the commit before proceeding.

If import printed `unchanged <commit>`, skip the commit block. Set
`release` to that hash and run `devsrc abort incoming && devsrc diff main "$release"`.
This also covers a stop between obtaining and merging a release.

When ready, merge the **reviewed commit** even if `upstream` has since moved.

```sh
review=update-$(date +%s)
devsrc merge main "${release:?Review a release first}" "$review"
```

Status 3 leaves `main` unchanged and opens a session for source conflicts.
Run `devsrc conflicts "$review"`, resolve the listed names with `devsrc put`
or `devsrc delete` and run `devsrc commit "$review" "Resolve update"`.
This session stays open. Use a fresh name next time.

A clean merge advances `main` even if a personal program calls a removed
function. Run `devsrc check main` to check the merged tree. For an
`E007` at that call, open a new session with `devsrc open main repair`,
edit the caller, then run `devsrc check repair` and
`devsrc commit repair "Update caller"`. Other programs can still build.
No source operation here activates a boot root.

An old tree can fail `check` with `E032` for a retired namespaced
declaration and still [merge normally](source.md#when-the-language-changes).
If the compiler cannot parse the old source, preserve the profile and
use a compatible build on a separate copy of the halted profile.

After an interruption, inspect `devsrc sessions`, `devsrc log upstream` and
`devsrc diff upstream incoming` before resuming a staged import or closing
your own scratch session. For a profile without `upstream`, first identify
the original release commit in its history and run
`devsrc merge upstream "$original"`. Stop if you cannot verify it.
Never substitute today's personal `main` or use the one-argument mirror
import to update it. Run `python3 tests/source-update.py` to exercise the
sequence on a disposable instance.

## Source graph and boot roots

The instance's graph is canonical. Git and the Mac build see its export in
`src/`. A gateway and a source cell let the CLI import and inspect that tree.

```sh
_build/garden boot offscreen=1 gateway=0 source=1 \
  _build/apps/gateway.g.bin _build/apps/source.bin
_build/garden src import src
_build/garden src list main
```

Import after a file edit. After graph edits, `_build/garden src export src`
writes the tree back for git. The ignored `src/.base` records the base
commit so that an import can merge intervening changes. [Mirror and merge](source.md#7-the-mirror)

Run `python3 tests/source-import.py` to export the bundled graph, add a personal
copy of Hello, and import it over multiple records. The test interrupts a transfer and
interleaves two CLI imports before commit and before export. It also swaps two
namespaces and runs their callers to check that each reaches its original function.
`gmake test-mirror-root-macos` exercises host writeback after renaming the
locked directory.

Run `python3 tests/remote-instances.py` for [instances of another machine](m6.md#an-instance-on-another-machine).
It plays both machines on this Mac. To use a second one, build this
checkout there and name it, as in `--host me@studio.local:/Users/me/garden`.

A boot with binaries is a test run. On a store with a staged root,
`_build/garden boot` boots current and `system=<root>` selects a slot by
hash. The `roots`, `stage`, `try`, `activate` and `good` operations, including
fallback after unsuccessful starts, are in [Boot by hash](source.md#9-the-binary-cache-boot-and-the-way-back).

### Boot with Firecracker

`gmake firecracker` builds the media for a Linux arm64 host and
`python3 tests/firecracker/test.py` checks the runner on the Mac.
See [Garden on Firecracker](firecracker.md).
`python3 tests/firecracker/service.py` checks the
[service that hands out workers](hosting.md#run-it).

### Boot an arm64 virt disk

On an Apple silicon Mac, install the [kernel build dependencies](../linux/build.sh),
Homebrew `mtools` and `qemu`. Use a checkout path without spaces.
Run `gmake -j12 virt-disk`. It prepares a counter in a disposable Mac VM,
confirms its first visit and prints the path of a new `garden.raw`.
The first build downloads and checks the pinned Linux source. The
case-sensitive build volume under `_build/linux-virt/src` is reused.

Attach that file as the only virtio PCI disk on an arm64 virt VM
with EDK II, the Mac build’s arm64 instruction set (use `-cpu max`),
a virtio RNG and a PL011 serial console.
Run the following in the printed disk's directory. A normal boot needs
only the disk and stock firmware.

```sh
qemu-system-aarch64 -machine virt,accel=tcg,gic-version=3,acpi=off \
  -cpu max -smp 2 -m 512 -display none -monitor none -serial stdio \
  -nic none -device virtio-rng-pci \
  -bios /opt/homebrew/share/qemu/edk2-aarch64-code.fd \
  -drive if=virtio,format=raw,file=garden.raw
```

Expect `disk root 1 visit 2`, G root readiness and power off. Repeat
with the same disk for visit 3. The disk is writable. Use only test
files and keep each disk attached to one VM at a time.

`gmake -j12 test-disk-boot` creates a fresh disk and runs the
[acceptance test](../tests/disk-boot.py). It switches roots using
only the stopped store, exercises a one-shot kernel trial and a
pre-init failure, then checks recovery with lost firmware variables.
The test programs private variable flash in the EDK II shell on a
separate scratch disk. Garden itself boots directly from its disk.
See [the measurements and limitations](measurements/virt-disk.md).

### Read a staged binary from G

After `gmake`, run `python3 tests/bootstrap.py`. On a disposable disk
two copies of [the boot pair test](../tests/fixtures/bootstrap/pair.g)
move their writers to children and keep their readers. Both deliberately
fault on a second take. The test reads a known digest and exercises
refusals. It stages a [headless root](../tests/fixtures/bootstrap/staged/system.g),
a G child and a C content leaf. A fixture replaces only trial’s inline first cell
and updates its build binding. Each offline boot opens the retained graph,
checks for leaks across eight refused starts and launches `#system`.
The first cell drops its initial grant reader before starting the root.
The root reads a public font, checks that its child replies with 7 and
runs 2,048 workers while holding an earlier Cell. Each batch also stops
a blocked worker by dropping its Cell and checks a deliberate fault.
Expect three Memory uploads, one root Program with its holds rising from
two to three, stable live and idle share charges, `late result 237 once`
and `offline system exited`. The binary inventory must remain unchanged.
This trial neither activates nor confirms a build.

### Confirm and recover offline

The second half of `python3 tests/bootstrap.py` uses the same disk. It
seeds C init's vault label and pending retirement record. Ordinary
`garden stage` selects the manifest’s G first cell for the
[offline root](../tests/fixtures/bootstrap/offline/system.g). A boot by
hash leaves good empty. Activation through the offline management VM
restarts into the pinned Bedrock. The root checks its child's 7, sends 1
and exits immediately. Expect one confirmation and zero attempts in
both current and good.

For a rebuild of the same source, the fixture relinks the first cell
with [two faults](../tests/fixtures/bootstrap/confirm.c) and changes
only trial on the disposable disk. The first confirmation sees the old
build binding. The second reaches Bedrock with an invalid COMMIT and
both edits prepared. Each must fail. Another staged root exits zero
before replying. Each pair of attempts must end in `booting good`.
On visit 9 a hash selects current explicitly. Its readiness must leave
the two spent attempts and the previous good intact. Check the continuous
visit count, cache inventory, known executable bytes and both heap fields.
[Image sizes and recovery results](measurements/g4-confirm.md)

### Boot a local G system

From the repository root on an Apple silicon Mac:

```sh
gmake
./run.sh incognito=1 _build/tests/selection.bin
./run.sh incognito=1 first=0 _build/tests/image.bin
python3 tests/boot-source.py
```

The selection test checks incomplete, conflicting and oversized choices.
The image test checks the exact 4 MiB limit, one byte over, a bad digest,
reuse while live, release at the last drop and that a program linked
against another runtime takes exactly that artifact.
The boot test stages two programs that start each other and share a
self-referencing worker, collects the cache and runs them offline.
It uses a fresh 512 MiB store and an isolated Mac profile. It prints
the commands, full hashes, child output, boot attempts and final slots.
It boots a child over 2 MiB offline and checks that one over 4 MiB leaves
the trial intact. It also boots a root naming Home, the gateway, Source,
vault, clipboard and GPU relay, collects the binary cache, checks the
surviving Home image and boots again without the network or compiler.
In a copy of Home it changes a sidebar label and checks
that a pointer click opens Source and typing reaches the composer. Losing
Source, the relay or the gateway before Home presents and losing the root before
confirmation each test fallback to good. After activation the CLI checks
the cell list, clicks the gateway row and reads its capabilities in Home's
scene. It opens the child namespace and its main function in Home, compares
their definition hashes with the CLI and checks the graph revision against
the management boot. It also tests a minimal root's PING and HALT and
refusal of an unrelated binary under the Source label.
Pass `--packaged-build /path/to/older/_build` to also boot a version 2
root with that build's Bedrock, init and gateway. Its Bedrock must
support the disk's store format and its init must understand the image's
public asset catalog. Keep the three binaries from that build together.
For a build from before the rename, pass a fixture directory containing
that image's `/init` as `bedrock` and its matching `apps/` directory.
A Bedrock binary with a shared runtime supplies the version its init and
gateway require, even on an unverified boot. The current management
boot activates the source slot because a version 2 init cannot read it.

For a manual run, choose a new instance name. Only the management boot
needs a gateway, Source and the local compiler.

```sh
name=g4-local-$(date +%s)
export GARDEN_PROFILE=$(mktemp -d)
tree=$(mktemp -d)
cp tests/fixtures/g4/*.g "$tree/"
cp src/sys/platform.g "$tree/platform.g"
garden() { op=$1; shift; _build/garden "$op" -n "$name" "$@"; }
garden boot offscreen=1 service=0 network=0 gateway=0 source=1 _build/apps/gateway.g.bin _build/apps/source.bin
garden src import "$tree"
first=$(garden src hash main system.main | cut -d' ' -f1)
garden stage "$first"
garden try console=1 buildport=0 "$first"
garden activate "$first"
```

The G root waits for the child's reply, signals readiness and exits.
The activation acknowledgement means init has committed current. A stored
gateway that accepts only the hash may restart before answering. In that
case the CLI reports the send and gives the console path. Look there for
the selected hash in slot current and the child's greeting. When G
reports ready, init copies that build to good. After the VM powers off,
start the management boot again to edit and stage the second edition.

```sh
garden boot offscreen=1 service=0 network=0 gateway=0 source=1 _build/apps/gateway.g.bin _build/apps/source.bin
sed -i '' 's/first edition/second edition/' "$tree/child.g"
garden src import "$tree"
second=$(garden src hash main system.main | cut -d' ' -f1)
garden stage "$second"
garden halt
garden boot console=1 buildport=0 system="$second"
garden boot console=1 buildport=0 system="$first"
```

These console boots have no network device, compiler or gateway. Expect
`G4 child: second edition` and then `G4 child: first edition`. The
automated test also faults a candidate before readiness. An explicit
`try` on a clone ends after that fault. Activating it on the original
disk boots current twice, then boots good and prints the first edition.

### Boot Home from a local G root

Run `gmake` for the Mac target. The distributed graph contains
[`sys.garden.main`](../src/sys/garden.g). Only the [native digests](source.md#c-content-leaves)
come from the build. Edit the entry in Source like any other function.

Run `python3 tests/installed-garden.py` on its own in this checkout.
The test rebuilds the image and runner manifest. Another VM starting
during that rebuild can lose access to the compiler.
It populates a disposable profile on the checkout boot before staging the
desktop. A trial slot runs without the personal display or filesystem
grants. Activation opens the selected workspace. The test then selects an edited
entry, moves `main` again, saves a draft and checks two installed boots
and a return to the checkout. A hash alone cannot start a model.
The test declares a small model dependency in the next selection and
checks its GPU stream through Home recovery.

**Keep existing profiles on `./run.sh dev`.** Use a compatible foundation,
compiler and profile key throughout this exercise.

| What you open | What the test checks |
|---|---|
| Conversations | Write in Home on each boot and read both threads back on the checkout. |
| Source | Preserve commits, `upstream` and drafts from both boots. The selected build stays independent of edits. |
| Independent program | The same counter reports 1, 2 and 3 under `visits` and independently 1 and 2 under `other`. |
| Files | Read a checkout blob outside the retained catalog and return with a second blob written on the installed desktop. |
| [Drawings](#drawings-in-home) | The separate compatibility test reopens a packaged drawing with an installed choice that explicitly selects the Drawings grant, then returns. |

The installed desktop starts the vault and lets Home request disposable
previews and suggest a commit. The verified operator retains named starts.
The [local model](#an-optional-model-on-the-installed-desktop) is optional.

Review the whole desktop before activation. Installed programs can read
and write the [granted data](source.md#desktop-services-and-authority),
including during a first boot before confirmation. Returning to a previous
program leaves those writes in place. A trial slot opens `#display`
separately. Earlier named-child data also stays separate. There is no
migration between stores.

Start with an **empty disposable profile** outside the guest share. Keep
its `disk.img` and [build-cache key](source-build.md#verified-installations)
together. Stop on any error. Import a copy because the mirror writes
`.base` and exports the committed files back into its directory.

```sh
name=g4-home-$(date +%s)
export GARDEN_PROFILE=$(mktemp -d)
mkfile -n 1g "$GARDEN_PROFILE/disk.img"
ln -s "$GARDEN_PROFILE/disk.img" "_build/$name.store.img"
cp -R src "$GARDEN_PROFILE/src"
rm -f "$GARDEN_PROFILE/src/.base"
garden() { op=$1; shift; _build/garden "$op" -n "$name" "$@"; }
garden boot offscreen=1 service=0 network=0 gateway=0 source=1 _build/apps/gateway.g.bin _build/apps/source.bin
garden src import "$GARDEN_PROFILE/src"
revision=$(cat "$GARDEN_PROFILE/src/.base")
garden src merge upstream "$revision"
garden src abort mirror
garden src show "$revision" sys.garden.main
desktop=$(garden src hash "$revision" sys.garden.main | cut -d' ' -f1)
garden stage "$desktop"
garden activate "$desktop"
```

This first installation starts `main` and `upstream` at the same commit.
Activation restarts the instance. A gateway ping can precede Home's
first frame. Wait for confirmation, then reopen the same disk with
no binaries or hash. The running `current` and `good` should name the
selected desktop with zero attempts.

```sh
console="_build/$name.console"
tries=100
while ! grep -q 'init: G root ready, current copied to good' "$console" && [ "$tries" -gt 0 ]; do
  sleep 0.1
  tries=$((tries - 1))
done
if grep -q 'init: G root ready, current copied to good' "$console"; then
  garden roots
  garden halt
  garden boot background=1 service=0 network=0
  garden cells
else
  tail "$console" >&2
fi
```

Choose **Sources → Garden → Refs → main** and select `sys.garden.main`.
Inspect `#gateway` under **Instances → This instance → Running Cells**
to see its read-only Instance. Use `garden tree`
or `garden shot -f "_build/$name.png"` after presentation. On a later
launch use just `garden boot background=1 service=0 network=0` with
the same profile and name. Keep the foundation and compiler
compatible. To [update source](#update-development-source) separately,
use `garden src` for this instance in place of `devsrc`.

For a one-off trial, check `garden roots` before halting. Only use
`garden boot offscreen=1 service=0 network=0 system="$desktop"` for this
purpose when **trial** holds that exact root. A source hash that names
two different builds in the slots is refused. Use the **build** hash from
`garden roots` then. Equal builds start from trial, then good, then
current. A match in good or current opens personal data. A foreground `garden boot background=1
network=0 "$desktop"` stages a missing hash and streams the console.
Add `buildport=0` to require the stored build. A bare hash runs headless.

With the verified gateway, use `garden src build` and
`garden start HASH LABEL [client]`. With `buildport=0`, an edited gateway
or a different build-cache key, the desktop keeps inspection, Source
and halt without application management.

After the installed desktop confirms, open **Instances → This instance**.
Choose **Review System...**, check the commit and select **Request Review**.
The gateway keeps the latest suggestion until Home disconnects. Main may
advance without changing the request.

On the operator port, run `garden roots home`. Check the installation ID,
current and trial, and compare the full commit with the one you reviewed.
The operator resolves `sys.garden.main` at that commit through Source.
Use the printed source hash and `if=` value to approve replacing trial.
The port carries the authority. The review hash alone grants none.

```sh
garden roots home
garden stage SOURCE_HASH if=REVIEW_HASH
```

To review a source hash directly, use the first hash from
`garden src hash COMMIT sys.garden.main` instead.

```sh
garden roots SOURCE_HASH
garden stage SOURCE_HASH if=REVIEW_HASH
```

This replaces trial only. A different store identity, source hash or slot header invalidates approval.
The running system needs a verified installation and local bootstrap
bytes. Explicit trials and recovery boots cannot replace themselves.

For a compatible trial, review the builds in `garden roots`. Use the
trial **build** and the new `if=` printed there. The Source hash alone
can name several builds.

```sh
garden roots
garden choose TRIAL_BUILD if=CHOICE_HASH
garden roots
```

The reply confirms the next boot. Keep working as long as you like.
After a lost reply inspect `garden roots` before acting. If current
holds B and good still shows A as running, the choice committed.
Another stage or choice waits for a confirmed current. When ready,
use `garden halt` and power on normally, without a system override.
First installation, a different first cell and packaged activation
still use the management path. Run `python3 tests/live-stage.py` for
Home's request, installation mismatch, stale approval, continued work, power loss, offline boot and return.
It also edits stopped copies of the disk without the key, refuses a source hash that
names two builds, fails a choice's commit and starts a disk that lost its key.

On a stopped development instance, return to the previous confirmed
source build on the same Bedrock and C init with

```sh
garden boot -n NAME offscreen=1 network=0 buildport=0 system=previous
```

Use this only with compatible data. The older program reopens today's
files. It leaves Source refs, drafts and the prepared trial in place.
A successful confirmation makes the system you left the next previous
choice. Use the option for one boot only. This requires neither a gateway
in the outgoing system nor a management boot. The G-only headless first
cell does not maintain a previous choice. [Boot sequence](source.md#staging-and-boot)

Run `python3 tests/desktop-start.py` after `gmake full` for a cold client start,
explicit cache hit, edit and replacement, failed build, reboot, vault-backed
retirement and a modified gateway. The test replaces a client under
the same Home, then faults Home with the client attached. It checks
both loans from the G root, Input and inspection rights, cleared scene
headers, the client's new scene and committed data, a ticking headless
child and a paste across Home replacement. It also checks intentional
exit, a stale reply, failed replacement and exit before boot readiness. Add
`--native` to [verify the clipboard device](clipboard.md) with an isolated
pasteboard. `python3 tests/boot-source.py` exercises
compiler-free restart and fallback to good. Run `python3 tests/boot-assets.py`
to stage a root and child that share a font. Only the child needs the
panel blob. The test changes icon ink and a Unicode line class independently.
After collection, both first cells boot with a loader that omits the compiler
and system catalog. The test checks G fallback to good, C return to previous
and refusal after removing a retained catalog on a disposable copy.

### Boot a shared G system

On a stopped instance, give the CLI the root's full source hash in hex or
the base58 spelling copied by Home's Share action. The CLI streams the guest
console until power-off or interruption. A root that exits before signaling
readiness returns a boot error. Only a missing slot starts preparation. A complete local
source closure builds offline. On a source miss, the preparation boot runs
Source's Add protocol and waits for the verified closure before staging.
Accepted inventory batches and payload pieces extend the 120-second idle
deadline. The progress clock spans AP reconnections. Object and byte
counts report completed, verified objects in the current conversation.
The checked closure gets the usual installed source pin. Every boot uses
the named instance's disk. The selected boot has no agent
port, compiler or network device. The CLI reads init's exit status from
Bedrock on a separate console. Init exits successfully after the
G root signals readiness and exits successfully. Use `garden activate`
to change current.

A packaged Garden uses the signed-in profile's Garden AP connection. In a
checkout, a named instance enrolled with the built-in AP uses its existing
device secret file from `GARDEN_VAULT_SECRET`. For two development Gardens
on the same Mac, configure a direct link to a publisher booted with
`peer=1` on Source. With the system authored on that publisher:

```sh
g=_build/garden
hash=$("$g" src -n author hash main system.main | cut -d' ' -f1)
"$g" src -n author publish "$hash"
export GARDEN_SOURCE_PEER="$PWD/_build/author.peer.sock"
"$g" boot -n friend "$hash"
"$g" halt -n author
"$g" boot -n friend network=0 buildport=0 "$hash"
```

For the self-contained two-disk recipe, run `gmake` then
`python3 tests/boot-shared-source.py`. It creates both instances, publishes a
new child revision, cuts and retries a transfer, and checks the recipient's
build traffic, child output, readiness, authored history and all three slots.
Allow about ten minutes. The fixture deliberately paces a healthy transfer
and keeps a ready root alive past the runner's 120-second test deadline.
To exercise the packaged CLI too, run `host/macos/package.sh` and pass
`--package _build/release/Garden.app` to the same fixture.

### Programs with blob constants

`lang blob` prints the Blob ID of a file's bytes on the host.
`garden blob put` stores the bytes in the running instance as a public
blob and prints the same id. `garden blob read` writes a blob's bytes to
standard output. Write the id into a constant such as
`const GRADIENT str = blob "<id>"`. [Blob constants](lang.md#blobs)

```sh
_build/lang blob shaders/day.wgsl
_build/garden blob put shaders/day.wgsl
_build/garden blob read <id> > day.wgsl
_build/lang assets <directory> <program>
```

The slot listing shows each slot's number and Blob ID. A source mirror
holds G files alone, so import and export carry the constant and never the
blob's bytes. On a development boot, include `fs=<cell>` to start a
program with a blob the filesystem holds, and `source=<cell>` as well for
`garden blob put` and `read`. A blob of the system image's catalog needs
neither.
[Storing, launch and sharing](file_system.md#blob-constants-in-g)

Run `python3 tests/resource-start.py` on a Mac with a visible
display for the launch acceptance test. Leave each gradient window visible
until it exits. The test puts the gradient shader, and its `gradient.main`
passes the blob constant to `tests.gpu_gradient.render`. The test compares the guest’s ref-qualified and explicit builds with an
independent checkout build of the same executable. It renders that executable and one built after a put of a
revised shader. Each render measures 1,200 frames and exits zero. The test
also checks tampered manifests and a program whose blob the instance lacks,
which starts after a put with no rebuild. It starts a program that reads
60 blobs of 512 KiB where the store keeps them, one of 16 blobs of
16 MiB that spawns 8 cells, alive at once, each reading one, and one that
reads all 16. It restarts the filesystem, starts a named child on a cold
test boot and verifies a filesystem client on a separate stored-root boot.
It also starts a program with no source cell and checks refusals before a
global initializer without a filesystem and on a bare run.

Run `python3 tests/resource-launch.py` to exercise launches
from the guest compiler, binary cache and program catalog with
the full Noto font, an empty blob and a 3-byte blob.

### Verified public range reads

Build the image and the [Go AP test peer](../ap/guest.md#run-two-gardens).
Set `GARDEN_AP_FIXTURE` to the absolute path of that peer. Supply an IPv4
address on the Mac reachable by the Garden VMs.

```sh
gmake
python3 tests/blob-transfer.py --ranges --host "$(ipconfig getifaddr en0)"
```

For the dual-account proof and ML-DSA TLS run, add `--dual --pq-server` and
use the [PQ fixture setup](../ap/guest.md#run-two-gardens). The test builds
its HTTP/3 origin with Go 1.27.4 in that mode.

The publisher uploads four full 2 MiB chunks and a 97-byte tail. A
signed-out Garden on a fresh disk reads both ends, crosses the first
boundary and repeats the reads with its provider disconnected after reboot.
The host checks the guest's returned byte digests and the origin's exact GET
paths and response-body byte counts. It also scans the stopped reader disk
for each chunk’s distinct 64-byte marker. The same fixture checks corrupt and
misplaced chunks, descriptor and manifest substitution, and v1 range and
whole-fetch behavior. It waits for the guest to reject a truncated transfer
before rebooting and retrying. A separate publisher switches accounts after
its first retained chunk and checks that the export stops there.

On the 8,388,705-byte fixture with garden-ap `17c89c1`, the origin
reported these response bodies. Chunk numbers start at zero.

| Reads | Payload chunks fetched | Payload bytes | Metadata bytes |
|---|---|---:|---:|
| Cold start and end | 0, 4 | 2,097,249 | 224 |
| Across the first boundary | 1 | 2,097,152 | 0 |
| Overlap | None | 0 | 0 |
| Reboot with provider disconnected | None | 0 | 0 |

The cold metadata comprised a 64-byte descriptor and a 160-byte manifest.
After the overlap, the stopped disk contained markers for 0, 1 and 4.
The offline read in chunk 2 returned `Unavailable`.

### First-touch public blob paging

Use the same AP test peer and guest-reachable host address as for verified
public range reads. From the Garden checkout run

```sh
gmake
python3 tests/blob-paging.py --host "$(ipconfig getifaddr en0)"
```

The fixture boots four headless Gardens in turn on one disposable store.
It builds ordinary G readers containing three independently generated range
IDs. The origin holds the first manifest while the guest prints its length.
It later holds chunk 2 while two readers park, a cached reader finishes, an unrelated ping completes
1,000 round trips, and the stopped waiter's slot starts a different reader.
Only then does the fixture release the chunk. It checks byte values, GET
keys and body lengths, records cold and reboot-cached load costs, and checks
the guest fault records for an offline miss, a corrupt shared response and a
damaged disk block. A paused waiter checks expiry when a late grant is queued.
Two same-binary siblings submit different misses with one transfer held. One
queues and one faults `Full`. Their parent reads its cached chunk before
the origin releases the held response.
With source and eight pagers active, two mixed v1/v2 readers each take the
last lease and read both assets. Their IDs sort in opposite orders.
The offline boot then keeps nine readers alive beside source, refuses a
tenth, and admits a replacement after one exits. On the next boot the
origin holds a cold descriptor through init's launch timeout. A cached
reader starts, reads and exits while the descriptor is still held. Releasing
it lets a retry use the verified descriptor with no new GET. The corrupt
response stays open while four readers wait, a fifth faults `Full` and
an unrelated ping finishes. The four admitted readers then report `Damaged`.

### One large input in two Gardens

Use the same AP test peer and host address. After `gmake`, from the
Garden checkout run

```sh
python3 tests/shared-storage.py --host "$(ipconfig getifaddr en0)"
python3 tests/shared-storage.py --host "$(ipconfig getifaddr en0)" --size 32 --faults
```

The first command has two guests hash every byte of a generated 256 MiB
input in three arrangements. Each guest fetches it into its own store,
each fetches it through a host cache of verified objects, or each boots
an APFS clone of a store that holds just the input. It prints the disk
bytes held by all layers, counting an extent that several files name once,
with each guest's writes, reads, CPU time and memory and the bytes taken
from the origin. Both guests then restart with no network and read again,
started one after the other. Last, one store and the shared layer are
deleted and the other guest reads again. `--payload FILE` reads an existing public file in place
of the generated one, and `--only` picks the arrangements, which run one
after another and delete their stores as they end.

The second command checks two guests that miss the same object together,
an object missing at the origin, wrong bytes from the cache, a damaged
cache file, a cache emptied during a read, a damaged block in one clone, a
put in one clone and clones that read after the backing is deleted.
[Results](measurements/shared-storage.md)

### Run an atlas by source hash

Use the same AP fixture and host address to run the two-Garden proof.

```sh
OPENSSL="$(brew --prefix openssl@3)/bin/openssl" \
    python3 tools/sharing/test-atlas.py --host "$(ipconfig getifaddr en0)"
```

The fixture exercises the [author and recipient commands](sharing.md#publish-and-run-a-range-backed-app),
compares HTTP/3 arrivals and byte counts with the descriptor, manifest and
chunk IDs, reboots offline and interrupts Add before its final pin.

### Installed ranges with an offline origin

Supply unmodified copies of the declared fonts. The fixture checks them
against the image's range descriptors before building a disposable
filesystem with their public objects as its origin. The consumer, its
asset table and the verified filesystem chunk cache use the production code.

```sh
python3 tests/installed-blobs/build.py --reader _build/installed-blobs \
    /path/to/NotoSansCJKjp-VF.ttf _build/noto/Noto-COLRv1.ttf
./run.sh incognito=1 _build/installed-blobs/reader.bin > _build/installed-blobs/offline.log 2>&1
./run.sh incognito=1 fs=0 fsclient=1 \
    _build/installed-blobs/fs.g.bin _build/installed-blobs/reader.bin > _build/installed-blobs/cold.log 2>&1
python3 tests/installed-blobs/check.py _build/installed-blobs/offline.log _build/installed-blobs/cold.log
./run.sh incognito=1 gpu=0 fs=2 fsclient=3 _build/apps/gpu.g.bin \
    _build/installed-blobs/fallback.bin _build/apps/fs.g.bin _build/installed-blobs/done.bin
```

The first boot prints `installed no filesystem fallback`. In the second,
two children read the first
chunk of each face concurrently, then a third reads from the verified
cache. The `installed origin` lines identify the requested descriptors,
manifests and chunks. `installed shared cold ns` gives the two competing
read times followed by the warm read. The last boot gives the cell a
filesystem with an empty cache and no origin. Japanese and emoji shape to
Inter’s missing glyph, and independently received stock runs draw that
glyph at both supplied positions. For a Gallery boot, give this
filesystem the `fs=` role and keep the Gallery's ordinary scene channel.
To compare the Gallery's mixed line with HarfBuzz and hash its Japanese
composition before and after commit, run:

```sh
python3 tests/ui-gallery.py --font-ranges _build/installed-blobs/fs.g.bin --out _build/font-gallery
python3 tests/text_shape.py --fallback _build/font-gallery/font-shape.log _build/noto/Noto-COLRv1.ttf /path/to/NotoSansCJKjp-VF.ttf
```

### Install a program with blob constants offline

Build the native image and set `GARDEN_AP_FIXTURE` to the Go test peer.
Supply a local IPv4 address reachable from both Garden guests.
[Build the AP test peer](../ap/guest.md#run-two-gardens)

```sh
gmake
OPENSSL="$(brew --prefix openssl@3)/bin/openssl" \
    python3 tools/sharing/test-resource-offline.py --host "$(ipconfig getifaddr en0)" --offscreen
```

The two guests sign in to separate disposable accounts. Sharing and uploads use one AP connection per guest. The owner puts
a shader with unique contents and imports a program that names it. The
other guest receives only the program hash and joins its relay room. The
test checks that Add received zero objects and bytes, the HTTP/3 origin is
empty, and the relay capture and the recipient's stopped disk omit the
shader marker and Blob ID.

The owner runs `garden src publish HASH --export-public`. The recipient
installs the program and verifies the shader bytes from the HTTP/3 origin.
A second program uses the same shader, an empty blob and a 1,048,536-byte
blob. For an interrupted download, the test origin advertises the full length,
sends 16 KiB and closes the response. The test checks missing and corrupt
bodies too, then retries the installation after a reboot.

With the owner, relay and origin stopped, the recipient builds and runs
from its own disk. It drops a shared program pin and collects cached objects
while another program still holds the shader. A running cell waits for
input while the test drops the remaining pins and collects again. On input
the cell reads and hashes both the shader and the large blob.

For the GPU check, omit `--offscreen` on a Mac with a visible display.
The guest renders 1,200 frames from the installed shader. To save a picture,
pass `--capture _build/offline-gradient.png` and allow Screen Recording.

### Build Weather station

After `gmake`, run `python3 -B tools/sharing/test-weather.py`. It boots
offscreen instances, edits the G text and SVG independently, replays an
earlier pin, collects the derived objects and reconstructs the selection
after restart and in a fresh store. Separate recipients check the exact
function, namespace and constant packs and all Blob provider reads. They build
offline with the ordinary filesystem after the author and fixture are gone.

For a small [directory selection](source.md#a-directory-selection) on a
running development instance with Source, the filesystem and compiler,
set `dir` to a directory with `bindings` containing `G1` and a newline
and a small `display/icon.svg` file. Save the following as `display.g`.

```g
const ICON str = blob "./display/icon.svg"
fn main = exit ICON.len
```

```sh
_build/garden src derive display.main "$dir" display.g display/icon.svg
_build/garden run -w 15 "$hash"
```

Set `hash` to the first output line. After an edit, repeat the first
command to get a new pin. Both hashes work until dropped. Use `display`
as the selection to include all its members and comments.

Keep a sibling `palette.g` private by leaving it out of that selection.
The test checks a captured copy with `_build/lang check` and verifies
that even a broken edit leaves Weather's revision unchanged. For a
separate, explicit selection, save the [palette example](home.md#trying-g-constants-in-home)
and run `_build/garden src derive palette.HIGHLIGHT "$dir" palette.g`.
Inspect with `_build/garden src list --pin "$hash" palette` using the new
hash. Only `src publish` offers it to a peer.

### Share a program between two Gardens

The Home acceptance uses two named development profiles, an isolated AP and
the guest compiler. Set `GARDEN_AP_FIXTURE` as described in the
[AP client test recipe](../ap/guest.md#run-two-gardens). By default the tests boot offscreen. A Garden cell
publishes eager text to the session clipboard. A second cell reads back the
author’s full base58 hash before the friend pastes it into Home. Run and Add
each start on a fresh recipient. A second Add checks pin reuse after installation.

```sh
python3 tools/sharing/test-home-share.py --host "$(ipconfig getifaddr en0)"
python3 tools/sharing/test-home-signin.py --host "$(ipconfig getifaddr en0)"
```

On an unlocked Mac, add `--native-clipboard` to either command to use a
unique named AppKit pasteboard and the test Garden window’s native Paste
responder. The real account profile and general pasteboard stay private.
The sign-in test exercises direct Home in development and staged roots.
The sharing test exercises Home with the separate compositor. Both use the
same Home fields, source service and account channel.

Run the full Pong acceptance from a built checkout on an Apple silicon Mac.

```sh
python3 tools/sharing/test-pong.py
```

The recipe creates two fresh named stores, authors both fixture versions,
and gives the recipient just their source hashes. It cuts the byte link in
the second pack, reconnects, and checks reuse on the edit. It halts the
author and reboots the recipient with its own store and no peer port before
building and starting both programs. It also checks the old authored commit,
the recipient's existing main, and collection after pin removal. The
printed store paths can be inspected after both VMs halt.

Run `python3 tools/sharing/test-pack-room.py` to fetch two large programs
in opposite directions. The relay stops reading both peer ports for one
second after WANT, then checks that both programs install by hash.

For the [desktop closure measurement](measurements/desktop-source-sharing.md),
build the [offline origin](#installed-ranges-with-an-offline-origin) above,
then run `python3 tools/sharing/test-desktop.py`. The origin also holds the
catalog blobs and acknowledges publication of their verified descriptors.
The test interrupts Gallery, reboots both peers, finishes the transfer,
then fetches Home, Gallery and a G root referencing nine programs.
With the ordinary filesystem, no origin and no peer, it installs and builds
all three by hash and checks collection after each drop. The G root
exercises source capacity only. The [G4 test](#boot-a-shared-g-system)
exercises the boot slots.

For an existing program, use different instance names and start both Gardens
with the following roles. Run the link in another terminal.

```sh
g=_build/garden
for n in author friend; do
  "$g" boot -n "$n" offscreen=1 service=0 gateway=0 source=1 peer=1 \
    _build/apps/gateway.g.bin _build/apps/source.bin
done
"$g" link -w 60 author friend
```

In the first terminal, get the source hash from the author's graph. The
recipient can start with the first field of that response alone.

```sh
g=_build/garden
root=$("$g" src -n author hash main app.pong.main | awk '{print $1}')
"$g" src -n author publish "$root"
"$g" src -n friend add "$root"
"$g" src -n friend status "$root"
```

`add` checks local storage first. Up to 16 distinct roots can be pinned.
When all slots are occupied, `drop` a pin before adding another root.
A remote fetch returns `fetching`; poll
`status` until `installed`. After a disconnect, reconnect and repeat `add`.
The counts are complete objects and encoded object bytes for the most
recent attempt on that root. Time runs from GET to the last durable pack
or installation. The counters start fresh on reboot.
If a fetch cannot commit to disk, `status` reports `failed` with the
counts through the last durable frame. Earlier pins remain available.
After making room, repeat `add` to reuse the objects already committed.

```sh
"$g" halt -n author
"$g" halt -n friend
"$g" boot -n friend offscreen=1 service=0 gateway=0 source=1 \
  _build/apps/gateway.g.bin _build/apps/source.bin
"$g" run -n friend -w 3 "$root"
"$g" src -n friend drop "$root"
"$g" src -n friend collect
"$g" halt -n friend
```

`build <source-hash>` exports the verified closure and its guest-built
`program.g.bin` into a private directory for that hash. `run <source-hash>`
prepares the closure on demand if needed and starts the verified entry
as `source-<hash>`. Source and executable bytes stay in the instance.
The [wire contract](source-pack.md) includes both Pong exchanges. The
[measurements](measurements/pong-source-link.md) give the encoded object
bytes, wire bytes, and transfer times.

## Tests by subsystem

A C test `tests/<name>.c` runs as `_build/tests/<name>.bin`. A G test
`src/tests/<name>.g` runs as `_build/tests/<name>.g.bin`. Read the header of
the test you choose for its setup, companion cells and expected output. To
find a recipe by flag, for example, run `rg -n 'refuse=|cells=250' tests`.
The milestone's acceptance criteria decide which tests a change needs.

`tests.presentation.main` reads a pixel from each presentation mode on
the same window, then switches back. Run it without `display=` to check
the reply for a client with no surface. [Run recipe](../src/tests/presentation.g)

| Concern | Tests and setups |
|---|---|
| Native G compiler | [Run the paired program and linker suites](#native-g-compiler). [Plan](native_compiler_plan.md) · [Build and execution measurements](measurements/current/native-builds.md) |
| ABI, scheduling, faults | `hello`, `fault`, `wait`, `memory`, `readonly`, `codewrite`. Run `./run.sh incognito=1 _build/tests/runtime.bin` to check the shared exports. Only the child that writes the RX page should fault. The parent checks the bytes again and exits 0. Run `ping` with `pong` for a shared object and round trips. [Hand-off with and without the Display](../tests/handoff.c) · [Pause](../tests/pause.c) · [A WAIT with a deadline](../tests/waituntil.c) |
| Bedrock capability invariants (A1) | Run `gmake _build/captest.ok` to build and test, or `_build/captest` to replay the four seeds. Each prints a 64-bit answer hash. `gmake test-host` runs this under ASan and UBSan. [Byte stream and invariants](../bedrock/test/cap_test.c) |
| Bedrock's ring, mailbox delivery, grants, RAM growth and reuse, flush waits and hand-offs (A2–A4) | Run `gmake _build/ringtest.ok` to build and test, or `_build/ringtest` to replay the 32 streams. It prints one hash of their answers, and `gmake test-host` runs it under ASan and UBSan. `gmake fuzz` runs the same harness under libFuzzer for five minutes, or `FUZZ_SECONDS=<n>`, with its corpus in `_build/fuzz/ring`. It writes a failing input as `_build/fuzz/crash-<hash>`: replay it, with what Bedrock printed, by `_build/ringtest _build/fuzz/crash-<hash>`. `gmake test-host` runs both Bedrock tests with the libraries'. [Byte streams, mailbox model and checks](../bedrock/test/ring_test.c) |
| The store at a failed operation or a power loss | `gmake _build/simstore.ok` runs the storage scenarios of `tests/sim/`, their replays and a failure on purpose. `python3 tools/sim.py run tests/sim/storage_faults.sim` runs one. [Deterministic simulation](sim.md) |
| Replicas of a project: concurrent publications, late saves, closes, power loss and full disks in any order | `gmake _build/replicas.ok` runs the kept scenarios of `tests/sim/replicas/` in each order and with a stop at each write, then 1,250 seeds. `gmake _build/replicas-small.ok` does so with little room in a project. `_build/replicas explore 5000 20000` looks further and writes what fails, made small, to `_build/sim/`. macOS only. [Checks and scenarios](sim.md#replicas) |
| Timers, scheduling, random bytes and a congested link on virtual time | `python3 tests/sim.py garden` after `gmake full` boots the `world garden` scenarios of `tests/sim/`, repeats and replays them, and checks what `sim=` refuses. `python3 tools/sim.py run tests/sim/clock.sim` runs one. [What repeats and what does not](sim.md#what-is-the-same-in-each-run-and-what-is-not) |
| Home's motions at an exact time, with real input | `python3 tests/sim.py home` after a build maximizes, opens Skyview, enters the full screen and reverses in flight, and compares scene trees and pictures between runs. `python3 tools/sim.py run tests/sim/home_motion.sim` runs it once and leaves `_build/sim/maximize.tree`, `.png` and the others. [A motion at an exact time](sim.md#a-motion-at-an-exact-time) |
| Channel backpressure on a port | `python3 tests/port-room.py` stalls the peer port, then drains the gateway writer and checks every record. It crosses a 4 MiB burst with a full peer reply in 128-byte pieces. The ring test covers partial drains, competing writers and closure. |
| Bedrock clone rights (A5–A6) | [Run the optional Lean comparison and proofs](#bedrock-conformance-and-proofs) with `gmake conform` and `gmake prove`. |
| Standalone display clipboard grant | `./run.sh incognito=1 compositor=0 clipboard=1 _build/tests/displayclip.bin _build/apps/clipboard.g.bin` checks the display’s boot endpoint, its private grant inbox and both clipboard session directions. |
| Capabilities and cell lifetime | `channel`, `spawn`, `churn`, `captable`, `incarnation`. [Rights, loans and return after slot reuse](../tests/loan.c) · [Refused starts and retries](../tests/refuse.c) · [Cell counts and exits owed to init](../tests/cells.c) |
| QUIC streams (M13) | `gmake quic-echo` after a Garden build. [Caller example](../tests/quic/caller.c) · [Independent echo server](../tests/quic/peer/server.go) |
| RAM, stacks and sharing | `ramtouch`, `stack`, `guard`, `membench`, `boundary`. Use `hog` with `neighbour`. [Promise accounting](../tests/promise.c) · [Stack growth after a refusal](../tests/swell.c) · [Large objects](../tests/large.c) |
| Store ownership and crash recovery | `space`, `owner`, `header`, `share`, `counter`, `uncommitted`, `notes`, `board`, `bench`. Boot `owner` three times on one disk to check birth, retirement and recovery. Boot `reclaim` three times alongside `stall` for the page and GiB reclamation timings. Check the stopped disk with `gmake _build/storeverify` and `_build/storeverify disk.img`. Boot `race` twice on the same test store to verify committed revisions. For deliberate damage, [look up the physical pages](revisions.md#6-programs) with `_build/storeverify disk.img --places` and use [corrupt.sh](../tools/corrupt.sh) between boots on a disposable copy. |
| Local immutable blobs | After `gmake full` and `gmake _build/storeverify`, run `python3 tests/blobs.py`. Four boots share a disposable 256 MiB disk. The harness cuts VM power before and after seal, verifies the disk after each boot, checks canonical fixtures independently, and exercises corruption, truncation, offset overflow and storage exhaustion. An additional boot reads a physically damaged copy. A fresh 1 GiB disk exercises a repeated 256 MiB seal, the former flat-record limit, and 70 distinct empty blobs. The harness then stores a valid KV-tree backup in a private record, reboots with the replicator, checks that the replicator detects an ordinary raw child becoming a tree, and links two journals. Both converge while the private backup stays outside discovery. |
| Global blob retention | Run the [local provider and two-store guest acceptance](../ap/guest.md#retained-blob-acceptance) for authenticated PUT, interruption and signed-out verified GET after publisher shutdown and provider restart. |
| Retained public blob eviction | [Drop, re-fetch and reclaim under disk pressure](#local-blob-cache-eviction). |
| Persistent G object fields | After `gmake full` and `gmake _build/storeverify`, run `python3 tests/objfields.py`. Eight boots share a disposable disk. Two power cuts bracket replacement. The test compares live child ids, checks field values across a schema upgrade, and verifies refusal of a duplicate writable open and a partial move commit. Two more boots exercise 34 growing children in a variable-size document. |
| Persistent G slices | After `gmake full`, run `python3 tests/sliceroots.py`. Successive boots on one disposable disk exercise long names, integer slices, schema changes, the entry limit, malformed offsets and the dead-byte count. The test also boots two named Gardens, links them and reads the replicated replacement on the recipient. |
| Offline file namespace (M13) | After `gmake full`, run `./run.sh _build/tests/fs_resolver.g.bin`. Look for `fs_resolver: passed` and a normal cell exit. The [G fixtures](../src/tests/fs_resolver.g) author grouped edits on isolated snapshots and deliver them in different orders. |
| Pages, snapshots and eviction | `pages`, `revflood`, `revision` with `revreader`, `pressure`, `evict`, `objbench`, `stall`. Run `poolroom` with 2,048 MiB for block 0, pins and edits beside a full pool. It tested that only if the report at halt says there was no room for a unit of the block pool. Boot it eight times, since one boot can find room for block 0 by chance. Run `dirty` for 320 small and 600 huge edits in one cell, or `hoard` with `tidy` for sibling commits and abandonment. Run [two copies of spacedirt](../tests/spacedirt.c) on a fresh store. One writer checks the 1,024/1,025 boundary and every tag. Its peer times doorbells during pressure and checks its snapshot through REVISION. Use 2,048 MiB for spill and 8,192 MiB for resident writes. |
| KV compaction and disk space | After `gmake full` and `gmake _build/storeverify`, run `python3 tests/kvreclaim.py`. It checks a refused discard, interrupted compaction, repeat compaction, refill and reopen on disposable disks. On 256 MiB it also retries a refused write prepare and measures reuse below 2,400 free pages. Two [recordroom](../tests/recordroom.c) boots exercise an extent retry after freeing reservations, a final refusal, release of metadata grants after refused vault and archive edits and archive and replica reads with write capacity exhausted. A 256 MiB owner test retries a refused APPLY. The direct Space and 200-dirty-block tests cover snapshot preservation, replicator refusal and table-only durability. Pass `--legacy-guest PATH` for an additional disk populated by a pre-reclamation build of the 48-key `kvreclaim.bin` workload through its first durable compaction. |
| A disk started again after a kill | `python3 tests/disk-restart.py` kills a VM, keeps the framework's helper process from ending until the next `vzrun` waits for the disk, and checks that this one starts. A second VM on the disk of one that runs is refused by name. A VM that runs has removed its private copy of the boot files. |
| A binary of more than 1 MiB | `python3 tests/binary-cache.py` runs a named disposable instance. It pushes a binary of 3 MiB in pieces, starts it, has it check each of its bytes, sends pieces a push refuses, kills the VM and starts the binary from the verified store, boots a root whose gateway is 2 MiB, collects the binary with its Space, then fills the device with binaries, checks that refused activation and pin updates keep the previous slots and pin, and collects the binaries past a batch of 16 stale entries. [Fixtures](../tests/fixtures/binary-cache-big.c) |
| Source and binary cache under disk pressure | `python3 tests/store-services.py` runs a named disposable 256 MiB instance. It fills one disk before the first cache listing and checks that init survives the refusal. On a second disk it unpins two names of the same binary after all write capacity is consumed and verifies collection after the last unpin. On a fresh disk it forces two write preparations to fail, reads the previous graph, unpins an absent name and tries to stage a missing boot binary. It checks another writer can prepare a block before any extra space is freed, collects 45 of 48 cached binaries, retries the edit in the same source cell and checks the pins and source after reboot. |
| Key-value trees and sync | `kv`, `kvbench`, `kvt`, `kvtbench`. Run two copies of `kvsync` or `kvsyncbench` with `incognito=1 fork=1`. For two instances use `peer=` and `garden link`. Use `replicator=` with `journal` or `kvrbench` for [replication](kvr.md). |
| Selected-store AP transport (M13) | Run the [guest vectors and three-Garden fixture](../ap/guest.md#one-selected-store) for admission, endpoint retirement and maximum frame size. |
| Account store sync (M13) | [Package and run the two-disk check](kvr.md#booting-the-packaged-pair) to exercise production AP and KVR, a one-peer reconnect, and an offline comparison of both reopened roots and rows. |
| Native QUIC vectors (M13) | After a Garden build, run `gmake quic-vectors`. The [vector cells](../tests/quic/vectors) run in two boots and cover SHA-3, ML-KEM-768, RFC 10024 hybrid handshakes, RFC 9001 Initial packets, RFC 8448 secrets, certificate paths, an independent Go TLS transcript, RFC 9002 recovery on a simulated clock, reordered and unidirectional streams, DNS A queries, HTTP/3 settings and headers, provider-bound read origins, and HTTP response status. The target checks every cell’s exit and saves each boot’s console to its own `_build/quic-vectors-*` file. Use `ls -t _build/quic-vectors-*` to find the latest pair. After a change to the ClientHello, regenerate the Go transcripts with `go -C tests/quic/peer run ./transcripts ../vectors write`. [Transcript tool](../tests/quic/peer/transcripts/main.go) |
| Time and wake | `./run.sh pause=5 _build/tests/time.bin` pauses the VM for five seconds. The console shows the host clock step. [Wall clock](time.md) |
| Compositor, input and GPU | `rects`, `slide`, `board`, `scenebench`, `badring`, `framebuffer`, `typer`, `list`, `inputbench`. Use the scripts in `tests/*.input`. `./run.sh incognito=1 compositor=0 gpu=2 input=tests/late_input.input _build/apps/compositor.g.bin _build/tests/late_input.g.bin _build/apps/gpu.g.bin` has a client that takes no message for a second check that it then hears its keys, its frame and its surface's end in order. `./run.sh incognito=1 _build/tests/scene_late.g.bin` holds the bound, the kept places and the merging of [what waits for such a client](m5.md#a-client-that-falls-behind). [Linear P3 pixel and capture checks](../tests/edr.py) · [Concurrent, stalled and disconnected screenshot clients](../tests/shot.py) with the EDR scene running (`python3 -B tests/shot.py _build/edr.sock`) · [Embedded clients](../src/tests/embed.g) · [Raw GPU ring](../tests/gpu_ring.c) · [Three GPU clients](../tests/gpu_client.c) · [A GPU stream at a client's word](../tests/gpumint.c) · [A compositor's client asks for its GPU stream](../src/tests/gpu_ask.g) · [A client that does not take the answer to its ask](../tests/gpudeaf.c) · [A canvas shows a texture its client draws](../src/tests/gpu_share.g) · [A texture shows the texels another stream drew](../src/tests/gpu_show.g) · [WebGPU compute and readback](../src/tests/wgpu_test.g) |
| Data stacks | `live_chain` (65 functions, one stack), `live_parked` (65 waiting workers), `live_lifetimes` (every way a lifetime ends, 100 times), `held_stacks` (values held across waits), `result_stacks` (values that functions return), `await_results` (ways to take, replace and drop an awaited result, 100 turns each), `await_numbers` (an awaited number or enum tag of each size), `keep_slices` (slices borrowed from a record that is replaced) and `live_tails` (what Bedrock takes back). `tests/compiler/entry.py` runs `one_stack.g`, native G's helpers with one free stack, and `source_stacks.g`, results the checked exporter cannot describe. `live_full` runs out and has its expected fault in its header. |
| G data and channels | `tree`, `grow`, `names`, `record_append`, `fetch`, `actors`, `room`, `ping_pong`, `co_grow`, `slot_reuse` (tasks and channels that come and go around ones that stay), `ride_share`, `ride_two`, `timer`. Run `ask` with `answer`. `panic`, `closed`, `stacks_out`, `start_fail` and `timer` have expected faults in their headers. |
| [Linked Channels](concurrency.md#the-link-on-one-instance) | `./run.sh incognito=1 _build/tests/link.g.bin` runs two link cells on a seeded byte path. Look for the replay checksum, pause and close checks, lease expiry after one-way and two-way cuts, 1,000 round trips and `link: ok`. |
| Direct Channels on two Macs | [Run the isolated cable test](measurements/direct-link.md#reproduce) with fresh guests and no AP. The fixture measures reachability before pairing. |
| Pooled mailbox storage | `./run.sh incognito=1 _build/tests/io_pool.bin` fills two depth-eight Channels before reading either, then times 16-byte and 4,000-byte messages with one active queue and all 256 buffers plus 128 pending slots occupied. Finally fills every position at depth 16. [Method](measurements/pooled-io.md) |
| Prefetched mailbox bytes | Run `./run.sh _build/tests/mail_prefetch.g.bin`. A full 16-message reservation and a queued 4 KiB reply carrying Memory coexist in either acquisition order. The final reader releases its window even if a writer survives. [Test](../src/tests/mail_prefetch.g) |
| Mailbox grants and select readiness | Run `./run.sh incognito=1 _build/tests/mail_grants.g.bin _build/tests/mail_grants.bin`. A Memory grant wakes another coroutine before the polled value. Six raw Mailboxes arrive with queued messages that are read, dropped or forwarded. A reader inside a waiting message receives both queued values in order. A SEND-only grant used as a reader stays closed across forwarding. A duplex grant used only as a writer releases its early reverse attachment. Dropping another unopened Mailbox closes the nested attachment. One prefetch takes 16 queued 4,000-byte messages in order. The peer fills the queue again before the next receive, and the original handle reads the second batch. Empty byte and packet polls and refused prefetches through duplicate handles preserve the parked reader's byte 73. A separate reader can still prefetch 16 and receive byte 74. After a reader drops, an unopened duplicate receives byte 75 and its Memory. Sixteen parked clones and a duplicate then receive 17 distinct bytes. [G recipient](../src/tests/mail_grants.g) · [C peer](../tests/mail_grants.c) |
| Batched mailbox sends | Run `./run.sh _build/tests/mail_batch.g.bin`. The peer checks ordering. The sender checks each buffered, pending, full and closed result. [Test](../src/tests/mail_batch.g) |
| Ordinary Channel cancellation | Run `./run.sh incognito=1 _build/tests/channel_private.g.bin` and `./run.sh incognito=1 _build/tests/channel_cancel.g.bin`. The [private root](../src/tests/channel_private.g) exercises direct withdrawal, acceptance and a self-referential message. The [cross-cell test](../src/tests/channel_cancel.g) polls immediately after drop, races buffer admission against withdrawal, checks shared readers and transferred handles and polls a waiting sender from another cell. Look for `channel_private: ok`, `channel_cancel: ok` and exit 0 in each run. |
| Prefilled Channel at program spawn | Run `./run.sh incognito=1 _build/tests/channel_boot.g.bin`. The [launcher](../src/tests/channel_boot.g) fills both boot slots before spawning the [reader](../src/tests/channel_home.g). They check FIFO order, both pairs of transferred endpoints and writer closure. A second worker reads through a clone and drops the last reader. The launcher checks that a send fails before giving the worker its exit code on a separate Channel. Expect child exits 0 and 23, `channel_boot: ok` and launcher exit 0. |
| Transfer-only Channel writer | Run `./run.sh incognito=1 _build/tests/channel_promotion.g.bin _build/tests/channel_promotion.bin`. The accepted message keeps a transfer-only writer when a parked send also offers it through a nested queue. The C peer receives 42. Both cells exit 0. [G test](../src/tests/channel_promotion.g) · [C peer](../tests/channel_promotion.c) |
| Coroutine stack reuse and quota | `co_cache` measures repeated workers, `co_share` checks a sibling's quota, and `co_tail` parks a small worker between two large invocations. |
| Starter-supplied spaces | `python3 tests/start/check.py` after `gmake full` and `gmake _build/storeverify`. Runs a private test init, checks grant moves and retries, and boots both ways with an abandoned label behind a recovery backlog. A [named child](../tests/start/admission.c) leaves its table's WRITE grant queued. After completion, replacement must fail until the message is discarded. A [display owner](../tests/start/quitter.c) that ends before [init's first grant](../tests/start/refused.c) is started again with the same grants. The run goes on when a vault, llm cell, QUIC provider or AP client ends as early, with [stand-ins](../tests/start/standin.c) for the other roles. Pass `--help` for the historical-disk checks. |
| The vault | Run `python3 tools/sharing/test-vault-clients.py` for ordinary grants, reboot, quota and retirement. Boot `vault` twice on one store for its operations, limits, tag checks and port records. `vault_bench` times a signature through it. Run `python3 tools/sharing/test-vault.py --host "$(ipconfig getifaddr en0)"` with the [AP test peer](../ap/guest.md#run-two-gardens) for a refused replacement, power cuts around the confirming write, a vault cell that ends and a scan of the disk image. [Checks and what each covers](vault.md#tests) |
| Conversations with a model | `./run.sh incognito=1 _build/tests/llm_talk.g.bin` runs `sys.llm`'s conversations and queue in a second cell with a scripted engine, without a GPU or weights. It covers growth, refusals, dropping a conversation at each stage and one that stops reading, which takes 30 s. |
| The llm cell's wiring | Boot `llm_probe` as `llm=` beside Home. It opens the GPU stream and answers each conversation without model weights. [Run recipe](../src/tests/llm_probe.g) |
| The llm cell's device | `./run.sh gpu=0 _build/apps/gpu.g.bin _build/tests/wgpu_limits.g.bin` asks for the adapter's limits and `subgroups`, writes a 1 GiB storage buffer with `writebuffer`, timed, and sums each MiB with `subgroupAdd` over one binding of the whole buffer. Add `wgpu=null` to check the encodings without a GPU, at the 128 MiB the default limits allow. [Run recipe and expected output](../src/tests/wgpu_limits.g) |
| The llm cell's model | Boot `llm_gguf` beside `fs=` on a store that holds the model's blob. It parses the GGUF's header from the blob constant and prints what `tools/qwen4/gguf-dump.py` prints from the file. [Run recipe](#a-models-gguf-in-a-store) |
| The llm cell's tokenizer | Boot `llm_tok` in the same place. It builds `sys.llm.tok` from the blob's vocabulary, makes each text of its corpus tokens with control tokens off and on, puts the pieces back together and renders the corpus's conversations with `sys.llm.chat`; `tools/qwen4/tokcheck.py` prints the same lines from `q4 tok`. [Run recipe](#a-models-gguf-in-a-store) |
| The llm cell's engine | Boot `llm_engine` as `llm=` beside `fs=` and `gpu=` on that store. It loads the model on the GPU and compares its greedy ids on three prompts with q4's. `llm_ask` in Home's place asks `sys.llm` three questions and prints the answers. [Run recipe](#a-models-gguf-in-a-store) |
| G persistent roots | `counter`, `settings`, `uncommitted`, `sized`, `grow_lost`, `root_grow`, `root_limit`, `spawn_count`, `snap_roots`. The C test `spawnbinding` exercises the snapshot Space and Bedrock refusals. Run `user_old`, `user`, then `user_bad` under **one binary path** to exercise compatible reads then refusal. For growing objects, run `chain` twice, then `chain_wide` under its path. [Schema change recipe](../src/tests/user.g) |
| G Cell completion | `./run.sh incognito=1 _build/tests/cell_wait.g.bin` exercises a [late wait, transfers, competing cases, cancellation and drop](../src/tests/cell_wait.g). Expect a stranded child to exit 2, one deliberate child fault, `cell_wait: ok` and cell 0 exiting 0. Run `start_fail.g.bin` for the separate startup diagnostic and `spawn_count.g.bin` for reuse of a named child. |
| The output of a watched program after its slot is reused | After `gmake full`, run `python3 tests/last-output.py`. It boots a disposable instance on `_build/garden.sock`. Several clients at once start short programs with a watch, some with a child, and read every output. Sixteen that read late lose none, and 100 that never read leave no slot in use. The ring test covers which log is given up. |
| External stop | Run `_build/garden boot -n stoptest offscreen=1 incognito=1 service=0 network=0 gateway=0 _build/apps/gateway.g.bin _build/tests/cell_stop.g.bin`. Find the child with `_build/garden cells -n stoptest` (the name ends in `cell_stop.g.bin#2`). Run `_build/garden stop -n stoptest -w 5 2` for slot 2, then `_build/garden halt -n stoptest`. Look for `cell_stop: ok` and cell 1 exiting 0. |
| G independent start | After `gmake full`, run `sh tests/funded/run.sh`. The G first cell retries a refused start with the original grants, checks the new share and replacement by incarnation, and reopens independent and named child tables in an incognito Garden. The same G binary receives the initial grants directly, first without UDP and then with UDP, host ports and a background display. Expect `funded starts passed` and exit 0. A native first cell then checks that all five ports can be cloned with SEND and RECV, and that the clones cannot delegate. |
| Explicit preparation | After `gmake full`, `python3 -B tests/prepare.py` supplies a [fixed G launcher](../src/tests/prepare.g) with two unfamiliar editors. It checks refusal, cancellation, cached and transient builds, collection before delayed worker starts and repeated file grants on disposable boots. |
| Builds kept across a halt | After `gmake`, `python3 -B tests/kept-build.py` boots a desktop whose edited gateway asks for a program nothing has built. The next boot must compile nothing. |
| Retained boot | `python3 -B tests/start/retained.py` after `gmake` exercises two worker choices, collection, offline return and refusal of altered edges on disposable disks. Add `--measure` for [device traffic and verification](measurements/retained-boot.md). |
| Prepared programs | `python3 -B tests/start/programs.py` after `gmake` starts independently funded Music Box roots from borrowed Programs. Its [G receiver](../tests/start/typed.g) transfers optional Programs, opens two files, retries a refused start and cancels a suspended argument. It checks shared private assets, readiness, the actual worker Memory objects and delayed spawn after dropping the Program. It also forwards a Program to a caller with another binding and checks the child's name and funding. Run the [managed lifetime workloads](../tools/lifetime-study/README.md#managed-spawns) for collection, cycles and repeated starts. |
| Owned entry arguments | Run `python3 tests/entry.py` for the same worker in all three placements, ordinary ownership, entry validation and cancellation. Run `sh tests/funded/run.sh` for independent admission and retry. Use `python3 tests/entry-pinned.py "$base" _build/old-pin` with a built pre-change checkout to stage there and boot its pinned system offline here. Repeat with the same directory to check persistent visits. |
| G program spawn | `tools/build-app.sh tests.prog_spawn.main` also builds the two programs it starts. The bare launcher reads their checked requirements and binds both children to this parent. Run `./run.sh incognito=1 _build/tests/prog_spawn.g.bin`. The caller prints the committed 41 and checks refusal of a missing binding, unknown hash and wrong argument type and reversed direction. Run `./run.sh incognito=1 "$(python3 tools/selection.py 0 _build/tests/proggrant.bin --fixture _build/tests/proggrant.bin)" _build/tests/proggrant.bin` for raw endpoint rights and heap ownership. |
| A window in the compositor's cell | `./run.sh incognito=1 compositor=0 gpu=1 input=tests/own_window.input _build/tests/own_window.g.bin _build/apps/gpu.g.bin` takes the Display as a Home that owns it does, sends to the compositor while it leaves what the compositor sends untaken, and counts the input it gets. It prints `own_window: replies ok`, `own_window: input ok` and `own_window: picks ok`. A compositor that waited for its window would leave every coroutine asleep. [Test](../src/tests/own_window.g) |
| G select | Run `./run.sh incognito=1 _build/tests/select_recv.g.bin` for drain, EOF, disabled cases, cancellation and ownership, `select_send.g.bin` for competing sends and backpressure. For Home after service loss, whose fonts init loads, run `./run.sh incognito=1 fs=0 first=2 _build/apps/fs.g.bin _build/tests/home_services.g.bin _build/apps/init.bin`. Each prints its name followed by `ok`. |
| G scheduler with unread messages | Run `./run.sh incognito=1 _build/tests/queued_wait.g.bin`. The [test](../src/tests/queued_wait.g) fills all 16 completion slots, waits for a pending sender’s close, a report carrying a fresh reader, a deadline, a child start and end and two loan returns, then checks the Memory grants in order. Look for `queued_wait: ok` and cell 0 exiting 0. |
| Channel admission | Run `./run.sh incognito=1 _build/tests/channel_admission.g.bin`. The [test](../src/tests/channel_admission.g) checks full-sized slots through wrap, terminal refusals before a competing ready case, present attachments, writer clones, self-reference and confined endpoints. Look for `channel_admission: ok` and exit 0. |
| G Memory loans | Run `./run.sh incognito=1 _build/tests/lend.g.bin`. One child deliberately fails with `clone failed`. Look for `lend: ok` and cell 0 exiting 0. Run `./run.sh incognito=1 _build/tests/lend_bench.g.bin` for the [three-way comparison](measurements/memory-lending.md). |
| G Display and scene Memory loans | Run `./run.sh incognito=1 first=0 frames=3 _build/tests/display_lend.g.bin`. The [supervisor](../src/tests/display_lend.g) owns the initial Display. Expect three presentations, a deliberate fault after the second, `display_lend: ok` and the first cell exiting 0. The frames in `_build/frames/` show one, two and three bars. |
| G typed Memory | Run `./run.sh incognito=1 _build/tests/typed_memory.g.bin` for a live read-only clone and publication between cells. Run `./run.sh incognito=1 _build/tests/map_tile.g.bin` for the [pixel loop comparison](measurements/typed-memory.md). |
| G timings and UI | `map_bench`, `link_bench`, `slice_bench`, `spawn_bench`, `wgpu_bench`. Run `python3 tests/resource-start.py` for the gradient. For a window run `ui_assets` or `ui_demo` as a compositor client. [Kit recipe and expected output](../src/tests/ui_demo.g) |
| The UI library, drawn | `python3 tests/ui-gallery.py` boots `sys.ui_gallery` twice, opens its Motion page, moves it and moves it back, goes through the library's pages (sizes, a drawer that comes in and goes out, a chip that leaves, a list scrolled a hundred rows and back with its scrollbar shown, widened under the pointer and dragged, kept blocks, a button and a row hovered and pressed while the page's count of descriptions stands, a menu opened, ended with Escape, its row's menu opened beside it and a row of that chosen, a menu ended by another page's press, one at the window's edge kept on the display, the Scopes page with a card faded and shown again, its groups' opacities read from the tree, and the Fields page typed into, a line capitalized by its program, copied and pasted back, a secret that says nothing of itself, and a field given the keys and submitted, and the Canvas page, whose chart is one canvas in the tree that shows what its list draws, drawn again for new data and not when it moves, and the Effects page, whose shimmer has the display show a frame a tick, the 90 of a wavelength and no other, the same 90 in both boots, while the gallery's cell takes no turn, until a click ends it and the display rests, and the Images page, whose image the tree has as three boxes of an image and the display as its pixels, and the next image after a click, and the Backdrop page, whose eight boxes the tree has as boxes of a backdrop with their blurs, the pixels under each pane blurred by more nearer one colour and under the one blurred most a grey, its bar of glass faded and shown again, and the wheel turned over the list under the bar, which shows the row that came under it, and the Live page, whose canvas the tree has as one canvas and the display as the picture the gallery's own device drew on a texture the compositor shows, the next picture after a click, and after another the picture of a texture half the size over the same rectangle), steps the display's scale from a half to four, and compares each frame's hash between the boots; `--out DIR` keeps the frames. `./run.sh incognito=1 _build/tests/ui_library.g.bin` reads the kit's own records with no compositor: shares within a minimum and a maximum, the rows a list describes, how often a kept block is described, the puts of a box that comes in, moves and goes out, menus at the scene's four surfaces, and the groups of boxes that fade. `./run.sh incognito=1 _build/tests/ui_fields.g.bin` does the same for the kit's text fields, with keys and the pointer as the messages a compositor sends: which field has the keys, a submit for each Enter, what a program hears of the clipboard's chords, and the fewest puts a caret, a selection and a secret's dots take. `./run.sh incognito=1 _build/tests/blend_modes.g.bin` compares the blend mode numbers in the painter's shader with `std.scene.Blend`, with no window or GPU. `./run.sh incognito=1 _build/tests/paint_kinds.g.bin` does the same for the bits of a quad's kind, with `std.paint`. `./run.sh incognito=1 _build/tests/ui_edit.g.bin` holds the editing itself with no description: each key of `std.ui.edit`'s table, graphemes and words, a text at its array's end, what a paste sheds, the rows of a field of many lines, and the steps that undo. `./run.sh incognito=1 gpu=0 _build/apps/gpu.g.bin _build/tests/scene_scopes.g.bin` draws groups with an opacity and with rounded clips in its own cell and reads the pixels back: group pictures for overlapping draws with opacity, a rounded clip inside two others, and non-normal blends even for one draw, what each of a frame's limits leaves, and that a tile's corners hold whatever a frame is short of. `python3 tests/ui-gallery.py --text-selection --out DIR` compares selection frames from two offscreen boots, reads the copied rows through a separate clipboard client, checks the gallery took no turn and types into the focused field to dismiss the highlight. `./run.sh incognito=1 _build/tests/ui_selection.g.bin` exercises exact packet source, long clusters, interactive ancestors and malformed offsets. `python3 tests/ui-gallery.py --text-pixels --out DIR` saves the Device pixels page at 1×, 1.5× and 2×, at rest and scrolled half a unit. `./run.sh incognito=1 gpu=0 _build/apps/gpu.g.bin _build/tests/scene_pixels.g.bin` compares all pixels of a 60-glyph row in three retained packets and three canvas commands, painted by the compositor and in the program, with one draw at each scale, then checks missing row references and boxes that meet under moving groups. `tests/scene_pixels/precision.g.bin` in the same command checks both axes of a shared edge at a fractional scroll, distant packet origins cancelled by 26.6 placements, and zero-area shadows under an opacity. `tests/scene_pixels/edges.g.bin` checks a distant box edge against a nearby reference, including borders and rounded corners, and checks the shared edge of adjacent groups, embedded cells and canvases at 1.5× on both axes. `tests/scene_pixels/targets.g.bin` compares a 2× frame drawn on a 1× picture with its scene-unit reference, then checks the join of root tiles and local display-list clips on each axis. `tests/scene_pixels/visibility.g.bin` checks that a canvas or outline still paints a partly visible pixel on either axis when its fractional inspector rectangle is empty, including an outline in an opacity group. `./run.sh incognito=1 gpu=0 _build/apps/gpu.g.bin _build/tests/scene_fx.g.bin` draws the effect paint's shimmer in its own cell and reads the pixels back: what is refused, a box and a run of glyphs as their colour's times the wave at four ticks, under an opacity, at two pixels a unit and between draws of the painter's own pipeline, and that a shimmer keeps a display ticking only while it shows and changes. `./run.sh incognito=1 gpu=0 _build/apps/gpu.g.bin _build/tests/scene_backdrop.g.bin` draws boxes of the backdrop paint in its own cell and reads the pixels back: what is refused, an edge under glass against the Gaussian's integral at four blurs and at two pixels a unit, a tint, round corners and a border, a pane that reads another, a pane whose picture makes the painter's textures grow while the one before it waits to be drawn, a pane away from the target's corner against the integral each way, a group at an opacity that has no texture for the glass in it, the ninth pane of a frame, and that a frame with no glass keeps no texture for it. `./run.sh incognito=1 gpu=0 _build/apps/gpu.g.bin _build/tests/scene_list.g.bin` gives canvases display lists in its own cell: what is refused, the room a scene's lists have, the pixels a list draws, the same as `std.paint` draws from it in the program, and a canvas under an opacity; `./run.sh incognito=1 _build/tests/ui_canvas.g.bin` holds the kit's canvas: one node and a list, a block run once a version and not when the canvas moves, and what a description has no room for; `./run.sh incognito=1 compositor=0 gpu=2 _build/apps/compositor.g.bin _build/tests/list_record.g.bin _build/apps/gpu.g.bin` has a client write list records that are wrong, one of them in the ring's last bytes, and checks that the compositor refuses each and takes the whole ones around them. `./run.sh incognito=1 gpu=0 _build/apps/gpu.g.bin _build/tests/scene_release.g.bin` lets images go in its own cell: one let go is no name for a record and stays for the box that shows it, its place goes to another once no node names it, 400 shown and let go in turn take two places, and one that two scenes sent is the other's when one lets it go. `./run.sh incognito=1 compositor=0 gpu=2 _build/apps/compositor.g.bin _build/tests/image_churn.g.bin _build/apps/gpu.g.bin` has a client show 400 of the kit's images and let each go as the next is shown, none refused, and keep images until the compositor refuses one for no room: the same bytes sent again are the one held, one let go while a box shows it keeps its room until the box shows it no more, and each refusal is for the reason it should be. `./run.sh incognito=1 gpu=0 _build/apps/gpu.g.bin _build/tests/readback.g.bin` reads back a texture of a program's own GPU device as the bytes an image is sent with, a pattern in which no two rows are the same and then a color a render pass cleared it to, and prints what the read back and the hash cost at two sizes. `./run.sh incognito=1 _build/tests/scene_states.g.bin` puts a hovered and a pressed node through the scene's store: the look by the node's curve, pressed before hovered, a group's nodes together, what a tree's change does to them, and the records it refuses. `./run.sh incognito=1 compositor=0 gpu=2 input=tests/quiet_pair.input _build/apps/compositor.g.bin _build/tests/quiet_pair.g.bin _build/apps/gpu.g.bin` has a box turn quiet and loud under a scripted pointer and checks that it hears the pointer go exactly when it heard it come. `./run.sh incognito=1 _build/tests/scene_surface.g.bin` puts surfaces through the scene's store and host: where a frame places one and what a pick and a wheel find there, which surfaces a new one ends, one put under an ended one, the fifth refused, an end told once, and the keys that are the compositor's while one shows. `./run.sh incognito=1 compositor=0 gpu=2 input=tests/surface_pointer.input _build/apps/compositor.g.bin _build/tests/surface_pointer.g.bin _build/apps/gpu.g.bin` has a client check what it hears of a scripted pointer and keys around its surfaces: the wheel scrolling a surface's list over a deeper list of its tile, nothing beside the surface, a press there ending it with nothing of that button heard whatever is pressed next, a key held through a surface, and Escape. `./run.sh incognito=1 _build/tests/scene_bars.g.bin` holds a scroll group's bar: its rail and thumb by the group's sizes and scroll, its rows in a frame and what a pick finds on them, its going, and a frame of seven full scenes with eight groups' bars. `./run.sh incognito=1 compositor=0 gpu=2 input=tests/bar_pointer.input _build/apps/compositor.g.bin _build/tests/bar_pointer.g.bin _build/apps/gpu.g.bin` has a client check what it hears of a scripted pointer around its lists' bars: nothing on a bar, a scroll by a press beside the thumb and by its drag while the left button holds it, a bar pressed as it goes, and a list's bar that stays while the pointer is on a list inside it. `./run.sh incognito=1 _build/tests/scene_motion.g.bin` holds a spring and the cubic curves to their equations at every tick, with a retarget, a late frame, rest, an exit and a colour; `./run.sh incognito=1 _build/tests/math.g.bin` checks the functions under them. `python3 tests/scene-motion.py` checks that a motion costs its client no turn and that the Display rests when it does. `./run.sh gpu=0 _build/apps/gpu.g.bin _build/tests/canvas.g.bin` checks a box's coverage against the pixel's area at each scale. `python3 tests/scene-modes.py`, after `tools/build-app.sh` of `tests.scene_modes.central.main`, `.worker.main` and `.in_program.main`, runs one scene through the compositor, a worker cell and the program's own cell and compares the frame's hash. [Gallery](../src/sys/ui_gallery.g) · [The kit's rules](../src/tests/ui_library.g) · [Fields](../src/tests/ui_fields.g) · [Editing](../src/tests/ui_edit.g) · [Scopes](../src/tests/scene_scopes.g) · [Display lists](../src/tests/scene_list.g) · [The kit's canvas](../src/tests/ui_canvas.g) · [List records](../src/tests/list_record.g) · [Painter checks](../src/tests/canvas.g) · [Blend mode numbers](../src/tests/blend_modes.g) · [Quad kind bits](../src/tests/paint_kinds.g) · [The scene three ways](../src/tests/scene_modes.g) |

To check pointer coordinates across a scale change, replay a stationary
hover and a held drag in Clicker. At raw (120,120), node 10 receives a
move at (80,60), then (40,20) when the 1.5× frame is shown. With the
button held, returning to 1× sends (80,60) before the release. With
Clicker in the second tile, the replay's next two scales send a leave
from node 12 at (−107,20) and from node 11 at (180,60).

```sh
./run.sh incognito=1 compositor=0 gpu=2 input=tests/clicker-scale.input \
  _build/apps/compositor.g.bin _build/tests/clicker.bin _build/apps/gpu.g.bin
./run.sh incognito=1 compositor=0 gpu=3 input=tests/clicker-scale.input \
  _build/apps/compositor.g.bin _build/tests/typer.bin _build/tests/clicker.bin _build/apps/gpu.g.bin
```

### Native G compiler

After `gmake native-seed` and `gmake TARGET=web native-seed`, run
`python3 tests/compiler/batch.py`. It needs no other build. It compiles Hello, Home and the compiler in the
[minimal compiler VM](source-build.md#building-outside-garden), rebuilds
the VM's own cell with itself and compares every byte. Then it plants a
fault, a hang and a cell that uses up the VM's memory, kills a VM and checks
that no batch leaves a stale result. It does the same to a VM that is
[kept between builds](source-build.md#keeping-the-vm-between-builds).
Run `python3 tests/compiler/prepare.py` to compare the
[source records](source-build.md#preparing-source-in-g) that this VM makes
with the C graph's. Give `--tree DIR ROOT` for the first differences of one
program.
Run `python3 tests/compiler/edit.py` to build twelve programs before and after an
edit and check [which results it changes](source-build.md#what-determines-a-result).
`python3 tests/compiler/seed.py` builds the compiler with seeds that are missing,
damaged, too old or for another foundation, and returns to the [pinned one](source-build.md#the-retained-seed).
Add `--rebuild` when advancing the pin. It edits the compiler, rebuilds it
with itself and undoes the edit.
`python3 tests/program-cache.py` checks the [programs shared between
worktrees](source-build.md#programs-shared-between-worktrees): damaged and
evicted entries, killed and simultaneous publishers, a changed compiler,
`sourceof` and an edit during a build. `--host` leaves the VM out.

After `gmake full`, place the [pinned emoji font](../tests/noto/README.md#run)
at `_build/noto/Noto-COLRv1.ttf` for the offline Home panel fixture.
Run from the root on Apple silicon. The scripts share build artifacts.
Run each after the previous one succeeds.

```sh
python3 -Bu tests/compiler/test.py
python3 -Bu tests/compiler/runtime.py
python3 -Bu tests/compiler/program.py
python3 -Bu tests/compiler/linker.py
python3 -Bu tests/compiler/source.py
python3 -Bu tests/compiler/replacement.py
python3 -Bu tests/compiler/jobs.py
python3 -Bu tests/compiler/installation.py
python3 -Bu tests/source-runtime.py
```

1. Exercise the SSA evaluator, both runtime revisions and both ISA
   profiles. Check loop rotation and unrolled fills in the runtime
   and in the [ordinary application](../tests/compiler/loops.g) before
   linking it. Run the application and check the bytes around each
   slice. Check a native G entry and a C caller. Inspect the linked
   objects in `_build/native/app/{main,checked}.map`.
2. Freeze the stock and edited runtime definitions and send just the
   Source pack, root and target to both builds of the G scanner. The G
   checker feeds the three leaves directly to SSA. Compare complete
   Mac and web pages with the checked-export control from step 1.
   Execute the C pages and the source-built native pages on Mac.
   Also run a fill starting at index one through the boundary corpus.
   Check replacement, rollback and offline restart.
3. Compare G Hello and its observed ring counts, then the language
   fixtures and source programs. Check `_build/native/suite/results.json`
   for each diagnostic, checked input, link, run and resource refusal.
   Any unsupported operation fails the suite. It skips the programs that
   `SOURCE_ONLY` names, which only build from source, and marks them
   `source only`. `entry.py` runs all but `await_bench`.
   Only the test parent gets the peer port. The compiler receives
   read-only Memory and a reply Channel.
4. Link the same inputs for Mac and web in G. Compare each image with
   host LLD, check its header and run the Mac scenarios on disposable
   stores. This includes all four C/native caller and worker pairings
   for ordinary identities, and native ones for borrowed Program handles.
   The [browser test](web.md#compiling-in-the-browser) exercises
   the web compiler in Chromium.
5. Compare the host and native probe on direct requirements, including
   equal program and binary digests and a comment edit under `sourceof`.
   Exercise the isolated Source build protocol with the native compiler,
   then compare the installed compiler on the same runtime edit.
   `replacement.py` [replaces the compiler and recovers](#replacing-the-installed-compiler).
   `jobs.py` has compiler jobs succeed, fail, hang, answer wrongly and lose
   their client and checks that no cell, Space or result stays. It also boots images whose compiler is missing or
   altered. Its case `stuck` waits for the two-minute deadline.
   `installation.py` starts kept builds on an image that omits its
   compiler, under another key, under a damaged one and on an image that
   the runner did not approve. A binary pushed from another machine does
   not count as a build. Bedrock and the runner refuse an altered
   manifest and a typed `cachekey=` or `packaged=`. Its case `packaged`
   puts other packaged roots on the disk and boots only the one the
   bundle names. Its case `secret` checks that Garden.app asks for the
   device secret only with the key. It never reaches the Keychain.
   The tests use disposable profiles.

The Mac `source.py` test uses the installed Source and separately
signed controls. Source independently checks admission data. The child
gets a program root or three runtime roots, their stored records and
link inputs. Check that changing Source and its compiler causes one miss and that
verified hits launch no jobs. Build Home and the compiler with the full
graph resident. Compare with the checked-stream control and repeat
runtime edit and rollback.

#### Replacing the installed compiler

`python3 -Bu tests/compiler/replacement.py` boots signed images in turn
on one offline disk with one cache key. A program keeps its count under
one label through all of them.

| Image | Differs from A in | Expect |
|---|---|---|
| A | | Build a program, save work, edit it, build again. |
| B | `/compiler` alone | One job for each program and form, exported or linked with a runtime. None on repeat or after a restart. |
| Reordered | The support objects in Source alone | The same, with other bytes. |
| Substituted | `/compiler` works, but the manifest names A's | No boot. The next image finds the disk as it was. |
| C | `/compiler` cannot read Source's request | Each build fails. No binary, pin or edit changes. |
| A | | No job for earlier builds, one for the edit made under C. |

Then it collects, builds a collected program again to the same bytes and
starts the pinned original with no compiler. The [minimal
VM](source-build.md#building-outside-garden) says which bytes A, B and
the reordered image must produce. A copy of the program from the host's
Clang shares the saved count, as a check on the native code that does
not depend on the G compiler.

On another disk, stage the G4 root and a persistent child using the
G compiler. Boot that trial twice with an empty share, no network
or installation key and an initramfs containing only Bedrock, the cell
launcher and the required directories and console. Check the selected
root, program, executable, readiness and the child's two visits.

#### A root on its own

After `gmake` and `gmake native-seed`, run `python3 tests/selected-roots.py`.
Each of its images holds Bedrock, the cell launcher and the programs
that the boot names. There is no share, build manifest, Source, desktop
or installation key.

1. The [minimal VM](source-build.md#building-outside-garden) builds
   `tests.hello.main` with a batch compiler.
2. A bare root runs those bytes as its only cell.
3. A managed worker, which is init with the gateway, takes the same
   bytes over the agent port and starts them.

#### Saved programs after an update

After `gmake`, in a checkout with a short path, run
`python3 -u tests/compiler/saved.py`. Each case has a disk of its own, so
cases named on the command line can run beside each other.

| Case | What it shows |
|---|---|
| `album` | Save from a draft, discard it, collect, replace the compiler. The app's encoder first starts offline. Unpinning frees every binary. |
| `twins` | Two builds with the same entry bytes keep their own children. A damaged child refuses the start until the same bytes are pushed. |
| `interrupted` | A power-off around a save leaves the whole program or none. |
| `full` | A full device refuses a new save, keeps the old one and takes a repair after a collection. |
| `rollback` | An older Garden starts its own pins and collects twice between runs of a newer one. It finds what the newer one pinned by hash. |
| `crowded` | A save that has to collect for room takes nothing that an older Garden's pin names. |
| `staged` | A stage that has to collect for room keeps every role for the older Garden. |
| `mended` | A start mends two parts from the build's own copies, though the first has to collect for room. |
| `spare` | With two copies of a binary on disk, damage to either stops no collection and is mended from the other, by a push or by a new pin. After damage to both a push brings back both. No Space is left behind. |
| `unread` | A collection that runs before a start has read a damaged copy leaves the healthy one, whichever it is. |
| `record` | A damaged record stops every collection until its label is saved anew or unpinned. A released record leaves the store. A record carries no approval. |
| `blobs` | Saving the same program again mends the copy of its blobs. |
| `large` | A program that starts 16 others runs, and the answer says that it is not saved whole. |
| `capped` | A push of what a saved program has succeeds when the cache has no room for a second copy. |
| `slots` | An older Garden boots its own root, which starts the same encoder, after Album was saved and after it was released. |
| `runtime` | The program still runs on a Garden whose Bedrock embeds another runtime, and a damaged runtime is named and mended by a push or a new save, also when no start has noticed it. |

`rollback`, `crowded`, `staged`, `slots` and `runtime` need another
built checkout. `spare` runs without one, less its last part.
`GARDEN_OLDER` is one with the init to go back to and the same compiler,
or the two would share no bytes and prove nothing. For `GARDEN_RUNTIME`
add `__asm__ volatile("mov x9, x9");` to a function of
`cell/runtime/mem.c` in a copy and build that. The linker refuses a
runtime with a `nop` in it. [What is stored](store.md#saved-programs)

#### Measuring what a restart forgets

After `gmake`, in a checkout with a short path, run
`python3 -u tests/compiler/reuse.py`. It compares the persistent cache, reuse
within one boot and that reuse with selections kept by name. It installs a
desktop once and clones its disk for each trial. Five rounds take about
25 minutes. A trial boots one edit trace three times, restarts after dropping a
draft whose program it kept, boots twice without a compiler and collects.

The policy lives in [a test-only copy of init](../tests/fixtures/build-reuse.h),
which can turn a cache hit into a miss and nothing else. The tool stops if the
unpatched copy differs from the shipped init. `--stock` runs the trace with
the shipped init as a control. `--summary _build/reuse.jsonl` prints the
tables again. [Results](measurements/build-reuse.md)

#### Offline compiler recovery

After `gmake full`, run `python3 -Bu tests/compiler/foundation.py`. This
[N8.8](native_compiler_plan.md#n88-prove-foundation-recovery)
test boots five kernels against one disposable disk on the Mac. It repeats
the sequence on a second disk by replacing PID 1 within one kernel.
There is no shared directory, network or installation key.

```mermaid
flowchart LR
  I[Install] -->|Store sources and compiler| T[Trial]
  T -->|Save edit and visit 2| B[Broken Bedrock]
  B -->|Fails before first cell| C[Working Bedrock with broken compiler]
  C -->|Compiler exits 42| R[Recover with retained seed]
  R -->|Rebuild stored edit| V[Visit 3]
```

Only installation gets the input catalog. A test first cell saves the
requests, starts a seed compiler and runs the compiler it produces.
The trial uses the stored compiler to reproduce itself, changes the text
of one definition, rehashes its records and runs the edited program.
Recovery must reproduce the edited bytes and reopen the same counter.
The harness controls restarts. It cannot recover a hung kernel or PID 1.

The host prepares frozen records and traces the prebuilt inputs and image
digests. Linux, C and assembly Bedrock, the cell launcher, the test first
cell, seed and native link objects still come from the host. The rebuilt
compiler generates runtime code and builds `sys.bootstrap.main`. The test
compares their digests. Cells still use the supplied runtime page, and
the test launches a small persistent program in place of the desktop.

For a Pi 5 run, prepare a private copy of the `gmake pi5-hello` boot files.
Use `_build/native/foundation/sequence.cpio` as `garden.cpio` and replace
`garden.txt` with this single line.

```text
earlycon=pl011,0x107d001000,115200n8 console=ttyAMA10,115200 loglevel=7 panic=10 store=/dev/ram0 first=1 -- /seed /owner
```

Follow the [one-shot installation](#one-shot-installation) with those
files and capture the [serial console](#pi-5-serial-console). The trial
replaces PID 1 four times and reboots at the end. The RAM store lasts
only for that kernel boot. With the same build, run
`python3 -Bu tests/compiler/foundation.py --serial /path/to/log` to
check the Bedrock identities, compiler launches, failures, visits and
output hashes against fresh Mac runs.

#### Independent foundation recovery

After `gmake full`, run `python3 -Bu tests/compiler/recovery.py` on the Mac.
It boots fresh VMs on disposable disks without the checkout, network
or installation key. One disk tests interrupted staging, a failure before
the first cell, a broken compiler, interrupted confirmation, promotion
and return. A second disk checks a foreign approval and a compiler
result that disagrees with the expected executable. The suite also
rejects unsupported stores and reader ranges and an update that cannot
fit without exhausting the working store. A counter in the
same store checks that returning to an earlier build preserves edits.

The fixed Linux image and rescue loader run first on every boot.
Make an initramfs with `python3 tools/foundation-image.py FILE`.
With no other arguments this builds the rescue image alone. Each of
`--install` and `--candidate` takes five files in order, Bedrock,
cell launcher, trusted G first cell, compiler and public asset catalog.
The test produces examples in `_build/native/foundation/`. Inspect
the inputs before use. Both Bedrocks are privileged. Use compatible
versions on a disposable store. The loader cannot undo bad writes.

1. Boot `pairs.cpio` with `foundation=install` to install a known good
   A on an empty disk. Installation never replaces an existing selection.
2. Boot with `foundation=boot` to run the default and review the console.
   Compare the default, candidate and any retained pair being replaced
   with the [expected digests](store.md#independent-foundations).
   An approval covers the installation, current choices and proposed pair.
   Control of the boot line is the authority to approve.
3. Boot with `foundation=<approval>` using the printed 64 hex digits.
   The loader consumes this choice before transferring control. Reset
   with the same line to boot the default, even if B hangs. The test's
   first cell compiles the stored request locally, checks the executable
   digest and waits for the program to commit its visit and exit.
   Only a clean end of that trusted first cell with no live children
   promotes B. Compare `running`, `confirmed` and the next `default`.
4. Remove both installation inputs by booting `offline.cpio`. The
   inactive pair is now the candidate. Use its new approval to return.

For a [coordinated Pi 5 trial](pi5.md), use a kernel built with the
installed store driver. From the Mac run `sh host/pi5/provision.sh recovery`
once while Pi OS is running. This creates a separate 1 GiB
`/garden-recovery.store` and refuses to replace it. Keep the regular boot
untouched. Use the one-shot configuration with `set_reboot_arg1=71`,
a serial console, `store=/sd/garden-recovery.store` and the same
`foundation=` choices. A trial exit requests one more one-shot boot
to verify the default. A default exit restarts Pi OS. For the failure
case use `bad-bedrock.cpio` for review and trial. Verify on UART that
the trial fails before the first cell and the next boot reports the
old digest and next visit. Restore the boot files and remove only the
disposable store after the exercise.

#### Compiler preparation and bootstrap

After `gmake full`, run `python3 -Bu tests/compiler/preparation.py`. The
frozen-source compiler has to build the bytes that make did for the
[typed starts](../tests/start/typed.g) and the launcher of
[explicit preparation](system.md#preparing-and-starting-software). That
launcher and one by the checked-stream compiler, whose code may differ, each
prepare editors from both compilers. Source builds each editor and its worker
together. Each pairing gets a fresh store and checks cold builds, warm reuse, collection and a change of profile key.

Run `python3 -Bu tests/compiler/bootstrap.py` after `gmake full` for N8.0.
The host checks the standalone compiler and workloads once. Each boot
pins one compiler by digest. Its parent starts a new cell per request.
Compare the complete executables under `_build/native/bootstrap/` and
the exact replies to the N7 linker cases. Add `--measure` for a warm-up
and ten alternating seed and native pairs. The guest timer includes
starting and awaiting the compiler. It excludes peer transport.

For the N8.1 lexer, run `python3 -Bu tests/compiler/lex.py` after `gmake full`.
Compare the C and native builds of the G scanner with `lang/lex.c`
on raw files, invalid bytes and the source and token limits.
The length prefixes in these fixtures belong to the test peer.
Run `python3 -Bu tests/compiler/snapshot.py` to freeze complete
[Source pack v2](source-pack.md) payloads from a disposable graph.
Both builds of the reader check object hashes against the supplied root
and locate the canonical texts, names and direct references. Parse each
member as one definition with its own token boundary, comparing the
result with the C parser. For N8.2 compare the text and source hashes
of every member, including selectors for recursive groups. Check that
the supplied edges name those exact revisions and each group is strongly
connected. Resolve names independently in G and compare every global
and local binding by member and byte offset with the C graph reader.
Reject missing and extra edges, including a different set of the same
size. Add `--programs` to check all Garden entry points from the native
suite, freezing each closure once for both builds. For N8.3 also
compare the structural boot hash, executable members, named programs,
binary pins and sorted asset slots with the host for each program.
A helper can name a child without incorporating its body or assets.
Check both a direct call of the same child and a source-only reference.
Include concrete generic records, channel and Program cycles up to
256 hash nodes, explicit tags and nested Program capabilities.
Exercise folded array and buffer counts, shared constant expressions,
overflow, division by zero, invalid shifts and cycles in constants.
Compare the schema digest of each executable persistent root with
`lang/shape.c`. Cover recursive links, variant tags, shared types,
field and type renames and the stored schema limits.
Compare the executable's checked signatures by name against the C checker's
type display, including untyped parameters, generic records, callbacks,
multiple results and the display's byte limit.
For direct-call fixtures also compare the concrete function instances by
declaration and ordered type arguments, independent of discovery order.
This check covers local values, field selections, nested calls and record
and variant construction. Include a parameter that supplies type arguments
to a constructor, a field that supplies the next literal's type and omitted
fields with and without zero values. Check arrays and buffers whose element
type is written in a call, including nested generic applications. Compare
the instances reached by lengths, indexes and ranges of those values and
of strings. Compare the implicit calls in a print with both concrete and
generic prelude printers. A literal-only print skips the calls, even though
the concrete printer bodies are checked. Its code hash covers all
concrete prelude printers in order. Change an unused concrete printer and
then an uncalled generic replacement. Only the first changes the hash.
Compare resolved prog names and checked binary operands, including pin
bytes, against the manifest.
A sourceof operand adds no executable requirement. Block parameters and
ownership remain separate work.

For direct calls, compare the root code hash and the digest of every
reachable function instance by declaration and bindings. Pass only the
root source identity and pack to each guest. Include a comment edit under
sourceof and a local rename. The former changes the code hash and the
latter preserves it. This comparison currently covers scalar, sequence,
optional and program parameters, locals, blocks, indexing and slicing.
Compare array and buffer constructors with literal counts, nested type
words and generic letters, including two letters bound to the same type.
For named counts compare the folded value and underlying integer type.
String constants and binary pins hash the literal as written.
Compare all three sys.runtime bodies through a caller with a local byte
array. Repeat with the byte-copy edit. Check that only memcpy and its
caller change digest. Exercise nested integer ranges, loop scopes,
indexed writes, comparisons, short-circuit operators, branches and early
returns. Include read-only refusals and incompatible branch results.

Compare the root and ordered direct requirements with
`program_requirements` separately. Hash through prog edges, including a
cycle. A named child contributes its own requirements to the parent only
if reached by an ordinary call too. Check that comment edits preserve
the prog digest. Deduplicate equal hashes of the same kind, retaining the
first declaration. Keep both a program and a binary pin with those bytes.

Run `python3 -Bu tests/compiler/values.py` after a change to where native G
keeps a value. It compiles random programs with native G and with C for a
minute and compares what they print. They choose, match, return, loop over,
copy and push buffers, records, options and enums, and pass them beside code
that changes them. `--count` sets how many cases to run and `--seed` the
first, so another seed gives other programs. Run at least 5,000 with new seeds
before merging such a change.

Run `python3 -Bu tests/compiler/entry.py` to compile application entries
from frozen Source packs on both builds of the G scanner. Include entries
with a record, byte array or mailbox argument. Build a caller and children
for every scalar argument type for Mac and web. On the Mac, check the value
each child receives in its first message. Where the checked-stream control
supports the program, compare complete flat images including program identity
for Mac and web. The control has the C compiler's stack releases, so the
programs named in `RELEASES` must differ from it and are checked by running
the Mac image. The image of `tests.compiler.guest.main` is not run. Run both profiles in a disposable Mac instance with their matching
runtime pages. Check early return, integer ranges, short-circuit branches,
nested arguments, shared callees and fault sites in caller and callee.
Check binary32 rounding at a midpoint and in the subnormal range, signed
zero, unordered comparisons and a trapping conversion from NaN. Exercise
string escapes, byte lengths, indexing and slicing through calls and loops.
Compare synchronous and pushed calls, including a final nop that supplies
a block result. Check console output, literal-only print, panic and exit.
Check that a nested print finishes before the outer print starts writing,
that all 32 arguments retain their order and that an edited printer is
refused. Compile and run `tests.hello.main` from its frozen pack and check
the greeting, timings and counter frequency. Check that a pushed array
retains its value when the destination expression writes to the original.
Exercise optional records, arrays, references and views, nested options,
tuple returns and fixed-size encode/decode round trips. Copy records with
counted tails through calls and returns. Check both replacement through
a reference and byte access through the tail. Transfer Memory to a callee
131,072 times, alternating early and normal returns. Check loop exits,
clones, mapping failures, mapped atomics and an array returned from a
mapping whose owner leaves scope. Check that records retain their own
copies of byte and integer slices. Run `tests.memory.main` through the
last mapping refusal. Exercise queued integers across a yield, byte
messages and faults on closed channels. On Mac, pair boot peers to send
through a cloned endpoint, transfer a reader to a helper and echo bytes
over a split mailbox. Keep two optional messages alive at once, replace
one and check for closure. Exchange encoded records with
`tests.compiler.messages.main`, including a receive inside a decoder.
Receive into the counted tail of a record through a reference. Check
mapping through a Memory field and alternate transferring an endpoint
pair to a callee with retiring it at the end of a branch. Return a fixed
record containing a Memory and its mapped view, read the view and check
replacement of a live owner before passing its successor to a helper.
Start the source-built compiler job worker with Memory and a reply
channel in its first message. Check the mapping, reply and both exits.
Give the source-built compiler cell, `tests.compiler.rebuild.main`, a whole
program and compare the images it returns for both profiles. Exercise a mailbox reply with a short
record string and a read-only Memory clone against the packet receiver on
Mac.
In `tests.entry.worker`, receive a record with two endpoints. Drop
the input in a helper, then reply and wait on the transferred endpoints.
Construct nested records containing strings in their enclosing storage,
check the order of fixed and nested operands, replace a field and iterate
a buffer through a reference stored in a record.
In `tests.math.main`, collect
the bytes of 4,000 floating-point results in a bounded global buffer and
check the printed hash. In `tests.compiler.ssa.main`, run the source-built
SSA evaluator and check 30,000 comparisons across 10,000 generated programs.
For the GGUF and tokenizer programs, compare the stock and fixture builds
on both profiles. On Mac, check that an absent model prevents startup and
run the same programs against the offline model in a private image.
The exporter builds the control and seeds the native scanner. Each
candidate request carries only the pack and target support inputs. This
test leaves the installed compiler unchanged.

Run `python3 -Bu tests/compiler/discard.py` after `gmake full` for a
[development start](lang.md#a-type-that-changed) on roots of another form.
It builds each program with the G compiler and the C path, and boots all
four pairs of old and new program on disposable disks. It checks every
warning, the values after an exit with and without a commit, and the
objects left in the store. [rootseed](../tests/rootseed.c) puts entries
and objects into a version 1 form and damages one entry between boots.

Run `python3 -Bu tests/compiler/corpus.py` after `gmake full` and the
[pinned Noto setup](../tests/noto/README.md) for the N8.5 positive
programs. The host imports the trees and freezes stored records without
requesting a checked manifest. A standalone file also supplies the roots
of its initialized globals. The suite freezes installed programs for each
target to capture its Bedrock, Source and C program identities. A rebuilt
G compiler checks and links each pack. The suite checks every image's ISA
and runtime page and compares all installed trailers using each target's
program manifest. It runs the recorded scenarios on both profiles, including
restarts, migrations, model admission and Home. It compares normalized
benchmark and model output, panel checks, frame hashes and Sketch pixels
across targets. See the separate reports in
`_build/native/corpus/{,web/}results.json`. Executed cases also count as
linked. Three build refusals compare complete diagnostics for a loan
across cells and two persistent program launches.
The raw frontend comparison below covers check-only inputs.

Both profiles use the Mac runner. The web runs use the private browser
compiler image and a separate share with web binaries, launch fixtures
and a disposable disk. Run the separate
[Chromium test](web.md#compiling-in-the-browser) for the browser host.
For a focused rerun with an existing compiler use
`python3 -Bu tests/compiler/corpus.py --compiler _build/native/selfhost/stock3.bin layout.codec`.
Include the full set to exercise scenarios that need several programs.

Run `python3 -Bu tests/compiler/selfhost.py` after `gmake full` to rebuild
the standalone source compiler. Freeze stock and edited closures of `tests.compiler.scan.main`
once. Starting with the C-built G seed, use each output as the next
compiler in a fresh VM. Compare stages two and three of each revision,
check a changed MOVZ for 42, then restore the stock inputs and require
the original bytes. Run the instruction probes in separate VMs so they
do not contribute to the compiler's peak resident set.

After rollback, use stock stages two and three to compile the typed
rebuild driver from frozen source. Require identical driver bytes and
run that driver alongside the checked stages on the N8.0 jobs and linker
cases. Each of the six stages builds a raw frontend driver and runs
the same frozen file and tree checks, including the project. Each also
runs the lexer, parser, snapshot and application comparisons. Require
the same sequence of complete diagnostic replies across all six stages,
even for malformed inputs whose fixture specifies just the error code
or site. All six compile the full corpus above for both target profiles.
The Noto and web build prerequisites apply here too.

Require identical complete replies within a revision before sharing an
execution. Run each revision's outputs once per profile on the Mac runner.
Compare outcomes and deterministic observations across all four runs.
Only the width bit of MOVZ for 42 may differ between revisions of a
corpus binary. Stock reports use the paths above. Edited reports are in
`_build/native/corpus/edited/{,web/}results.json`.

To measure just the rebuild, run
`python3 -Bu tests/compiler/selfhost.py --measure`. After rollback it
alternates the seed and stage three for a warm-up and ten pairs per
revision, verifying each result against the corresponding stage.
See the [build trace](measurements/native-rebuild.md) for the input
hashes, timing boundaries and resident memory bounds.

Run `python3 -Bu tests/compiler/syntax.py` to compare the raw G parser
with `lang/parse.c` before resolution. Compare the stock and edited
runtime, Hello, a generic function and every raw G file in `src`,
`lang/test` and `tests/compiler`. Skip `.binary.g` digest files. Follow
tree edges and token positions and compare every diagnostic and site
on malformed text and at the nesting and file limits. Compare the canonical
text byte for byte and reparse changed renderings. The frozen reader
separately checks that each definition reproduces its stored bytes.

Run `python3 -Bu tests/compiler/frontend.py` for the raw frontend
comparison. The host sends the files, namespace prefixes and requested
root. The cell parses and checks them, returning a status and either a
check report or diagnostics. For build inputs this test stops before code
generation. The comparison fails on any difference, including diagnostic
order or statement number. Use `--trees` for directory tests or pass case
names such as `check.build_refs` and `lang.err_const_rec`. After the
self-host rebuild, `--selfhost` builds the test driver with stock stage
three before running the same cases. Add `--project` to compare the
reports for Home and the frontend driver and the whole-tree summary
for `src`. This uses a 4 GiB VM to keep the full tree in one checker.

[`sys.compiler.constants`](../src/sys/compiler/constants.g) answers an
editor with a file's `int` and `u32` constants. After `gmake full`, run the
[test](../src/tests/compiler/constants.g) and the
[timing](../src/tests/compiler/constants_time.g).

```sh
./run.sh incognito=1 _build/tests/compiler/constants.g.bin
./run.sh incognito=1 _build/tests/compiler/constants_time.g.bin
```

The test checks values, types and exact bytes for literals, expressions,
forward references and the limits of both types. It also checks what is
said of a cycle, a missing name, a literal out of range, two definitions
of one name and text that does not parse.

The private checked input used to bootstrap the test compiler fits
393,216 records of 16 bytes (6 MiB plus the eight-byte header).

Use `python3 -Bu tests/compiler/measure.py` for paired local builds and
verified hits. The [qualification results](measurements/native-installed.md)
compare the installed G compiler with Clang, which the image carried
until then.

After the program suite, `python3 -Bu tests/compiler/execution.py`
compares Hello, Home startup and opening Sketch with their C controls. It
alternates the order and prints ten pairs after warm-up. Use
`python3 tests/compiler/cycles.py` for individual passes on Apple silicon.
It reports the change in median cycles per byte from the C control to
pass 4 for each operation and size, and lists any cases above the
[proposed 10% budget](native_compiler_plan.md#measurements-and-decision-to-switch).

### Sketch

In Home, open **Source**, choose **sketch** on **main** and press
**Run**. Draw, lift the pen and quit Garden. Run [Sketch](../src/sketch.g)
again on the same instance to continue. The white swatch erases.
The drawing returns with a fresh pen.

Home uses the [application label](source.md#replacing-an-app)
`sketch.main@main`. Editing Sketch on that ref keeps the drawing.
A different ref, an installed hash or another CLI label has its own
data. Sharing the program does not send the drawing.

The [drawing service](../src/sketch/drawing.g) commits the history on
pen lift and when the page fills. A stop before a save can lose the
current gesture. At 65,536 segments the sheet is read-only, even after
reopening. Erasing adds white segments.

After `gmake full`, run `python3 tests/sketch-home.py --out /tmp/sheet` to
exercise Home, restart, a drag interrupted by shutdown and replacement
with an edited program. `python3 tests/sketch-history.py` reopens a
private disk at increasing history sizes, checks recovery after a power
cut and [times drawing, saving and replay](measurements/sketch.md).

For a disposable run, use a temporary copy of the store.

```sh
./run.sh incognito=1 display=1280x800 background=1 compositor=0 gpu=2 \
  _build/apps/compositor.g.bin _build/programs/sketch.g.bin _build/apps/gpu.g.bin
```

Share the source hash of `sketch.main`. Home supplies a scene connection.
The entry runs the drawing service as a coroutine and calls the view
with the kit window and a subscription. To test this, build the
[offline origin](#installed-ranges-with-an-offline-origin) without
`--reader` and run `python3 tools/sharing/test-sketch.py --out /tmp/sketch`.
The test transfers the entry to a second store and opens the installed
pin in Home after restarting without the publisher, origin or network.

### Named Sketch drawings

Build the [offline origin](#installed-ranges-with-an-offline-origin)
without `--reader` after `gmake full`. Run `python3 tests/sketch-files.py`.
The [G caller](../src/tests/sketch_files.g) installs `sketch.open_file`,
creates two drawings, edits through an alias and edits a private copy.
It checks prefix discovery independently of private drawing validation,
conditional saves, a lost reply and retry on a full page.
The harness changes the source ref and removes the origin. It boots
offline, cuts power during a save, then checks the pin and every replayed
segment. [Save measurements](measurements/sketch-sessions.md)

### Settings documents

```sh
truncate -s 256M _build/home_clock.img
words="fs=0 fsclient=1 first=2 -- /garden/_build/apps/fs.g.bin /garden/_build/tests/home_clock.g.bin /garden/_build/apps/init.bin"
boot="console=hvc0 share=garden driver_async_probe=virtio-pci"
_build/vzrun _build/linux/Image _build/initramfs.cpio "$boot fsids=1000-1999 $words" 2048 4 share=. disk=_build/home_clock.img
_build/vzrun _build/linux/Image _build/initramfs.cpio "$boot $words" 2048 4 share=. disk=_build/home_clock.img
```

Two named desktops keep separate [Clock
documents](home.md#the-clock-document) in one filesystem while the test
edits, breaks, repairs and removes them from another session, and each
desktop follows by itself. The second boot reads both choices back after a
cold start. Expect `home_clock: ok` from each.

Run the same two boots with `home_appearance` in place of `home_clock`.
Each desktop keeps its own [colors](home.md#the-appearance-document) while
both edit one theme. Expect `home_appearance: ok` from each.

After `gmake`, run `python3 tests/home-settings.py --out /tmp/settings`
to change the offset and the colors in Home's Settings and in the text
editor, reboot and find them kept, with a screenshot of each step. It uses
a disposable store.

### Drawings in Home

Run `./run.sh incognito=1 _build/tests/sketch_reconcile.g.bin` after
`gmake` to check the [offline merge](home.md#opening-work-and-programs) on blank and
nonempty pages, including a changed program, malformed segments,
overlapping erasures and the last pixel. Expect `sketch_reconcile: ok`.

After `gmake`, run `python3 tests/home-drawings.py --out /tmp/drawings`
for a keyboard and pointer walkthrough with screenshots. It first
duplicates a closed counter, edits the copy and checks both values
after an offline restart with a same-code lookalike on `main`.
The drawing walkthrough moves `main`, opens the saved program from a drawing, then edits
`sketch.client.radius` in a private branch. It checks the starting hash,
switches windows mid-edit and verifies the two definitions separately.
It runs the private pen beside the open drawing, draws in the trial,
discards it and compares the original pixels. In a second trial it draws
on both pages and moves the branch again. It cancels one review, adopts
the tested pen, then reopens through an alias and compares every pixel
with the latest original. It sets the tested pen as the default, restarts,
creates a drawing, reverts to Original and reopens the new drawing to
verify its saved revision. It duplicates a blank saved with the tested
pen and checks that the original stays blank. Use a normal boot with
a verified installation for creation, duplication and trials. Preloading programs with `prog0=` disables
preparation on the Mac runner.
The disconnected test guest has no font origin. **Keep Offline** must
report the missing assets and leave the open drawing alone. To test
successful installation through an alias, build the [offline origin](#installed-ranges-with-an-offline-origin)
with both fonts and pass `--offline-origin _build/installed-blobs/fs.g.bin`
to the same script. Both runs check that removing the program updates
all drawings using that revision.

### Reopen kept drawings offline

The [offline test](../tests/home-offline.py) installs a desktop on a
disposable profile, draws with one Sketch in two files, chooses **Keep
Offline** in Home, collects and restarts with the compiler left out of the
image and the network off. It compares the saved pages, the hash of the held
editor, the size of the binary that the drawing's cells run and the number
of build jobs. Build the
[offline origin](#installed-ranges-with-an-offline-origin) first.

```sh
python3 tests/home-offline.py --origin _build/installed-blobs/fs.g.bin
```

Each case works on its own clone of one installed disk, two at a time.
Name the cases to run fewer. `--base` keeps the installed disk for the next
run of the same build, in a folder outside the checkout, and `--out` writes
screenshots.

| Case | What happens between keeping and reopening |
|---|---|
| `offline` | collection, no compiler, an edit, another restart, the alias |
| `warm`, `uncollected`, `collected` | the same with less taken away, for its first frame |
| `unkept` | the same as `offline` without choosing **Keep Offline**. The drawing stays closed |
| `keyless` | collection, then `buildport=0`, which removes the compiler and the installation's key, so that only the hold can open the drawing. A drop there, and again on a managed boot |
| `released` | `garden src drop` and a collection |
| `damaged` | one byte of the view's program changed on the disk: in either of its two copies, which still opens and mends the hold's, then in every copy, then repaired |
| `crowded` | the binary cache at its limit, so that making the hold has to collect between its two programs |
| `full` | a full device while drawing and keeping. The hold is refused, then made after a collection |
| `replaced` | one of the two drawings updated to a tested Sketch |

Copy the checkout to a short path first if its own is long. A socket's path
has at most 104 bytes.

**Try a private pen**

Use the [installed desktop](#use-an-installed-development-desktop).
On a fresh profile, wait for **Your first drawing** in My Garden.
Open **Personal** in the sidebar. Home starts its private filesystem as
the named child `files`. The installed selection includes that program
and its assets.

1. Choose **New Drawing...** in the active browser’s caption menu, enter a name and press Return. Draw a line.
2. Choose **Show Source** from the drawing’s caption. Open `sketch.client.radius`, click
   **Customize...** and name the branch **Pen width**.
3. Choose **Edit Definition**. Change `then 3 else drawing.THICK` to
   `then 5 else drawing.THICK` and choose **Save Draft**.
4. Choose **Try Privately...** and select your drawing. Draw another line
   with the new pen. Choose **Keep as Copy...** and confirm the name.
5. Close both views, halt with `_build/garden halt -n dev-installed`
   and run `./run.sh dev installed` again. Open both files from Drawings.
   The original uses radius 3. The copy uses radius 5 and has the second line.

You can do all five steps without a network connection. The desktop
and Personal can start without the compiler. Opening an on-demand drawing
and trying an edit need local preparation, even when a cache hit avoids
compilation. **Keep as Copy** saves the new drawing and its program
choice. **Keep Offline** also needs access to all the program's assets,
including the fonts.

**Make the tested pen the default**

From the private trial’s caption choose **Programs and Defaults...**, or
visit **Programs → Sketch** after closing the trial. Select **Pen width**
and choose **Make Default for New Drawings...**. Check its hash and confirm.
Create a drawing and check that the pen uses radius 5. The original still
uses radius 3. Choose **Revert Default...** beside Original and create
another drawing. It uses radius 3. Reopen the first new drawing and
check that its pen is still radius 5.

**Review existing drawings**

Leave the new drawing open. In **Programs → Sketch**, select **Pen width**
and choose **Review Existing Drawings...**. Check the hash. Select only the
closed original and choose **Update 1 Drawing**. Reopen it through its alias
if you made one. Check that the line is still there and the pen uses radius 5.
Add a stroke, close the drawing and use **Revert...** beside it in Sketch.
Confirm **Revert Drawing**. Both strokes should remain with radius 3 selected.
New drawings should still use the default you chose earlier.

Select a name in the outline to see its program revision and view state.
Click **Open**, press Return or double-click the name to open a drawing.
Open a second one to draw side by side.
Opening the same drawing through its name or an alias raises its window.
Each drawing keeps its own pen, slot and width. Choose **Inspect** from
its caption to select the original file in the browser.

Use the arrow keys to move through the outline and expand or collapse
folders. Double-click a folder or press Return on it to make it the
window root. **Up** (⌘↑) widens the root by one level. Click the title
to choose any ancestor. Both keep the same selection. The caption menu offers
Back, Forward and shortcuts to My Garden, Drawings, Desktop and Devices.
The same menu can hide the sidebar or refresh the listing.

Select a drawing and choose **Open in New Window** to inspect it in
a second browser rooted at its folder. The caption menu also offers this
command for folders. Up to three browsers can be open. Each has its
own sidebar, selection and history (⌘[ and ⌘]). Browsers with the same
root have numbered titles in the **+** menu and on the rail.
**Reveal in Home** selects the same entry in the primary browser.
During an unfinished edit there, **Return to Home** takes you back
to the draft. Press ⌘O to open the selection or ⌘W to close the
focused browser. A green dot marks files with an open view, including
aliases to those files.

With an open drawing selected, **Rename...** changes its name, including
when it is an alias. **Make Alias...** puts a shortcut in Desktop.
**Duplicate...** opens an independent copy in Drawings. **Show Source**
navigates to the Sketch entry in the current source browser. The revision
printed in the inspector is the one saved with the drawing.

The square moves the window to a fullscreen space. Control-Escape
returns it to the rail. Drag the caption to move or the side grip to resize. The cross
on a drawing saves and closes its view. The cross on My Garden closes
the browser. Choose **+ → My Garden** to reopen it.
Use **+** to switch between Project Tools, browsers and open drawings,
including windows offscreen.

### Two versions of a project in Home

After `gmake`, run `python3 tests/home-views.py --out /tmp/views` for a
walk through [several versions of one project](home.md#several-versions-of-one-project)
with screenshots. [The fixture](../tests/fixtures/home_views.g) gives the
real Home the root of one project with a drawing, a note and two aliases,
and holds each open in Draft for a second. Everything else happens in
Home. The run starts Draft from Main and opens Main's revision from a
link. It draws in Draft while Main is open, opens both of its
aliases, edits the note in both versions, then copies and opens links
through Garden's session clipboard. A branch called Anna gets a file from
another session, which its open page must show without a click.

After a restart it renames Draft and the conversation, and compares every
pixel and both notes. The revision link still opens, though no branch
shows that revision any more. In the third boot it closes that branch and starts
another called Draft. The old link must open nothing, the conversation
must stay readable and never show on the new branch, and a drawing whose
branch closes while it opens must not show a window. The run takes about
two minutes, is offscreen and leaves the Mac's clipboard alone.

`./run.sh incognito=1 _build/tests/home_links.g.bin` checks every link
cut short and every second spelling of a number. Expect `home_links: ok`.

### Reviewing a branch in Home

After `gmake`, run `python3 tests/home-review.py --out /tmp/review` for
[a review](home.md#several-versions-of-one-project) of Anna's branch into
Main, with screenshots. [The fixture](../tests/fixtures/home_review.g) is
a project where both changed `weather.SCALE` and `notes.txt`. Anna saves
again once the review exists, which must not change it. One question is
answered before a restart. After it the note is edited in the result,
Main changes, the review compares again and Main gets the result. Anna's
newer save must still be outstanding.

`./run.sh incognito=1 _build/tests/home_relay.g.bin` checks what Home passes
on for the cells that review and run. Expect `home_relay: ok`.

### Playbit's workers in Home

`tools/build-app.sh tests.home_workers.main`, then
`./run.sh incognito=1 _build/tests/home_workers.g.bin` runs
[Home's keeper](home.md#hosted-workers) against a service in the same
program. It loses answers, connections and accounts at each step. Expect
`home_workers: ok`.

`python3 tests/home-restart.py` stops the keeper right after the service
took an ACQUIRE, and again after a LAUNCH, and boots the same store. The
worker must be released, and the outcome found without a second launch.

`python3 tests/home-hosted.py` presses through the page in Home against
the same service, and in a last boot builds the test in the guest.
`--out DIR` keeps the pictures.

`python3 tests/hosted-service.py` runs the keeper of two Homes against the
[hosting service](hosting.md) with local VMs. It needs what
`tests/firecracker/service.py` needs, and `--service` names another
checkout's.

`GARDEN_AP_FIXTURE=<peer> python3 tests/hosted-ap.py --host "$(ipconfig getifaddr en0)"`
puts Home, the AP client, garden-ap and that service together. It drops
the connection right after a launch and then changes the account. The
peer is garden-ap's [test peer](../ap/guest.md), which needs a route from
`playbit.host/1` to the socket in `GARDEN_TEST_SERVICES`. With `--socket PATH`
the service is one that runs already, such as one on
[another machine](hosting.md#reaching-it-from-an-access-point).

### Settling saves made apart in Home

After `gmake`, run `python3 tests/home-apart.py --out /tmp/apart` for
[files with several versions](home.md#several-versions-of-one-project) and
for saves that reach a closed branch. [The fixture](../tests/fixtures/home_apart.g)
writes the saves of four computers into journals of their own and brings
their records together while Home runs, which no peer connection does here.
Two texts, a file in a folder, a file that is no text and a drawing are each
settled by keeping one version or by a save in the text editor. A third
version arrives after the person chose, and that older choice must not
replace it. **Run** must stop at such a file while a constant names it, and
not at one that no program needs. With all of them settled the branch must
be read for a run and reviewed. After a restart the late saves must still be
reported, and no more once a branch has them.

### A project on an installed Garden

After `gmake`, run `python3 tests/home-project.py --out /tmp/project`. It
installs Garden on a disk of its own and then only presses and types in
Home. It makes a project, starts a branch, edits a function in it and in
Main, makes the branch's text larger with a control, and runs both versions
side by side. It opens a review with one
question, restarts Garden, answers, runs the result, finishes the review
and runs Main. The run is offscreen and stops at any fault.

With `--package _build/release/Garden.app`, the disk is the one that
Garden.app gives a person. Make it with `host/macos/package.sh`. Otherwise
the scenario builds this checkout's desktop on the disk first.
Home runs in the 2 GiB that Garden.app has. The disk lies outside the
checkout, as a normal profile does. One inside it gets no lasting build
key, and Garden then starts no program that it built.

### A G change through garden mcp graph alone

After `gmake` and `host/macos/package.sh`, run
`python3 tests/garden-alone.py`. It installs the packaged Garden outside
the checkout and boots it with no share, network or window. The rest goes
through one `garden mcp graph`. Its sandbox lets it start no other program,
use no network and read nothing of the checkout or the home folder.

It plants a bug in `std.text.wordy` on a ref of its own, and
`tests.ui_edit.main` must fault at that revision. A type error must be
reported, and a run with it must start nothing. With the definition restored, that test and
`tests.ui_fields.main` must exit with 0. Then it restarts Garden and runs both
revisions again, with the same source hashes and the same ends. No model
takes part.

This is the graph's part of [D0](system.md#d0-one-change-through-garden-alone).
A person or a script outside Garden still does these:

| Step | Why it is outside |
|---|---|
| Install Garden, and start it when it is halted | An agent can halt the Garden it is served from, but not start it. The test starts the packaged runner itself, since Garden.app always has a network and a window. |
| Hand the agent the design and the G primer | The graph holds `src/` and no docs. |
| Change a shader, font or other file under `src/` | The graph holds G alone, and a blob is loaded from the Mac's files. |
| Hand the change over for review | `export` writes to the Mac's files. The packaged graph also holds [generated G](source.md#c-content-leaves), which Git ignores. |

These an agent does in a roundabout way:

| Step | How |
|---|---|
| Read a change as text | `diff` names the definitions that differ, and `show` prints each side. |
| Read what a test printed | `garden_run` returns the end and the exit code. The text is in `garden_console`, among every other cell's. |
| Edit the comment of a namespace | `put` edits definitions. `replace-all` takes the comment with the text of the whole namespace. |

The agent also has the whole graph. A project conversation with one
branch, a grant to run it, edits on a second branch and a review request
are not in this test.

### Projects shared between two Gardens

After `gmake`, run `python3 tests/home-link.py --out /tmp/link`. Anna, Ben and Carol
have an installed Garden each, and `garden link` joins two at a time. Anna and Ben
pair, once with a **They Don't** first. Anna shares Weather and Ben opens it, and the
other way round with Clock. Diary, which she does not share, must not be named at his
end. Each edits a branch of the other's project and runs what the other wrote. Then
Carol is linked in Ben's place, and what Anna's Garden sends her may hold no name or
text. Both lose power after working apart, and must have each other's work when they
meet again. Nothing may pass either way while Anna has stopped sharing. At last Ben's
disk is replaced by an empty one. They pair again, and he finds his own old saves.

Home must ignore a press on Share or on the pairing page when the test makes it as an
agent. The person's presses come from an `input=` script. With one, the desktop on the
disk gets no vault, so Garden starts again with Home from the Mac and the same data.
The script is written before the page is there, so `WHERE` in the test has the places of
the buttons. If the page changes, the test says where they are now. The test unlocks
each vault as Garden.app does.

[`tests.home_link`](../src/tests/home_link.g) runs the link cells alone, with vaults and
a port of its own. It loses the last message of a pairing, changes bytes on the way,
makes many calls at once, ends a meeting to put another in its place, and has a vault
that is slow, keeps nothing or cannot forget. Two projects also send each other a large
save at once over a wire that stalls, and no transport may end or start over.

```sh
./run.sh incognito=1 _build/tests/home_link.g.bin
```

### Projects shared between two Macs

[`tests/home-two-macs.py`](../tests/home-two-macs.py) runs that scenario with
Anna's Garden on one Mac and Ben's on another, which a cable joins. **Use a
trusted cable only.** What goes over it is [sealed](pairing.md), but no human
cryptographer has reviewed that yet.

Put the same built checkout in one folder on both Macs. Run the test on a
Mac that can log in to both without a password. Give each login and its
address on the cable, from `ipconfig getifaddr bridge0`.

```sh
python3 tests/home-two-macs.py --root garden-two-macs --out /tmp/two \
    me@mac1.local=169.254.1.1 me@mac2.local=169.254.2.2
```

That Mac only says what to do next. After the scenario the link is held
still for 12 seconds while both make a branch. Then each Garden loses power
once while linked. At last the test saves small edits on one Mac and
times when an open Text Editor on the other shows them, both ways. `--measure`
shares a project and goes straight to that. For both Gardens on one Mac,
give it twice with the address 127.0.0.1.

### The pairing handshake

[`tests.pair`](../src/tests/pair.g) checks each message of two [handshakes](pairing.md)
against an [independent Go program](../tests/fixtures/pair/vectors.go). Then two cells
meet, and find each other again in new cells.
[`tests.pair_middle`](../src/tests/pair_middle.g) changes, repeats, cuts and swaps
messages, and tries to get two people to see the same symbols.

```sh
./run.sh incognito=1 _build/tests/pair.g.bin
./run.sh incognito=1 _build/tests/pair_middle.g.bin
```

After a change to the format, print the values again. This needs Go 1.26 and no packages.

```sh
GOTOOLCHAIN=local go run tests/fixtures/pair/vectors.go
```

### An agent in a project's branch

After `gmake`, run `python3 tests/home-agents.py --out /tmp/agents`. It
installs Garden as above, makes a project and a branch, and acts as the
[agent](home.md#agents-in-a-projects-branch) through `garden mcp project`,
the tools that the agent service gives one. No model runs. Before the
grant every request must be refused. Home must ignore Let Agents Edit when
the test presses it as an agent, with `garden input`, and when the agent
holds another button that leads a person's press there. The person's press
comes from an `input=` script. Garden starts again for it, and the page has
25 seconds to be on screen. Then Garden starts as usual. The test reads
`app.g`, has a stale save refused, saves over the person's newer one in
an open Text Editor, and moves files of one piece and of 4 MiB. It
reads a long file in parts and changes pieces of it, and an edit whose old
text is not there exactly once must save nothing. The
grant must outlive a rename and a restart, and end with Stop Agents and
with the branch.

`tests/home-views.py` runs [the checks of the grant
alone](../tests/fixtures/home_agents.g).

`python3 tests/home-tests.py --out /tmp/tests` goes on to the
[second permission](home.md#agents-in-a-projects-branch). It takes about
eight minutes, since Garden starts anew for each press of a person's. Editing
alone must run nothing. Then small programs pass, print something else, crash,
print too much and do not build. Files in another layout than `lang fmt`
writes must be named without changing a result, until they are saved in it.
The agent asks for that layout and saves it with its own tools, and the bytes
must be those of `lang fmt` for the same files. A save during a run must leave
its result with the revision that was run. The agent, the owner, the clock and
the end of the permission each stop a program that never ends. A run whose
Home ended must be lost, and a new branch of the same name must have no
permission.

### Two agents at once

`python3 tests/home-pair.py --out /tmp/pair` runs the
[agent service](m6.md#concurrent-project-conversations) with two turns at once,
with stand-ins for Claude Code and Codex that the test tells what to do. No
model runs.
It installs Garden and gives the permissions for three branches, and then runs
four parts side by side, each on its own copy of that disk, in about four
minutes:

- `pair`: each agent must be refused at every tool with the other's
  conversation, though both branches are open to agents. One then stays
  silent while the other tests, asks the person something and goes on. Tests
  of the same name keep their own results and budgets. Both save a long file
  at once.
- `stops`: **Stop** during a test, with one more request on its way, and
  **Stop Agents** on the other branch. What comes late must be refused, by the
  turn's file and by Home itself. A request that outlives its agent holds the
  next turn back.
- `ends`: the service is killed, the stand-in crashes and Garden halts in the
  middle of a turn. Only a turn that had changed nothing may run again.
- `mixed`: one branch is given to Codex while Claude Code works in it. That
  must end the turn and both permissions. Then the two work at once, each
  refused at the other's conversation. Codex that is signed out, that has a tool
  Garden does not know or that runs a command must be said in the conversation,
  and nobody may answer in its place.

`--granted <dir>`, outside the repository, keeps the disk with the permissions
for the next run. `--part` runs one part.

### Garden's own tree as a project

After `gmake`, run `python3 tests/home-tree.py --out /tmp/tree`. It takes
about four minutes and 1 GB of disk. It installs Garden as above and
[imports](home.md#agents-in-a-projects-branch) the tracked files of `HEAD`
with `garden project import`. Before that a link, an empty folder and `.git`
must each be refused by name, with no project made. Two branches then change
the same source and document in different ways, and one also an asset. Garden
is powered off and starts with no network. Each branch is exported and
compared with the Mac's files byte for byte. A revision from before a later
save must still come back exactly, and one of another branch must be refused.
A test of the imported tree must name no file as one that `lang fmt` would
change, and must name the one that is then saved in another layout. The agent
puts that one and the longest G file in the standard layout again. The test
prints [how long each step took](measurements/project-import.md).

[A review](home.md#several-versions-of-one-project) then puts each branch into
Main, [with its times](measurements/project-review-tree.md). The second has to
settle the document that both changed. Main, exported through a new branch,
must have what the two reviews decided.

Two small projects are then built. One has the shape of Garden's tree
([garden_project](../tests/fixtures/garden_project)), and one has 1,100 notes
beside its program. The first then goes through a review of a definition, an
asset and a document. A project of notes alone goes through a review. At the end
two imports into one project start together, and Main must show the files of
one of them alone.

### Send a Garden revision to Git

The integration owner does this in one checkout of the upstream repository,
with ordinary Git and `gh`. An agent needs neither. [Plan](source_plan.md#develop-garden-as-a-project)

```mermaid
flowchart LR
  C["Commit 4b275fb"] -->|seed| D["Directory"]
  D -->|import once| R0["Garden revision R0"]
  R0 -->|edit, run, review| R1["Garden revision R1"]
  R0 -->|export| B["before/"]
  R1 -->|export| A["after/"]
  B --> P["propose"]
  A --> P
  C --> P
  P --> F["Branch fix, one commit on 4b275fb"]
```

Seed the base and import it once. The import prints Main's revision, `$R0`:

```sh
tools/garden-git.py seed 4b275fb /tmp/garden-4b275fb
garden project import Garden /tmp/garden-4b275fb
```

When an agent has [asked for a review](home.md#agents-in-a-projects-branch),
read the request with the `garden_thread_tests` tool of `garden mcp`. **Stop
Agents** and a finished review both end it, so read it before either. Its
`review` has the `revision` that was tested, `$R1`, the `base`, which must be
`$R0`, and the `message`. With the branch's thread, here 2:

```sh
garden thread export 2 before $R0
garden thread export 2 after $R1
tools/garden-git.py propose --base 4b275fb --revision $R1 \
  --message message.txt --branch fix before after
git show fix
git push origin fix
```

`message.txt` has the request's message. Home can now [finish review of
Garden's tree](measurements/project-review-tree.md). These commands export
the proposed branch. If review produces different bytes, check and test
the actual candidate before publishing. Inspect `fix` before pushing.

- A directory holds each path's exact Git bytes as an ordinary file, and a
  symlink as a file with its target. No filter converts them. The tool
  follows no link.
- `after` is committed as it is. Nothing in a directory says which revision
  it came from or that it is whole, so take it from an export that finished,
  and read the `A`, `M` and `D` lines before you push.
- G files are not put in the standard layout. When a reviewed one is not in
  it, the next `gmake` in a checkout of the commit rewrites that file. Put it
  in the layout in Garden, then review and run that revision. A change made
  after the review is not what was reviewed.
- `before` must be the base commit byte for byte. A revision that started
  from another commit is refused, since its difference would take back what
  upstream did in between.
- A path keeps its mode from the base. A new one is `100644`. State another
  with `--mode 100755:PATH`. This is required for new paths when an
  executable or symlink is gone, as after a rename, and for a new file that
  starts with `#!`.
- Links, pipes, empty folders, `.git`, names that are not UTF-8 and
  submodules are refused by name. So is a seed that the disk cannot hold,
  such as two names that differ in case on a Mac.
- A new symlink target is the plain relative path of a file or folder in
  the tree, such as `../src/a.g`. A target that is itself a symlink is
  refused.
- The new branch appears last, with the whole commit. After an interruption
  run the same command again. It returns the commit it already made and
  never replaces another. The checkout, its index and other branches stay
  as they are. Nothing is pushed.

`git format-patch -1 --binary fix` gives the change as a patch.

If upstream moved, the proposal keeps its commit. Merge it for review:

```sh
tools/garden-git.py merge fix origin/main candidate
```

When the merged tree is the one that was reviewed, it says so. Otherwise it
writes the merged files to `candidate` and commits nothing. Then:

1. Note the commit that `merge` prints as `base`. Use it below, since
   `origin/main` moves with the next fetch and a candidate proposed on a
   later commit would take back what came between.
2. Seed that commit and bring it into the project as the new base.
3. Import `candidate` on a Garden branch. Review and run that revision.
4. `propose` it on that commit, with the new base as `before`, a new
   `--branch` and the `--mode` options that `merge` printed.

Git does this merge, with the merge attributes and settings of the checkout.
When it finds a conflict the tool names the files. Seed the newer commit and
[settle them in Garden](#reviewing-a-branch-in-home).

`python3 tests/garden-git.py` takes 20 seconds. It checks each rule in
temporary repositories, kills the tool before and after every call to Git,
and takes this checkout's own tree through a round trip to the same tree ID.

### Editing a supplied text file

After `gmake`, open Weather station’s icon as text in a disposable Garden.

```sh
./run.sh incognito=1 display=960x640 background=1 compositor=0 gpu=1 \
  prog0=/garden/_build/programs/sys/text_editor.g.bin \
  _build/apps/compositor.g.bin _build/apps/gpu.g.bin _build/tests/text_editor/window.g.bin
```

Click the text and change `#f80` to `#08f`. Use **Save** or Command-S.
The editor follows the same file through a rename. **Check** retries a
failed read. A newer revision replaces a clean field. With a draft,
compare the new contents and choose **Discard draft**
or **Keep draft**. Keeping the draft still requires Save and checks the
revision you compared. A deleted file needs a fresh grant even when someone
reuses the name. Closing a dirty window asks before discarding. Copy, cut
and paste stay within this window.

The [supplier](../src/tests/text_editor/window.g) creates the file and passes
two sessions rooted there, its filesystem and file IDs, a display name, the
scene connection and a channel for what it asks of the editor to
[`sys.text_editor.main`](../src/sys/text_editor.g). The filesystem grant
also covers descendants. Only supply a file whose subtree may be shared.
One session handles reads and conditional writes. A second, read-only
session waits from the last observed revision, including when the editor
rejects its contents. If a remote revision arrives before its bytes,
use **Check** to retry those bytes. A later revision can still wake
the editor. Only the UI task updates the field. Closing the
editor releases both sessions.

The same channel can bring the editor a Channel to a
[language model](llm_plan.md#6-any-program-can-use-a-model). Select text and
choose **Rewrite...** to say what should change. The new text shows below
the file as it is written. You can edit it before **Replace**, which one undo
takes back. Without a model the button does not show.

The editor accepts one body of up to 4096 bytes of UTF-8 field text with
tabs and LF. It refuses aliases, binary data, CRLF and oversized files. A
file with several saved versions opens with the one that its supplier
passes, and a save replaces the versions that were there then. A successful
save means the synchronous close succeeded. After disconnection reopen to
check the outcome.

Run the [two-program test](../src/tests/text_editor.g) without a display.

```sh
./run.sh incognito=1 fs=0 fsclient=1 fsids=5200-5250 \
  prog0=/garden/_build/tests/text_editor/guest.g.bin \
  _build/apps/fs.g.bin _build/tests/text_editor.g.bin
```

It checks scope, the exact SVG bytes, conflicting writes on either side of
comparison, malformed settings and repair, pinned reads, rename, deletion
and recreation. The settings sample belongs to the test. The editor has
no document-specific parser.

To exercise [Home’s starter](../src/sys/home/launch/starter.g) and the
editor together, run the [launch test](../src/tests/text_editor/launch.g).
It supplies the scene handshake and writes an unsupported file followed
by valid text. Without a manual refresh, the editor appends a character
to the repaired contents. The supplier requests close with input queued
and saves with Command-S.
The supplier checks the bytes before and after closing.

```sh
./run.sh incognito=1 fs=0 fsclient=1 fsids=5200-5250 \
  prog0=/garden/_build/programs/sys/home/launch/starter.g.bin \
  prog1=/garden/_build/programs/sys/text_editor.g.bin \
  _build/apps/fs.g.bin _build/tests/text_editor/launch.g.bin
```

### Rewriting a passage with the model

After `gmake` and `tools/build-app.sh tests.text_editor.model.main`,
`python3 -B tests/editor-rewrite.py` opens Home's Clock document in the text
editor while a thread of Home's waits for the same model. That
[script](../src/tests/text_editor/model.g) plays the model behind the llm
cell's own queue, so it takes no weights. The editor says that one answer is
ahead, then shows the new text. The test replaces, undoes and saves it, has
answers fail, stops one, and closes the editor while it queues. The thread
must have its whole answer both times. `--out` keeps screenshots.

`tools/build-app.sh tests.text_editor.rewrite.main`, then
`./run.sh incognito=1 _build/tests/text_editor/rewrite.g.bin`, checks what
the editor [offers for an answer](../src/tests/text_editor/rewrite.g): its
outer space, a code fence and the length limit.

With the [weights](llm_plan.md#trying-it) and `src/` in the store
`llmstore`, this boots the desktop's Home with the G model. Choose
**Settings...**, **Date & Time**, an offset and **Edit as Text**.

```sh
_build/garden boot -n llmstore service=0 home=0 gateway=1 source=2 gpu=3 clipboard=4 fs=5 llm=6 \
  _build/programs/sys/home/drawings.g.bin _build/apps/gateway.g.bin _build/apps/source.bin \
  _build/apps/gpu.g.bin _build/apps/clipboard.g.bin _build/apps/fs.g.bin _build/apps/llm.g.bin
```

### Constants in the text editor

After `gmake full`, `python3 -B tests/editor-controls.py` opens a G file in the
text editor with a [supplier](../src/tests/text_editor/source.g) in Home's
place. It changes a number with a control and in the text, saves, and gets
another person's version right after. At the end it begins from a version
that a person chose. `--out` keeps screenshots.
[A project on an installed Garden](#a-project-on-an-installed-garden) does
the same through Home, where the check is built on demand.

### Changing a program's constants

[An example](../src/tests/source_controls.g) edits a small reader's font
size, line height and margin [with controls](source.md#changing-constants-with-controls)
and as text, and runs the result beside them. After `gmake full`:

```sh
python3 -B tests/source-controls.py --out _build/source-controls
python3 -B tests/source-controls.py --time 40
```

The first command drives the window through the agent port. It presses
**+**, types over the definition, restores it, replaces an expression,
and leaves source that does not parse, a name that does not resolve and a
removed definition. Then it saves over a newer file and takes an update
that changes the same constant. `--out` keeps a screenshot of each state.
`--time` measures a press and a draft instead.

The test imports the parts of `src` that it needs, so Source also builds
the constant check with Garden's own compiler.

### Sketch with two local views

Start the [collaboration fixture](../src/tests/sketch_demo.g) to draw
on the same paper from two cells. This session keeps its history in
memory until the session ends.

```sh
./run.sh incognito=1 display=1280x800 background=1 compositor=0 gpu=1 \
  prog0=/garden/_build/tests/sketch_demo/viewer.g.bin \
  _build/tests/sketch_demo.g.bin _build/apps/gpu.g.bin
```

Draw on Mira's paper. Choose **Join as Leo**. With both tiles open,
try these actions on either side.

- **Pause** takes that view offline. Keep drawing in the remaining
  tile. **Resume** opens the missing view with the entire drawing
  and a fresh pen.
- **Close** during the pause cancels the pending return. **End outage**
  then leaves the view closed. Choose **Join** to open it explicitly.
- **Replace** starts a new copy immediately. **Leave** closes the
  tile until someone chooses **Join**.

To end this run, choose **Quit Garden** or press Control-C in the terminal.
Closing the window alone can leave the VM running.

```mermaid
sequenceDiagram
  participant M as Mira
  participant O as Session owner
  participant D as Drawing service
  participant L as Leo
  M->>O: Request pause
  O->>M: Approve while Leo stays
  M->>O: View exits
  O->>O: Retire Mira's scene
  L->>D: Add a line
  D-->>L: Ordered strokes
  alt Mira still wants a view
    O->>M: Fresh scene and subscription
    D-->>M: History, then live strokes
  else Closed during the gap
    O->>O: Leave Mira closed
  end
```

The session owner holds the drawing service and both optional view
Cells. It approves a departure only while the other view is staying,
so simultaneous requests leave a way to resume. It waits for the Cell
result before retiring that scene. Each
[client](../src/tests/sketch_demo/viewer.g) receives its own window,
subscription and controls in one record. It uses the same
[view](../src/sketch/client.g) as the private sheet. Both paint only
the ordered segments the [service](../src/sketch/drawing.g) returns.
Each subscription starts at zero. One cursor advances on each batch through
history and live edits alike. The first batch shorter than 256 segments
lets the client show its first frame. This includes an empty batch for
a blank page or an exact multiple of 256. A stalled reader holds at most
one queued batch. At 65,536 segments the page says **Page full** and
stays available for reading.

Run `python3 tests/sketch.py --out /tmp/sketch` to keep the screenshots.
The [stream test](../src/tests/sketch_stream.g) races two writers while
one reader stalls, checks the order at both readers and fills the page.
The [offscreen run](../tests/sketch.py) starts two independent sheets
through the CLI, resizes them, draws and replaces one. It also checks
the shared paper pixel for pixel across joins, outages and repeated
replacement. A [second entry](../src/tests/sketch_refusal.g) selects
an unavailable revision for **Replace**. **Retry** starts the installed
viewer after the other client has continued drawing.

### Sketch on independent displays

Run `python3 tests/reopen.py` after `gmake full`. The [G first cell](../src/tests/reopen.g)
runs on a private disk in one VM. Alice uses the compositor on the memory
Display. Bob uses a [scene worker](../src/std/scene/worker.g) with a
separate GPU stream and a 512 × 512 framebuffer. The test supplies pen
samples in paper coordinates. Each client waits for FRAME before reporting
the paper it showed.

Expect two deliberate display faults. After the first, Bob finishes a
line before Alice can get a new display. Her first paper must match his
with the pen lifted. The harness compares all 262,144 displayed pixels
with Bob's framebuffer. His held stroke continues on both views while
a move from Alice's old pen leaves no mark. A close during the second
outage cancels her return.
A separate window reopens its committed visit count on all three displays
and refuses a concurrent writer. The same counter and local clipboard
answer throughout. The final line from the first cell is `reopen: ok`.

### Bedrock conformance and proofs

The ordinary build and fuzzer run without Lean. For the two optional
targets, use the Lean version in [the pin](../bedrock/spec/lean-toolchain).
With Elan, run `elan toolchain install "$(cat bedrock/spec/lean-toolchain)"`
from the repository root. The targets run Lean from `bedrock/spec/`.

```sh
gmake prove
gmake conform
gmake conform INPUT=_build/fuzz/ring/seed-1  # after gmake fuzz
```

`prove` checks attenuation and transitivity of the [clone rights
rule](../bedrock/spec/Clone.lean). `conform` replays all 32 seeds once or the
single file named by `INPUT` (up to 1 MiB). The harness writes each
`CAP_CLONE` rights check after lookup and before reservation to
`_build/clone.trace`. Each line gives the seed (0 for a file), byte
position, object kind, source mask, requested mask and core decision
(1 allows). Lean stops on a mismatch and reports the inputs. Other
operations run in the harness without a Lean comparison.

For [Track C](bedrock_plan.md#a-freestanding-rights-check), run
`python3 -Bu tests/compiler/bedrock.py` after `gmake full` on the Mac with
the same Lean version. It runs `gmake conform`, builds the isolated
[capability trials through all three discard passes](bedrock_plan.md#discard-unbinding-and-pair-teardown-together)
and runs each alone under Linux. To repeat just the comparisons and
timings without a compiler or Garden instance, run

```sh
_build/vzrun _build/linux/Image _build/native/bedrock/clone.cpio 'console=hvc0 quiet' 512 1 timeout=30
_build/vzrun _build/linux/Image _build/native/bedrock/lookup.cpio 'console=hvc0 quiet' 512 1 timeout=30
_build/vzrun _build/linux/Image _build/native/bedrock/clone_check.cpio 'console=hvc0 quiet' 512 1 timeout=30
_build/vzrun _build/linux/Image _build/native/bedrock/reserve.cpio 'console=hvc0 quiet' 512 1 timeout=30
_build/vzrun _build/linux/Image _build/native/bedrock/release.cpio 'console=hvc0 quiet' 512 1 timeout=30
_build/vzrun _build/linux/Image _build/native/bedrock/discard.cpio 'console=hvc0 quiet' 512 1 timeout=30
_build/vzrun _build/linux/Image _build/native/bedrock/reach.cpio 'console=hvc0 quiet' 512 1 timeout=30
_build/vzrun _build/linux/Image _build/native/bedrock/unbind.cpio 'console=hvc0 quiet' 512 1 timeout=30
```

Look for `Space SNAPSHOT: 0 with bit 63: -6`, `clone comparison passed`
and `lookup comparison passed`. Lookup checks all 65,536 indices at
bounds 0, 128 and 65,536, plus directed cases including stale and
dormant handles. Its timer includes the shell and both G decisions.

The combined trial prints counts for allowed requests, denied rights and
stale handles, then `clone_check comparison passed` after the timings.
It checks a valid and a stale handle for each row of the rights trace
and times the valid handles. The two tick columns cover the same calls,
with first runner alternating.

The fourth trial checks the reservation decision at every table size,
then compares the resulting slots, receiver records, charges and refusal
counters with the fixture. Look for separate timings for a free slot
(`free`), machine memory refusal (`room`) and one step of table growth
(`grow`). The same executable continues through Space admission. It
checks exact fits, payer and parent shortfalls, a busy stack owner,
Memory clones that skip the check and retries after growth. Look for
`admit` (exact fit), `short` (payer one byte short) and `grown_short`
(parent one byte short after growth).

The `snapshot` and `memory` groups time complete clones.
Each runner fills 32,766 slots, checking each handle and comparing
the final state with an independent prediction. The trial also checks
generation wrap, Channel counts and the receiver record, a Space READ
charge, refusal after two charges and a checked counter overflow in the
private G record.

The last two groups in this trial, `drop_snapshot` and `drop_memory`,
drop 32,766 clones in index order. The fixture checks the reversed free
list, remaining source and share counts. Directed cases cover a stale
handle before and after reuse, dormant reservations, last writers and
Channel close signals. Look for `reserve comparison passed` after all
ten groups.

The fifth trial compares final object release, including a held peer,
two endpoints in one bitmap word or across words, entry reuse, pooled
Memory clearing and a deferred unmap request. A short reservation on
the second endpoint must leave both entries intact. The same executable
checks the final mailbox worklist, including entries already cleared
with their peers. Look for `space` (16,384 Space entries), `pair` (8,192
two-way Channel pairs), then `both` (both endpoints listed for every
pair) and `held` (one listed and its peer held for each pair), followed
by `release comparison passed`.

The sixth trial compares the order of mailbox effects and the resulting
queues, records, holds and charges. It checks wraparound, previously
listed cycles, pending sends, loan return requests and rejected steps.
It also runs reachability through discard with earlier work on the
stack, repeated walks and malformed candidates. Look for `buffered`
and `cascade` (8,192 messages each), then `orphan` and `kept` (one
512-endpoint cycle without and with a dormant receiver).
`retire` and `retain` run discard, unbinding and pair teardown over
120 queues and two blob tables. The first frees every pair, the
second keeps each pair through an outside SEND. `sweep` and
`mixed` start with reachability and check the candidates after all
three passes. The first frees a 120-queue cycle. The second keeps
60 reachable queues and one discarded pair with an outside sender.
`drop_chain` drops the last RECV and drains all 120 queues.
`drop_mixed` drops both directions, drains 60 queues and keeps the
rest through a dormant receiver. Both start with a handle and end
after pair teardown. The trial also checks refusals with earlier work
pending, a charged Space drop and a table drop with no queue to drain.
[Two cases](bedrock_plan.md#clone-through-pair-teardown) clone
a duplex endpoint, drop the source and then drop the returned handle.
In `clone_chain`, the RECV clone keeps all queues until the second drop.
In `clone_mixed`, the SEND clone keeps the first pair while the first
drop drains 60 queues. The second drop releases that pair.

For each [bounded stream](bedrock_plan.md#bounded-clone-and-drop-streams)
the harness times 64 requests and reports ns per request. `stream_channel`
reuses a slot, chains two clones, retries a stale handle and drains
120 queues on the final drop. `stream_space` exercises snapshot charges,
denied rights, stale drops and references to zero or failed results.
The trial compares all 64 prefixes of each stream outside the timer.
Look for `discard comparison passed`.

The seventh trial checks marks, discovery order, discard candidates
and unchanged input against `reach_unreached`. Cases include a dormant
receiver, a wrapped FIFO, repeated grants, full queues and malformed
private inputs. Look for `cycle` and `rooted`, each timing one walk of
the same 4,096 endpoints, then `reach comparison passed`.

The eighth trial checks blob table refunds, hold release order, list
reuse, the last SEND on a pager and malformed private inputs. Look for
`single` and `full`, each timing 96 paid lists with one and 60 holds
per list respectively, then `unbind comparison passed`.

The [conformance workflow](../.github/workflows/conform.yml) runs
`gmake conform` on pull requests and pushes to `main` that change the
ring test's sources or headers, the Lean model or toolchain pin, the
Makefile or the workflow itself. Keep its path filters in sync with
the prerequisites of `_build/ringtest` in the Makefile.

### Frequently changing GUI text

`text_feed` updates two columns of build activity and test results through
the same Latin UI kit, scene ring and desktop compositor as Home. The 48
rows receive new timestamps, messages and timings every frame. They reuse
Inter at weights 400 and 650. The emphasized rows change every 24 frames.
The two column headings stay in the UI kit’s shaped-run cache.

```sh
./run.sh display=800x600 background=1 incognito=1 compositor=0 gpu=2 \
  _build/apps/compositor.g.bin _build/tests/text_feed.g.bin _build/apps/gpu.g.bin
./run.sh incognito=1 compositor=0 gpu=2 input=tests/text_feed-scale.input frames=81 \
  _build/apps/compositor.g.bin _build/tests/text_feed.g.bin _build/apps/gpu.g.bin
```

The client warms up for eight frames and measures 72. It reports the
number of changed lines, positioned glyphs and scene puts, the time spent
building the kit description and submitting a client frame, and the time
through the compositor’s acknowledgement. The second run replays the
desktop’s zoom shortcuts to change the text from 14 to 21 physical pixels
and back. Omit `input=` and `frames=` for fixed-scale offscreen timings.
[GUI and wave measurements](measurements/changing-text.md)

### Animated variable text

`tests.text_wave.main` runs a six-second loop. Each letter in “Waveform”
has its own Inter weight. The smaller lines shape `AV -> x́́ ½` as
single-weight spans so the pair, arrow ligature and stacked marks keep
their OpenType positioning. Space toggles between one specimen and a
four-by-four sheet with a different wave phase in every tile. Escape exits.

```sh
./run.sh display=800x600 background=1 incognito=1 compositor=0 gpu=1 \
  _build/tests/text_wave.g.bin _build/apps/gpu.g.bin
./run.sh incognito=1 compositor=0 gpu=1 frames=74 \
  _build/tests/text_wave.g.bin _build/apps/gpu.g.bin
```

The second command uses the real GPU offscreen. After preparing the outline
atlas it warms up each workload, times 120 fixed phases, then reads back the
one-specimen loop. The first 72 frames in `_build/frames/` play at 12 fps.
Frame 73 repeats the opening and frame 74 shows the dense sheet at the
same phase. Omit `frames=74` to skip saving PNGs. The cell checks for
visible ink at both densities and identical loop endpoints. At one quarter
and three quarters of the cycle, it also checks the first two letters’
placed outlines. The W reaches opposite weight extremes while the next
letter is at a different weight.
Compare the mean shaping and placement time and the mean frame time through
GPU queue completion at each load. [Benchmark measurements](measurements/text_wave.md)

### World-space text and depth

The EXIT room takes the display-owner slot and connects directly to WebGPU.
W/S move forward and back, A/D strafe, Q/E turn, and Space slides the door.
Walk through the opening to finish. R resets the room and Escape exits.

```sh
./run.sh display=800x600 background=1 incognito=1 compositor=0 gpu=1 \
  _build/tests/world_text.g.bin _build/apps/gpu.g.bin
./run.sh display=800x600 background=1 incognito=1 timeout=120 compositor=0 gpu=1 input=tests/world_text.input \
  _build/tests/world_text.g.bin _build/apps/gpu.g.bin
./run.sh incognito=1 compositor=0 gpu=1 frames=2 \
  _build/tests/world_text.g.bin _build/apps/gpu.g.bin
```

The second command plays through the door. The third reads the game's
own color texture at fixed camera and door positions. It checks projected
ink bounds and door parallax, reads exposed ink, covered ink and clear
parts of the glyph quad, and compares the entire image with the draw order reversed.
The two display frames in `_build/frames/` show the sign exposed and
partly covered. The sign uses nominal advances and default quadratic outlines
from Inter Variable. The game owns the mesh, camera, depth attachment and
surface. Both the game and the UI kit use `std.outline` for curve preparation
and fragment coverage.

Run `./run.sh _build/tests/text.g.bin` for the console-only font cases and
`./run.sh gpu=0 _build/apps/gpu.g.bin _build/tests/canvas.g.bin` for the
transparent-target icon samples. For the displayed 11-unit label and both
icon sizes, follow the compositor client recipe in `src/tests/ui_assets.g`.

For the Latin shaper and Home composer, use HarfBuzz's host `hb-shape` and
the same subset embedded in Garden. The Home check boots its own incognito
instance, exercises the real clipboard and input path, checks the presented
placements and pixels at two widths, and writes PNGs to the output directory.

```sh
./run.sh incognito=1 _build/tests/text.g.bin > /tmp/garden-text.log
python3 tests/text_shape.py /tmp/garden-text.log
./run.sh incognito=1 _build/tests/latin_field.g.bin
python3 tests/home-latin.py /tmp/garden-latin
```

For the weight axis, compare the guest’s outline points and placements at
100, 122, 175, 250, 310, 400, 550 and 900 with FontTools 4.58.5 and HarfBuzz.
The canvas test draws three weights at two sizes from one bind group. It
checks that pending quads keep their pixels across both the per-glyph weight
limit and atlas wraparound, and that a change of the whole alphabet's weight
fits in one submission. The panel test opens the
sign-in dialog over a history with thousands of lines. Its emoji cases need
the color font from an [offline origin](#installed-ranges-with-an-offline-origin):
place [the original](../tests/noto/README.md#run) at `_build/noto/Noto-COLRv1.ttf`,
from which the last recipe builds the origin. With a filesystem that has no origin,
the test stops with `no color font`.
The panel test ends with `a trial and its private base are both visible` and
`cell 0: exit 0`. `run.sh` returns 0 even when a cell faults, so read both. The Home check above
verifies reflow and caret ink, compares mixed Inter and Noto runs to HarfBuzz,
checks the colors of Sweden and Ecuador’s flags, and moves and deletes by grapheme. The
[two-font renderer test](../tests/noto/README.md#runtime-cache) reads back
GPU pixels and checks glyph reuse across sizes.

```sh
./run.sh incognito=1 _build/tests/weight.g.bin > /tmp/garden-weight.log
python3 tests/text_weight.py /tmp/garden-weight.log
./run.sh incognito=1 gpu=0 _build/apps/gpu.g.bin _build/tests/canvas.g.bin
tools/build-app.sh tests.home_panel.main
python3 tests/installed-blobs/build.py _build/installed-blobs _build/noto/Noto-COLRv1.ttf
./run.sh incognito=1 fs=1 fsclient=2 _build/tests/home_panel.g.bin \
    _build/installed-blobs/fs.g.bin _build/installed-blobs/done.bin
```

The QUIC harness needs Go 1.26 on the host and downloads the versions in
its module lockfile. It starts quic-go on an ephemeral IPv4 port, builds
the test caller with the address and a fresh test CA, and boots the two
cells with a disposable store. The server keeps both private keys in
memory. By default the peer binds the IPv4 address of en0. Specify
`QUIC_HOST=<local IPv4 address>` for a different interface the VM can
reach. Choose `QUIC_PROVIDER=<binary path within the repository>` to run
the same caller contract against another build. Repeated echo boots share one
locally administered Ethernet address derived from the checkout path, so
they reuse their DHCP lease. Supply `QUIC_MAC=<address>` to select a test
VM identity, and use distinct addresses for concurrent VMs. For manual
QUIC boots, `./run.sh quic=0 quic_client=1 mac=<address> ...` applies
that address to the NAT device.

```sh
python3 tests/quic/offline-home.py
gmake quic-echo QUIC_CASE=echo
gmake quic-echo
```

The full run checks C and G callers, a connection and a name lookup made
while the guest's network is held back past their five seconds
([fixture](../tests/network/hold-link.c)),
a P-256 chain with a cross-signed root,
a P-384 chain, Ed25519 certificates,
rejection of an untrusted issuer, a wrong DNS name, a CN-only leaf, a partial
wildcard and an expired leaf,
Retry address validation, loss of an Initial and an application datagram, and
reordering with duplication during a bulk transfer. It blocks reads at
each end in turn, checks another stream can progress, exercises incoming
streams and both directions of reset, checks an orderly peer close and a stateless reset,
and exits the caller with live capabilities. In the `implicit` case the peer
opens server streams 1 and 5 and sends on 5 first. The caller accepts both
and writes to 1 before the host sends any data on it. The `capacity` case
opens 1, 5, 12 and all 32 streams, holds every connection beside them, echoes
on one while 31 go unread, and loses the connection with data still unread.
The bulk case times 256 KiB
of verified echo from WRITE through the peer's FIN. Each case gets 60
seconds. Both peers must pass and the console log stays under `_build/`.
[Version pins](../tests/quic/peer/go.mod)

`gmake test-host` runs the host-side compiler, graph, numeric, schema and store
tests. [Compiler test inputs](../lang/test.sh) · [Store model tests](../lib/test/) ·
[Current measurements and their methods](measurements/README.md)

## Local file service

On an Apple silicon Garden build host run the acceptance test from the repository root.

```sh
gmake
gmake _build/storeverify
python3 tests/fs-local.py
```

The harness creates disposable disks and starts G clients on Garden. It
stops the running filesystem cell through the gateway, cuts VM power after
a synchronous close, boots stored roots with and without the service, boots a payload-only client, forks a stopped disk and
checks births on disconnected writable copies. A separate 256 MiB disk
fills during replacement and reboots to check the last complete revision. A damaged copy verifies that the archive can refuse admission while init remains available. Replacing the service retries slot pressure for five seconds. If no slot becomes available, init closes the filesystem root and continues serving the other roles.

Run `./run.sh incognito=1 _build/tests/fs_session.g.bin` after a change to
a request in `std.fs`. A [stand-in for the service](../src/tests/fs_session.g)
answers when told to, in the same cell and then in another. The test holds
a session through both parts of a long path, cancels a wait, loses a reply
and lets a request find the service gone.

Run `python3 tests/source-review.py` to [compare two revisions](source.md#reviewing-two-revisions).
A test gateway gives the Source cell Weather 100, A3 and B2. It checks the
plan, the question about the scale, a decision that lapses when the
candidate changes, and candidates that do not check or parse. One project
shows every kind of item a review can list. The machine has
2,048 MiB. After the reviews the test imports `src/` and builds a program,
which needs the memory that they used.

Four more starts share a disk. Two computers hold the same project and
meet through its records alone. The first plans a review of B2 on a
candidate branch and loses power. The second finds the same questions,
settles them, is refused because Main moved, compares again and
publishes. Main then follows both sides, also after a second review that
keeps its own bytes. The last start has no filesystem and launches the
reviewed program by hash with Ben's edited icon. No Mac directory is read.

Run `python3 tests/review-run.py` for
[running a result before it is published](m6.md#running-files-that-home-sends).
A test program in Home's place reviews Ben's work through the shipped
gateway, Source and init. It runs the result, edits the candidate, runs the
same bytes again and then the edited ones, also as a selection of two
pieces. Main as it is runs beside them. A program whose own code does not
check cannot run. Source's main, sessions, installed roots and pins stay
as they were, and what Home may not ask for is refused.

[Another program](../src/tests/review_apart.g) tells what can go wrong as
a list of acts: people who save meanwhile or remove a file, a change that
a save dropped, questions given to one side, an older copy of the record,
power lost between two saves, a candidate from another computer and inputs
that cannot be compared. It writes the other computer's files itself.
[A second list](../src/tests/review_joins.g) has what only a join still
knows, a file renamed while a plan is being written and a Main that cannot
be planned. [A third](../src/tests/review_long.g) has more joins than a
review can keep, and goes on in a new review.

Run `python3 -B tests/review-gardens.py` to begin a review on one Garden and
finish it on another. Each has a disk of its own, and Ben's starts empty. A
stand-in for Home mounts the project on its own records and links it over the
peer port that `peer=` gives it. Only that link carries anything between the
two. Anna plans the review, and it reaches Ben. Both are cut. While they are
apart Ben answers the questions and Main moves on Anna's side. When they meet
again Ben is refused, compares once more and publishes. Reopened without a link,
both disks show the same Main, the same files and the same finished review.

Run `python3 tests/saved-program.py` for [Spaces step 1](spaces.md#implementation-plan).
Three boots use one disposable disk and no NIC. Install two Source pins,
save one as `Programs/Game`, rename it and reuse its path for the other.
Remove the original function from the current tree. On the last boot,
launch by the saved FileRef, inspect the app's grants and check that
deleting the file leaves the Source pin installed. The test also checks
a colliding File ID on another mount, scope, aliases, a concurrent edit,
invalid records and an absent pin.

The [training caller](../src/tests/fs_training.g) gives a separately built
[trainer](../src/tests/fs_trainer.g) a snapshot of its input and a
writable output subtree. The caller replaces a grandchild before the
trainer opens it. The trainer still averages the original four samples,
stores its model and copies the original samples to output. It attempts mutations
through the input session. A second boot reopens the input read-only
and checks both files and the absence of receipts for refused writes.

The copy guests use pinned source handles, fresh and occupied destination
bindings, deep and shallow modes, scoped aliases and verified backlinks.
Two filesystem cells with colliding numeric File IDs also exchange a subtree
through separate sessions. A boot fixture provisions both with init's local
copy key. The cross-mount fixtures run with 2.5 GiB of guest RAM. Their
parent and child share one slot's RAM budget. Each binary has about 131 MiB of BSS.
The other local filesystem fixtures run with 2 GiB. The cancellation guest
repeatedly stops a copy during export and checks that the destination
reservation was released. Three power
cuts cover staging, a committed import with its reply
lost, and a reused destination name. Remount compares the complete subtree,
its backlinks and the destination grant's saved reply. A byte-layout fixture
replays a dormant alias with children and rejects invalid copy groups. Export
checks missing sealed-empty and damaged nonempty blobs. Transfer fixtures
reject oversized backing Memory and verify that an exhausted destination
generation or binding table leaves the incoming blob absent.

The offline branch guests use the public protocol to author two histories
from a ten-publication common base. The test mount reserves the other branch’s
archive slots while hiding its edits. The harness opens copies of the disk
in both dependency-respecting branch orders and compares conditional tokens.
It checks a report edit restoring bodyless Drafts, a direct folder edit,
a moved-out child, conflicting names, a parent cycle, an alias, both body
assignments on a pinned handle and the joined body after another remount.
The fixture uses the local archive and requires no peer connection.
Admission fixtures omit or substitute a delete member, narrow the grant,
name an absent dependency and encode a close suffix past the path limit.
A 2 GiB guest fills and reopens all 1,024 generation slots with small public
writes. A separate history gives one file 1,023 competing body assignments
and inspects both the current heads and an older pinned selection.

The optional boot role `fs=` selects the service binary. Init grants it
the private archive. With `fsclient=`, init hands just that cell a root
endpoint. Adding `fspayload=<64 hexadecimal digits>` selects a retained
Blob ID and grants the client a map-only session. A root holder can also
delegate such a session with `std.fs.pin`. Both `session` and `pin` return an
admission status and an optional session. A pin checks its blob's descriptor
before admission. A session has one owner. Lend the same session by reference
or move it to the next owner. Obtain a fresh session for an independent
caller. An overlapping call returns `Busy`. A send or receive with uncertain
delivery retires that session and releases its handles. Reconnect through the
root and use `recover` for a close, move, copy or delete whose reply was lost. A payload-only caller
can obtain a fresh grant from its issuer.

`tests.fs_map` times two cells that each pin and map one 36,174,296-byte
file whole and read 256 KiB of it. A disk's first boot writes the file and
ends. Each later boot prints the time of every step.

```sh
truncate -s 1G _build/fs_map.img
words="fs=0 fsclient=1 first=2 -- /garden/_build/apps/fs.g.bin /garden/_build/tests/fs_map.g.bin /garden/_build/apps/init.bin"
boot="console=hvc0 share=garden driver_async_probe=virtio-pci"
_build/vzrun _build/linux/Image _build/initramfs.cpio "$boot fsids=1000-1999 $words" 2048 4 share=. disk=_build/fs_map.img
_build/vzrun _build/linux/Image _build/initramfs.cpio "$boot $words" 2048 4 share=. disk=_build/fs_map.img
```

[Mapping a whole body](file_system.md#mapping-a-whole-body) · [Measured](measurements/blob-map.md)

Provision disjoint File ID ranges for each writable replica of one filesystem.
Keep its allocation ledger on the host outside guest disks, backups used for
restore and writable clones. For example, provision the first replica once
and consume a fresh range for a boot with 32 available births.

```sh
python3 tools/fs-ids.py init replica-a.sqlite 1000 1999
python3 tools/fs-ids.py take replica-a.sqlite 32
```

Pass the printed `fsids=first-last` word to that boot. Another replica can
use its own ledger provisioned with 2000–2999 while disconnected. Every
restored or cloned disk consumes another grant. With no range, existing
files can still be opened and replaced. An exhausted birth returns `Full`.

The namespace guest stages `art/shaders/gradient.wgsl` under a parent grant,
discards and retries it, and reopens the published file by path and ID after
reboot. It exercises subtree delegation, snapshot listing, bytewise ordering,
path limits and a birth interval too small for a whole path. Two writable
subtrees reuse a request ID and recover their own receipts after reboot.
The move guests remount a leaf replacement and a scoped write published
after a rename. They exercise pinned listings, readers and mappings, a second
mount, a delegated writer whose file moves outside its grant, and deletion
followed by name reuse. Five disposable disks cut power before and after
move and delete and after the old names have been reused. Each remount
checks the complete tree and the two grants' receipt namespaces. The
capacity guest also checks refused move and delete on remount.
The backlink guest compares a root query with queries from two subtree
sessions. It keeps a reverse iterator open across rename, content replacement
and alias detach, removes an alias through recursive deletion, and checks
the same visible memberships on a second boot of the disk.
A separate disk starts with all six legacy layouts. The guest checks a
scoped replacement, move, type and copy, writes a v7 replacement of the v1
file, then reopens the mixed archive and verifies its receipt.
The v4 admission fixture appends a raw edit to copies of a known generation.
It checks a valid move, source and destination scope, a cycle, a duplicate
receipt and a generation mismatch. A raw v5 control changes only the type.
Malformed copies replace the inherited body, edit a parent through its
child grant, install an alias targeting that parent, or claim a payload one
byte past the local store limit. Each leaves the
prefix intact and refuses admission again on remount. A root revision
guest compares the initial and edited revisions over three boots. A grouped
birth guest reads an alias, retargets it between files created by one close
or one deep copy, and checks that a save using the prior read conflicts.
It compares the selected IDs and revision tokens across two boots.

The alias guest stages `Kind` and `Alias` patches with `std.fs.setinfo`.
Open an existing entry with `EDIT_INFO`, or use `WRITE | EXCLUSIVE` to
create a bodyless alias. `Kind` accepts a UTF-8 identifier up to 255 bytes.
An empty type clears it. `Alias` accepts an optional immediate
`FileRef`. The service checks access to that physical target on stage and
close. Use `None` to detach even a dangling or looping alias. The guest
pins a listing and reads, edits through a chain, retargets a link while a
writer is staged, checks a narrower grant and reopens the edits after reboot.

```mermaid
flowchart LR
    N[Named entry] -->|EDIT_INFO alias patch| P[Physical binding]
    N -->|Read, type or content| G{Each target in grant?}
    G -->|Yes| T[Selected revision]
    G -->|No| E[Denied]
    P --> C[Close publishes entry and receipt]
    T -->|Edit| C
```

Use `std.fs.open` relative to a session's root, or `openat` relative to
one of its read handles. A root holder can move a session from `subtree`
to a client. Both path traversal and `lookup` by File ID stay within its
grant. A write stages any absent ancestors. Close installs all their names
together with the leaf. `hasblob` distinguishes a bodyless ancestor from
a sealed empty file. `list` pins the current generation. Pass a zero token
for the session's root. Each successful `next` returns the name bytes and
a pinned entry handle. Close each entry and the iterator with flags zero.
`End` marks the end of iteration. A full handle table leaves the cursor in place.

Pass read results for the source and destination parent, a relative path,
mode and request ID to `std.fs.move`. Both handles must belong to the
session. A different filesystem at either end returns `CrossFilesystem`.
Use `lookup` to obtain a read result for the granted root. Each destination
prefix must exist.
Default mode may replace a leaf. `EXCLUSIVE` requires an absent name.
Moving under oneself or a descendant returns `Cycle`.
Pass the entry token and a request ID to `std.fs.delete`. Both operations
require a grant over the entry's current parent binding. The same grant
can recover the saved result after moving the entry or deleting it.
An unconditional writer follows its File ID across a rename within scope.
A writer opened with an explicit revision returns `Conflict` at close if
the rename changed that revision. Traversal and mutation through a handle
whose binding has disappeared return `Missing`. A live binding outside the
grant returns `Denied`. Publishing close returns `Conflict` if the file or
the parent of a staged creation has disappeared.

The service supports ten concurrent sessions, sixteen live handles including
list iterators, 16,384 lifetime File IDs including the root and 1,024 publications
per filesystem. Each successful publishing close, move or delete consumes one
publication, including a default-mode move to the same binding. A retry that
returns its saved receipt uses the original publication. A writer spills its 512 KiB inline buffer into private 16 MiB
extents. Inline reads and writes return at most 256 bytes per request.
Use `std.fs.writememory` and `std.fs.maprange` for windows up to 2 MiB.
An empty writer also accepts a whole-body Memory gift at close, of at
most 536,870,848 bytes. A whole-body map answers `Full` when the
cell or the filesystem has no object left for the body, or the cell none
for its extents' ids, and a cell that cannot open a part of a mapped body ends
where it reads it ([the map's bounds](file_system.md#mapping-a-whole-body)).
The reader can request ranges on the same pin instead. A mount epoch and generation together identify a revision, including on a writable clone. Writes start with an empty private body and
zero-fill gaps. To append, read a pinned base, stage its bytes and suffix,
and pass its revision at open. A competing publication makes close return
`Conflict`. Use distinct nonzero (client, sequence) pairs for successful
mutations under the same grant root. Reconnect under that root to recover
the exact saved revision. The service selects the receipt namespace from
the granted File ID when admitting the session. A range's Memory contains
zero padding to a page boundary, and its reply supplies the byte count. A
whole-body mapping has the body's exact length.

### Multi-extent local blobs

Run the following commands from the repository root on Apple silicon.

```sh
gmake
gmake _build/storeverify
python3 tests/blobs.py
python3 tests/blobs.py --large
python3 tests/blobs.py --object-growth   # 257 GiB file, 272 GiB disposable guest disk
```

The large run creates a disposable 32 GiB sparse disk under `_build`.
Allow space for 23 GiB of payload and store metadata. Both files share one
disk. The test checks the writer boot’s peak transaction size in Bedrock’s
shutdown report against the nine-block checkpoint limit. Each 4 KiB page
starts with its 64-bit file offset. Python computes
the independent whole-file SHA-256 values. After reboot a G client opens
each path, compares all returned bytes in 2 MiB windows and checks short
reads across the following offsets. EOF returns zero bytes.

| File | 37-byte reads starting at | Short read, then EOF |
| --- | --- | --- |
| 3 GiB | 16,777,211 and 117,440,505 | 3,221,225,461 (11 bytes), then 3,221,225,472 |
| 20 GiB | 16,777,211, 117,440,505 and 4,311,744,509 | 21,474,836,469 (11 bytes), then 21,474,836,480 |

[Large-file timing and dirty-memory peaks](measurements/multi-extent-local-blobs.md)

The writer holds one 16 MiB extent, one 2 MiB manifest block and a 2 MiB
request window. The service also has
one shared 2 MiB edit-directory block and a fixed 512 KiB inline buffer
per handle. A range read holds the manifest, one 2 MiB payload snapshot
and the reply window. The normal blob suite uses
256 MiB replacement disks for power cuts, old pins, full storage, damaged
extents, malformed lengths and reclamation of damaged abandoned edits. Separate
guests seed the original revision and verify the recovered receipts and bytes.
A two-boot record test checks the adoption length and retries recovery after
mapping windows become available. The `blobroom` guest retries an append and a seal on a full device and checks that repeated discards
leave the archive KV frontier and transaction number unchanged.

### Local blob cache eviction

Build the disposable provider in a garden-ap/3 checkout. The run below used
`f18003b2`. Run the remaining commands from Garden on Apple silicon. Set
`GARDEN_TEST_HOST` to the Mac's IPv4 address reachable from its Garden VMs.

```sh
(cd /path/to/garden-ap && go test -c -o /tmp/garden-ap-fixture .)
export GARDEN_AP_FIXTURE=/tmp/garden-ap-fixture
export OPENSSL="$(brew --prefix openssl@3)/bin/openssl"
gmake -j12 all _build/storeverify
python3 tests/blob-transfer.py --cache drop --host "$GARDEN_TEST_HOST"
python3 tests/blob-transfer.py --cache pressure --host "$GARDEN_TEST_HOST"
```

The first fixture uses a separate HTTP/3 origin, stops the publisher and AP,
and checks the reclaimed page count and the rebooted miss. It truncates the
served payload and retries after restoring it. The second fetches two blobs
of 12 MiB + 17 bytes and fills a disposable 256 MiB store to its admission
limit. Three copies exercise a 1 MiB file write with the oldest candidate
unpinned, pinned, and with both pinned. A fourth copy writes and verifies
a 15 MiB file that requires both victims. A fifth fetches another blob
under pressure. Each case verifies the stopped store and the surviving bytes
after reboot. Omit `--cache` for the complete retained-transfer suite.
Run `python3 tests/resource-start.py` to check two simultaneous CLI blob
streams, including release of one reader’s grant on disconnect. To check an
existing packaged root, build the earlier C gateway in a separate checkout
and pass its build directory to the mixed-version fixture. The stored init
must read both images' public resource catalogs. This revision and the
current image both use `GRNSYS3`.

```sh
git worktree add --detach ../garden-blob-base 01458c29
gmake -C ../garden-blob-base -j12
python3 tests/blob-read-versions.py ../garden-blob-base/_build
```

The older runner writes the blobs and stages its own Bedrock, init, gateway,
Source and filesystem on a disposable disk. Both runners boot that root by
hash and export the 39-byte and 2 MiB + 17-byte payloads over CLI and MCP.

### An optional model on the installed desktop

The installed desktop uses the external agent. A model program identified
only by its hash cannot start from the retained selection. Building it
into the cache and adding its weights to the filesystem do not grant it
to the supervisor. Existing installations keep their selected builds.

The [installation test](../tests/installed-garden.py) checks refusal and
then declares [a small probe](../src/tests/llm_probe.g) in another
selection. The shipped desktop fills all 16 entries of a
[boot slot](store.md#the-boot-space), so that selection leaves out the
program that runs a project's versions. The test exercises a real GPU
stream and Home replacement during an answer. The probe uses seven bytes of
weights. A large optional model needs its own
[prepared selection](source_plan.md#retiring-the-executable-catalog).
For local model work today see the [checkout instructions](llm_plan.md#trying-it).

### A model's GGUF in a store

`garden blob put` puts a file of the Mac's into a named instance's store
as a public blob, a piece at a time through the source cell, and prints
its Blob ID in base58, which follows from the bytes alone
([Storing and reading](file_system.md#blob-constants-in-g)). The store's
volume grows as the put fills it ([The device](store.md#the-device)):
the 33.5 GB model took 210 s on an M5 Max ([measured](measurements/blob-33g.md)).
An incognito instance throws the blob away.

```sh
_build/garden boot -n llmstore offscreen=1 service=0 fs=0 gateway=1 source=2 \
  _build/apps/fs.g.bin _build/apps/gateway.g.bin _build/apps/source.bin
_build/garden blob put -n llmstore <file>
_build/garden halt -n llmstore
```

The tests below and the llm cell name the model by its blob constant,
`sys.llm.MODEL`, and init grants it from the store at their start: a
store without the blob starts none of them.

`tests.llm_gguf` reads the model's header from the blob as the llm cell
does, with `sys.llm.gguf`, and prints every metadata key and tensor and
a few lookups. `tools/qwen4/gguf-dump.py` prints the same lines from the file;
only the `time:` line differs. After the cell's exit, within a second
of its start, diff them:

```sh
_build/garden boot -n llmstore offscreen=1 incognito=1 service=0 fs=0 gateway=1 \
  _build/apps/fs.g.bin _build/apps/gateway.g.bin _build/tests/llm_gguf.g.bin
_build/garden console -n llmstore -l 2000 | tr -d '\r' | sed -n 's/^  //p' \
  | grep -E '^(gguf: |key |tensor |lookup )' | diff - <(python3 tools/qwen4/gguf-dump.py <file>)
_build/garden halt -n llmstore
```

`tests.llm_tok` loads the tokenizer from the same blob with
`sys.llm.tok` and prints the vocabulary's numbers and control tokens,
each text of [its corpus](../src/tests/llm_tok/corpus.txt) made tokens with
control tokens off and on, whether the pieces put back together are the
text, and each of the corpus's conversations rendered by `sys.llm.chat`.
`tools/qwen4/tokcheck.py` prints the same lines from `q4 tok` (build `q4`
with `tools/qwen4/build.sh`) and checks the conversations against
`serve.py`'s rendering; only the `time:` lines differ. After the cell's
exit, within a second of its start, diff them:

```sh
_build/garden boot -n llmstore offscreen=1 incognito=1 service=0 fs=0 gateway=1 \
  _build/apps/fs.g.bin _build/apps/gateway.g.bin _build/tests/llm_tok.g.bin
_build/garden console -n llmstore -l 2000 | tr -d '\r' | sed -n 's/^  //p' \
  | grep -E '^(vocab: |control |special |piece |encode |back |chat )' \
  | diff - <(python3 tools/qwen4/tokcheck.py <file> src/tests/llm_tok/corpus.txt)
_build/garden halt -n llmstore
```

`tests.llm_engine` runs the model in the cell, in the llm role's place:
init grants it the gpu cell and the model's blob constant. It loads
the model with `sys.llm.engine`, about 30 s on an M5 Max, prints the
SHA-256 of its op list and runs the three
prompts of `src/tests/llm_engine.ids`, each a line of ids and a line of the
64 ids q4 made from them, which it compares. It also scores synthetic pooled
keys at the final context position and checks all 512 selected indices.
Run nothing else on the GPU meanwhile: q4 and the cell each hold 33.5 GB.

```sh
_build/garden boot -n llmstore incognito=1 offscreen=1 service=0 fs=0 gateway=1 gpu=2 llm=3 \
  _build/apps/fs.g.bin _build/apps/gateway.g.bin _build/apps/gpu.g.bin _build/tests/llm_engine.g.bin
_build/garden console -n llmstore -l 100 | grep llm_engine
_build/garden halt -n llmstore
```

A prompt's line is `tools/qwen4/q4 tok <file> < <text>`, and q4's answer
`Q4_CHUNK=1024 Q4_TOKFILE=<ids> Q4_IDS=1 tools/qwen4/q4 gen <file> 64`.

`tests.llm_ask` talks with the llm cell itself, in Home's place: init gives
it Home's grants, the writer that opens conversations among them. It fills
the cell with conversations and drops them, six times, before loading completes.
Then it has three at once, which the cell answers in turn: a short one of
Home's kind, one of 2,724 tokens whose message spans three Says, and the
short one with 8 tokens at most. The first goes on with a second message.
Next come one token from a conversation longer than 8,192 tokens, a
context filled with one token per digit and an 8 MiB word, both refused.
Last it drops conversations while they queue, while the engine reads them
and while it writes, and the ones after them are answered. It prints each
answer's text and its Done.

```sh
_build/garden boot -n llmstore incognito=1 offscreen=1 service=0 home=0 gateway=1 gpu=2 fs=3 llm=4 \
  _build/tests/llm_ask.g.bin _build/apps/gateway.g.bin _build/apps/gpu.g.bin _build/apps/fs.g.bin \
  _build/apps/llm.g.bin
_build/garden console -n llmstore -l 100 | grep llm_ask
_build/garden halt -n llmstore
```

To exercise Home's streaming and repair loop without model weights, boot
Home with `tests.home_stream` as the llm cell, import the source tree and
submit a request from an unselected new thread. During the fixture's open
fence, `garden src show thread-2-work app.thread2.helper` reads its first
definition. The fixture then sends a type error and waits for Home to drop the conversation.
The repair should commit `app.thread2.main` to the thread and leave a short
reply in chat. Follow up with `inspect the code` to verify the model receives
the current body of main. Use the new thread's number in both names.
For the cancellation case, submit `hold for discard`, discard that thread
after its helper appears, and submit a new request from main. The fixture
reports the dropped conversation and answers the new thread while the helper stays
in the discarded thread's draft.

### A project as large as Garden

```sh
gmake _build/storeverify _build/store.programs
python3 -B tests/fs-pack.py
```

One cell saves ten packs of 393 entries, 34 MB of random bytes in all, on
a fresh disk. It first sends five wrong packs, and none leaves anything
behind. A second boot finds every file, compares 280 of them and saves
one more. The test prints how long each step took and what the store holds.

### Waiting for a file to change

```sh
gmake
gmake _build/storeverify
python3 -B tests/fs-wait.py
```

A second cell with a read-only grant follows a file while the first saves
it, saves a burst, renames it, deletes it and creates another at its name.
Another wait follows an alias through an edit and a new target.
Waits on folders end when an entry comes, leaves, gets another name or goes
with its folder, and when an alias leads to another folder.
The test then drops 64 waiting tasks, ends 24 waiting cells and breaks 24
exchanges, and checks that every session comes back. Last, one save wakes
a wait in each of the other nine sessions. A session that finds no data
stack would end the service, so [this one](../src/tests/fs_tight.g) keeps 16
of the 64 out of reach. The test also brings a page fault for every installed inbox and an
attachment on both roots at once, with every session waiting for a held
transfer, as running out of channel records would end it too. `tests/fs-peer.py` covers a
merge from another machine and `tests/vault-membership.py` sign-out.
Add `--measure` for [close and wake times](measurements/fs-wait.md).

### Record lookups and a project's mount

```sh
gmake
python3 -B tests/record-lookup.py
```

A small program owns an archive as the filesystem does and
[times lookups](measurements/record-lookup.md) as its index grows. The same
program does it with [its default store](measurements/default-store-lookup.md),
where a project in Home keeps its records. After a cold start the test counts
the blocks Bedrock loaded. It fails if a lookup loads the index again. A third
disk times opening a project with 500 saves.

### Paired filesystem sync

On an Apple silicon Mac, run from the repository root.

```sh
gmake
gmake _build/storeverify
python3 -B tests/fs-peer.py
python3 -B tests/fs-replicas.py
python3 -B tests/fs-together.py
```

For a new plain project choose a random nonzero 16-byte selector once
and keep it with its allocation ledger. In an explicit filesystem boot,
use `fsids=project:HEX:first-last`, with 32 lowercase hex digits,
or `fsids=project:HEX` for no births. Use the same selector on each replica.
Init creates a separate archive on first use, including on a blank disk.
A typo can select an empty archive. Omitting the prefix selects the
original default filesystem. These standalone boots exclude installed
roots, Source, the replicator and the vault. Use the signed invitation
flow below for account sharing. The selector identifies a filesystem
and confers no peer authority. The plain link relies on trusted operators
and transport at both ends. Nothing on it proves who wrote a record, so it is
not a shared project with several enrolled writers. That needs the signed
[membership](file_system.md#membership-and-epochs-step-7-design) flow.

`tests/fs-replicas.py` is the acceptance test for people working on the same
project. Alice's disk has Weather, with [branches](file_system.md#branches-of-a-project) Main, Anna
and Ben, and a private Clock. Ben starts with an empty disk. Carol's is a copy
of his. All branches arrive over one link.

The programs wait for files and never poll. They cover one writer alternating
between two branches, two offline advances of Main, a resolution, Carol's edit
that arrives after it through Ben, and an outdated revision offered for Main.
A program reads each save whole before it goes on. It compares the list of
saves with what the branch's revision follows, whatever else the disk holds.

A closed branch stays closed. While they are apart, Alice closes Anna and gives
a new branch that name. Ben, who doesn't know, saves on the old one and renames
it. Once they meet, the old one is closed on every disk, and a link to it leads
nowhere, not to the new branch. Ben finds his late save with `std.fs.late` and
goes on from it with another save, on a branch named Recovered. The others
wait for the list of branches to change and see it come.

The story runs three times: in order, with a guest cut at five points, and
with a transport that offers the newest record first and every record twice,
to an owner that is sometimes busy and loses contents once. All three disks
must then show the same after a restart, and hold the same records but for one
that Carol has yet to get. Writers the operator did not name are neither
offered nor admitted.

In another story Alice's disk is full and gives up the files of branches she
closed, one of them renamed by Ben while she saved on it. Carol is new and
still gets the project from her. Ben was away, had saved on one of the branches
and published the other. Once he is back, Alice and Carol can read all that
Main and Recovered show. Dora gets the project from Alice too, but the link
ends before the closes, and Erin's peer wrongly says that Main's files were
given up. Neither can end up with a Main that can't be read.

`tests/fs-together.py` checks [what must stay together](file_system_plan.md#what-must-stay-together)
when three people work apart on one weather station. No link has the station's
own program beside it. The program runs later, on one device at a time.

| Case | What every disk must show |
|---|---|
| Alice moves the station, Carol renames the file with its position, and all three pick a color | The move and the rename both hold. The colors compete, in the same order everywhere. |
| Each publishes a calibration of two files | A reader takes the selection that the entry shows, whole. Carol's late one has a lower clock than Ben's choice and doesn't replace it. The others can still be read, also after one was chosen. Joined file by file they would make a calibration that nobody measured, and the test shows that too. |
| Alice renames a unit, and the others add rules with its old name | No file conflicts and the rules are wrong until the program compares the revisions, corrects the rules and publishes. |

Carol's work arrives late, before the merge on Alice's disk and after it on
Ben's. The story runs in order, with a guest cut while it receives, and
reversed with every record repeated.

`tests/fs-peer.py` sends Weather to an empty recipient and to a peer with
its first two edits. The owner also writes Clock to the default filesystem
using the same File ID and request number. It checks the wire for Clock's
name and epoch, sees an edit withheld for its missing parent, reconnects and
verifies the reopened receipts. A save arrives with the contents of its files.
Give a send grant only to a recipient authorized for those contents. The test
reopens the changed bytes and maps the original. It also covers empty, 32, 64,
96 and 97-byte values and a copied body. In a later case two programs take
turns on one file while the link stays open. One of their saves is 700,000
bytes.

The rest of `tests/fs-peer.py` seeds a 256 MiB disk, forks it, and boots the
two writable branches without a link. The cross-filesystem copy fixture boots with 2.5 GiB
so its two owners fit in one program's RAM allowance. The paired guests each
use 2 GiB. For each connection the harness boots both disks with the paired
filesystem owner (`fs=0 _build/apps/fspeer.g.bin`, `sys.fs.peer.main`) and the
transport (`peer=1 _build/apps/fstransport.g.bin`, `sys.fs.transport.main`).
It connects their private Unix sockets and
forwards bytes. The [link](kvts.md#paired-filesystem-link) stays open and
carries each new edit until a guest stops.

Init takes the local grants from `fspeer=`, joined with `+`:

```text
fspeer=send,1,1000-1099,self/6a0f…+pull,1,2000-2099,peer
```

Each grant is `send` or `pull`, the subtree's File ID, the range that its new
files may use, and up to eight writers over all grants, separated by `/`. A
writer is one mount. Every mount writes under a new name, which the owner
prints as `fspeer: this mount writes as` 32 hexadecimal digits. `self` is this
mount when sending. `peer` is whichever mount the other end announces when
pulling. Name an earlier mount, or a third person whose edits this link
relays, by those digits on both sides. The value holds 231 bytes. Use fresh
disjoint birth ranges on writable boots. Only the receiving end checks the
range: a send grant hands over every record of its writer in the scope, with
the contents that the record brought. The trusted host chooses both ports and
grants. When both ends have nothing left to send, each transport prints
`fspeer: in step` with the records that wait and those refused. A record that
keeps waiting follows a save whose writer no grant names, usually an earlier
mount. A refused one can need contents of such a save, after a full disk
[gave them up](kvts.md#paired-filesystem-link). Name the writer on both ends then.

`tests/fs-peer.py` boots both disks again with the ordinary filesystem
protocol. It compares every visible row, conditional token, body head and index entry,
checks both writers' bodies and opens the copied external alias with
the target filesystem offline. For power cuts it builds a temporary copy of
the same owner with stop points, kills the VM at the selected point, inspects
the rebooted disk, then reconnects it to the same surviving transport. One
cut restarts the recipient during inventory comparison with an old ready
and greeting still queued in the relay. The return-direction test also cuts the
original sender while it is receiving.
Each run checks the recovered and replayed projections. The expected
fixture derives every conditional revision and names the original assignment
for every body head. Additional boots exercise full-width writable grants,
the missing-role diagnostic and local client admission on a damaged archive.

### Projects with branches

Pass `fsids=project:PROJECT:branches:first-last` with `_build/apps/fs.g.bin` to
mount a project's catalogue. Without `:branches` the same project shows
just the files of its branch Main, and no session there reaches another
branch. Any boot can use either selector, for a new project and for one
from before projects had branches. One File ID interval serves all
branches. A [paired link](#paired-filesystem-sync) carries them to another
disk.

`tests/fs-local.py` boots these fixtures, each over several cold starts of
its own disk. In [fs_project_branches](../tests/fixtures/fs-store/fs_project_branches.g)
one writer alternates between two branches and a pin reopens. In
[fs_branch_merge](../tests/fixtures/fs-store/fs_branch_merge.g) a review
merges two branches across a rename and a lost reply. In
[fs_branch_offline](../tests/fixtures/fs-store/fs_branch_offline.g) two
devices work apart and take each other's records in opposite orders.
[fs_branch_records](../tests/fixtures/fs-store/fs_branch_records.g) offers
the service malformed, hostile and concurrent records.
[fs_branch_collect](../tests/fixtures/fs-store/fs_branch_collect.g) saves
more on closed branches than its disk holds, then fills the disk and
closes more. [fs_branch_prefix](../tests/fixtures/fs-store/fs_branch_prefix.g)
sweeps a project that an older local branch shares files with.
[fs_branch_refused](../tests/fixtures/fs-store/fs_branch_refused.g) checks
what refused saves and copies leave behind.
`tests/fs-peer.py` mounts an existing project through Init. For one
fixture alone, build and boot its `_build/tests/NAME.g.bin` with a fresh `disk=`.

### Local project branches

To open a branch that an older Garden forked, use `_build/apps/fsbranch.g.bin`
as the filesystem owner and pass
`fsids=project:PROJECT:branch:BRANCH:first-last`. Omit the last colon and
interval for a boot without births. Use one disjoint File ID ledger for
the whole project across all branches and writable replicas. Keep the
branch selector alongside any FileRef that must resolve on that branch.
There is no way to make a new one. Give the project
[branches](#projects-with-branches) instead.

To read the original common state after either side advances, boot with
`fsids=project:PROJECT:base:BRANCH` and the same branch owner. This
read-only mount selects exactly the verified trunk prefix. The original
FileRefs, alternatives and receipts from that prefix remain available.
WAIT and edits return Denied. Both histories have the same audience.

Each mount rebuilds the shared prefix and the branch's own suffix. Paired
sync, branch deletion and pruning are unavailable for these histories.

`tests/fs-peer.py` selects both histories through Init and checks independent
receipts for the same Weather replacement. `tests/fs-local.py` boots the
[branch fixture](../tests/fixtures/fs-store/fs_local_branch.g) five times
on one disk. It exercises simultaneous tips, an alias, separate births, a
damaged prefix check, and cold reads of the branch and its shared base
after both histories advance. Both make the fork with
[fs_prefix_fork](../tests/fixtures/fs-store/fs_prefix_fork.g).

`tests/fs-replica-timing.py` times an edit on one Garden until a program on
another has read and checked it, in both directions. It runs both guests on
one Mac. For two Macs, build the same commit on each and name one address of
the first. The relay between them is a plain TCP connection, so use a private
network.

```sh
python3 -B tests/fs-replica-timing.py --listen 169.254.173.3:47200
python3 -B tests/fs-replica-timing.py --join 169.254.173.3:47200
```

For the [branch identity comparison](measurements/branch-identity.md),
run `gmake build _build/storeverify` and `python3 tests/branch-identity.py`.
The disposable launcher opens Main, a draft and a fixed base together.
It runs Sketch and text edits headlessly and checks each disk after
every boot. Branch removal and name reuse happen in the test launcher.

### Create a private filesystem

On a development instance, sign in to the account that will own the
filesystem, then halt the instance. Start its creation boot on the same
disk and unlock its vault with the same development device secret. The
example gives the first writer File IDs 1000 through 1999. Keep the
allocation ledger outside guest disks and backups.

```sh
python3 tools/fs-ids.py init studio-writer.sqlite 1000 1999
_build/garden boot -n studio offscreen=1 service=0 gateway=0 source=1 fs=2 vault=3 fsids=1000-1999 \
    _build/apps/gateway.g.bin _build/apps/source.bin _build/apps/fscreate.g.bin _build/apps/vault.g.bin
node host/macos/profile.mjs _build/studio.vault /path/to/studio.device-secret
```

Wait for `fs: private filesystem ready` in `_build/studio.console`, then
run `_build/garden halt -n studio`. This boot signs the first writer's
whole interval and issues zero File IDs. On each ordinary boot, select
`_build/apps/fs.g.bin` for the filesystem, unlock the same vault and
pass a fresh subrange from `python3 tools/fs-ids.py take studio-writer.sqlite 32`.
Reads and replacements of existing files also work on a boot without a range.

Creation requires an empty filesystem namespace and a confirmed local
account. Retry an interrupted creation boot with the same account and
interval. Garden reserves the archive for that request before generating
vault keys. Ordinary file sessions stay closed across restarts until the
owner pin commits. The end-to-end check uses a disposable AP for initial sign-in
and cold boots the filesystem offline.
[AP test peer](../ap/guest.md#run-two-gardens) · [Owner creation check](../tools/sharing/test-fs-create.py)

With the same AP fixture, run the [saved program trial](spaces.md#implementation-plan)
on the account-founded private mount.

```sh
python3 tools/sharing/test-private-moves.py --host "$(ipconfig getifaddr en0)"
```

Only sign-in uses the network. The G client bookmarks a program, renames
it, reuses the path and moves it over another program. A temporary build
stops before and after the journal commit so the host can cut power.
The packaged service reopens the archive. The client reads the original
FileRef through a read-only session scoped to Shelf. The driver passes
the requested hash to `garden run` and checks that the Source pin survives
deletion and reuse of the second path.

### Verify an invited device

Start with a founded owner filesystem and an empty recipient filesystem.
Both vaults must already contain their confirmed Playbit accounts. The
operator names the expected remote account at boot. Keep the two boots
running through the exchange. Restarting the owner filesystem cell or rebooting
the owner abandons its outstanding offer. Request a fresh offer to retry.

On the owner, boot the same roles as private creation with
`_build/apps/fsinvite.g.bin` as the filesystem and
`fsconsent=offer.RECIPIENT_ID`. Unlock the owner's vault and run the offer
command. Send the packet to the recipient through a private channel. The
recipient explicitly accepts with Playbit and saves the issuer's receipt.
The standard image pins the public Playbit Ed25519 issuer. A test image
must pin its own authority independently at build time.

```sh
tool=tools/sharing/fs-invitation.py
python3 "$tool" offer _build/owner.peer.sock RECIPIENT_ID packet
python3 "$tool" join-option OWNER_ID packet
```

From the root of the Playbit client source release that includes the invitation
command, the named recipient uses Node 25 or later and a file readable only
by them containing their Playbit account key.
Select the environment whose issuer the Garden image pins. The public
image uses `public`. The command writes the signed receipt to a new file.

```sh
node scripts/garden-invitation.mjs accept public EMAIL ACCOUNT_KEY_FILE OWNER_ID packet receipt
```

Boot the recipient with the same filesystem binary and the complete
`fsconsent=join` option printed above. Unlock its vault. Each command below
runs on the named device. Transfer the receipt, device credential, encrypted
challenge and answer as needed. Files are created exclusively.

```sh
python3 "$tool" join _build/recipient.peer.sock OWNER_ID packet receipt device
python3 "$tool" challenge _build/owner.peer.sock receipt device challenge
python3 "$tool" answer _build/recipient.peer.sock challenge answer
python3 "$tool" finish _build/owner.peer.sock answer
```

A successful finish confirms the invited device holds all three keys. The owner checks that the final command matches its boot mode before it can commit a grant. To
grant the first reader access to a founded, owner-only filesystem, boot
the owner with `fsconsent=share.RECIPIENT_ID`. This grants read access at the
root, including previously retained revisions. Supply a fresh, disjoint
`fsids=FIRST-LAST` allocation for the owner's next writer epoch. The issuer
attests identity. The owner's filesystem signs the read grant. If the
founder changed account signing keys after creating the filesystem, the
Playbit-attested key recertifies the original founding device at this
first share. Its writer key, wrapping key and filesystem ID stay the same.

Use the offer, join, challenge and answer commands above. Finish the owner
operation with `publish`. It prints the new signed policy head. The share
preserves all admitted publications. A conflicting or unadmitted publication,
a reused writer allocation or additional existing devices prevents this
first-reader operation.

```sh
python3 "$tool" publish _build/owner.peer.sock answer
```

After either machine restarts, boot the owner and reader with
`_build/apps/fsdelivery.g.bin` as their filesystem. The owner selects
`fsconsent=deliver.RECIPIENT_ID`. The reader uses the option printed by
`join-option --install`. Unlock both vaults. Keep the accepted packet and
Playbit receipt.

For file contents, start the owner's delivery boot with its regular QUIC
and Garden AP roles, signed into the founder account and configured with
its blob provider. Garden retains the encrypted payload and descriptor
for each body assigned by an included writer group before returning the package.
The provider authenticates the founder. An offline delivery boot exports
the same signed namespace and both device-addressed epoch wraps. Files
whose bytes are already retained at the provider remain available.

```sh
python3 "$tool" deliver _build/owner.peer.sock RECIPIENT_ID reader.keys
python3 "$tool" join-option OWNER_ID packet --install
python3 "$tool" install _build/recipient.peer.sock OWNER_ID packet receipt reader.keys
```

The owner command allows ten minutes for uploads and delivery. Set
`deliver --timeout SECONDS` for a longer transfer. After a refused or
interrupted transfer, restart the delivery cell and retry. The provider
can resume a partial upload. Installing the same package again verifies
the reader's retained state. To sync a later save while membership stays the
same, repeat `deliver` on the owner and `install` on the enrolled reader.
Garden verifies the current writer's signature on each new group and
fetches missing file bodies on demand.

After installation, boot the reader's ordinary filesystem. It can list
the granted tree offline. On its first online open of a missing file it
fetches the encrypted descriptor and payload and verifies the original
bytes. A recursive cross-filesystem copy also fetches missing physical
children through that grant. If a required body is unavailable, the
destination keeps its previous binding. A later offline open uses the retained local copy.

To replace a lost device, use its saved enrollment and the invitation that
produced it. The founder selects the exact device and a fresh writer
allocation. The account holder signs in on a fresh Garden disk and accepts
the new invitation through Playbit.

```sh
lost=$(python3 "$tool" device-id original.packet original.device)
# Boot the owner with fsconsent=replace.RECIPIENT_ID.LOST_DEVICE_ID
# and fsids=FIRST-LAST, substituting the value of $lost for LOST_DEVICE_ID.
python3 "$tool" replace-offer _build/owner.peer.sock RECIPIENT_ID "$lost" replacement.packet
```

Keep the predecessor head printed by `replace-offer`. Run the same
`join`, `challenge`, `answer` and `publish` steps with the fresh device,
replacement packet and its Playbit receipt. The signed policy retires the
lost keys and grants the replacement the same role and subtree. Writers get
new, disjoint file IDs. Run `deliver` and `install` with the new packet and
receipt. The owner exports a separate hybrid wrap for every historical
epoch through the successor. After fetching file bodies once, the replacement
can reopen them offline.

Boot the owner with the removal service and
`fsconsent=notify.RECIPIENT_ID.PREVIOUS_HEAD` to regenerate the notice for
the other devices. Keep the notice with the predecessor head. The owner
can regenerate it after later membership changes. Apply notices in order
using `advance` below. A continuing device needs the publications in each
signed close to reopen the filesystem. The notice carries the close and
successor wraps. Catch-up for publications missing from an offline
continuing device remains open.
A recovered old disk can verify the close. New writes use the fresh key
immediately after publication.

```sh
python3 "$tool" notify _build/owner.peer.sock RECIPIENT_ID PREVIOUS_HEAD replacement.notice
```

To remove an account, use the current policy head printed by `publish`.
If that reply was lost, boot the owner with `fsconsent=offer.RECIPIENT_ID`
and run `offer` again with a new packet filename. It prints the owner’s
current policy head. You can discard that packet.
Boot the owner with `_build/apps/fsremoval.g.bin`,
`fsconsent=remove.RECIPIENT_ID.PREVIOUS_HEAD`, and a fresh, disjoint
`fsids=FIRST-LAST` allocation for its next writer epoch. Unlock the owner’s
vault. Garden removes every device of the named account. The founder gets
the requested interval. Each other continuing writer gets the next interval
of the same width in device ID order. Choose intervals outside every previous
writer allocation. Each continuing device keeps its role and subtree.

```sh
python3 "$tool" remove _build/owner.peer.sock RECIPIENT_ID PREVIOUS_HEAD removal.notice
```

Send the same encrypted notice to each other device from the old roster.
Boot each Garden with the removal binary and
`fsconsent=advance.OWNER_ID.PREVIOUS_HEAD`, unlock its vault and run the
command below. Every device verifies the founder’s signed close. A continuing
device imports its addressed wrap and can open new files after restarting.
A removed device can still read ciphertext for which it retained an old key.
New writes use the successor key as soon as the founder commits the removal,
even if other devices are offline. To retry an interrupted exchange, use the
same predecessor, account and writer range.

```sh
python3 "$tool" advance _build/recipient.peer.sock OWNER_ID PREVIOUS_HEAD removal.notice
```

Build the Go AP test peer with
[dual account verification](https://github.com/playbit/garden-ap/pull/7).
Use the [fixture build commands](../ap/guest.md#run-two-gardens) to set
`GARDEN_AP_FIXTURE`. Run the three-device recovery check with the Mac's guest-reachable
IPv4 address and an OpenSSL with ML-DSA-65 support. The fixture creates two
disposable dual-credential accounts and a separate invitation issuer.

```sh
OPENSSL="$(brew --prefix openssl@3)/bin/openssl" python3 -B tools/sharing/test-first-reader.py --host "$GARDEN_TEST_HOST"
```

### Open a private file from its signed metadata

Build Garden and the [Go AP test peer](../ap/guest.md#run-two-gardens).
Set `GARDEN_AP_FIXTURE` to that peer and `GARDEN_TEST_HOST` to the Mac’s
guest-reachable IPv4 address. Use OpenSSL 3 for the test certificate.

```sh
OPENSSL="$(brew --prefix openssl@3)/bin/openssl" python3 -B tools/sharing/test-fs-fetch.py --host "$GARDEN_TEST_HOST"
```

Pass `--dual` to exercise the same setup with dual account credentials.
The AP fixture checks the relay and upload proofs with public verifiers.
The vault must recognize the enrolled filesystem owner after a cold boot.

The publisher uploads an encrypted file from a separate record store. The
fixture places three owner-signed writer statements on the receiving
mount and pins one file through directory iteration. A signed epoch
change withdraws that statement and retains the other two. The device
continues as a reader. Its pinned handle still resolves the original
assignment using the historical epoch key.

An ordinary filesystem boot starts with the retained metadata alone. A
cold offline open reports the file unavailable. The origin then holds the
encrypted payload while the active account changes. The outstanding open
reports session retirement, and the old session refuses another open.
The running filesystem explicitly denies a fresh attachment under the
new account on that same boot and again after restart. After signing in again, the
authorized account can fetch the exact bytes and detects the substituted
timestamp in the second assignment. It reopens the verified file after
both the AP and origin stop.

To exercise cancellation during a multi-block hash, run
`./run.sh incognito=1 mem=4096 _build/tests/fs_retire_hash.g.bin`.
The guest retires a 32 MiB transfer while verification yields, then
checks that a live retry can finish the same draft.

### Mounted membership recovery

```sh
gmake
gmake _build/storeverify
python3 -B tests/fs-epochs.py
python3 -B tests/vault-membership.py
```

The vault membership fixture boots one disposable disk five times with
2,112 MiB for the vault and its mounted test child.
The first boot opens a file, writes and closes it through a writer session,
retries the close and reads the result before persisting a signed rotation.
The second recovers the rotation to reader and opens the original encrypted
writer group with the previous epoch key. The reader recovers its withdrawn
save and its descriptor. The third boot replaces both device keys and receives fresh
wraps for the earlier epochs. The fourth applies a removal notice as a
continuing reader, replays it and opens a new encrypted file. On the fifth
boot the reader recovers all four rosters and reopens that file offline.
A separate cell fills all
ten private session slots with read-only grants and leaves one root
handle open in each. Half of them wait for that file to change. Sign-out
answers those with `Denied`, closes every idle reply channel and prevents
reattachment. After sign-in to the same account, an ordinary
session still refuses writes under the reader role and opens all
sixteen available file handles. Last, the vault
fills every ordinary row within each program's quota, and the filesystem
still uses every row reserved for it.

Two more boots use a fresh disk and a signed close that lists a child before
its parent. With only the child available, the archive makes no progress.
After the parent envelope arrives, the filesystem recovers both edits
offline. Repeating recovery adds no journal entries.

The harness builds the filesystem owner from the production sources and
`tests/fixtures/fs_epoch_mount.g` in a temporary tree. That fixture supplies
verified membership and statement evidence inside the mounted filesystem
cell. The harness clones a 256 MiB Team disk at genesis. A separate root
client uses the ordinary file protocol. For deterministic cuts the harness
builds a second owner that stops immediately before or after the synchronous
journal finish. The withdrawal run uses the first owner. Its verifier supplies
the exact body statement, including its descriptor times, before the client
publishes.

On the first disk C, A2 and B2 leave generation 1 fenced through reboot.
Publishing B1 completes generation 2. The second disk reboots with B2 visible,
then receives A2 and C. Losing power before acknowledgment reopens generation
4. Both disks retain File ID 2, one “final” head and the same conditional
token after duplicate delivery. With A2 withheld, C restores “draft” and
withdraws the B2-dependent shortcut. The fixture checks both stale tokens
at open and close, reads the pinned “field notes”, then conditionally saves
“checked” and recovers its receipt on reboot. Denied body and metadata edits
leave their candidate Blob IDs absent. Separate disks exercise the statement
and fact limits. Unrelated evidence receives `Full`. After reboot B1 uses
the last statement slot, and a 64-fact edit uses the last 64 fact slots
despite an intervening attempt to reserve them for a successor. The harness
also checks a close that omits B2’s dependency, contradictory successors,
two valid queued closes, and an unknown journal version. Six waiting
successors are refused at journal slot 3 on separate disks. They select a
parent cycle, a birth with inherited metadata, an alias edit with a child
placement, a fallback without a move, or a move with either impossible
rank. On each disk B1 completes the earlier close at slot 4 after reboot,
and the ordinary client reopens File ID 2 as “draft”. Each boot is followed
by `storeverify`.

A move that carries different bytes under B1's body stamp is refused when
its assigning statement is present. If B1 arrives after the successor close
has been journaled, the disk retains B1 and restores the completed earlier
head at generation 2. The ordinary client reports a damaged successor.
In both delivery orders a root session opens while the close waits. Its
private write returns `Conflict` and it stays open while the missing member
arrives. On that channel File ID 2 then opens when the close completes.
When the close is damaged, a lookup answers `Damaged` and a write still
returns `Conflict`. A File ID 2 grant
attached after the member arrives is admitted, or refused with `Damaged`.
A consistent successor that still lacks A2 keeps current access unavailable
across reboot, then installs generation 3 when A2 arrives.

Two independent births of File ID 10 disprove a committed close when its
last member arrives. Duplicate delivery and reboot preserve journal slot 5,
generation 3 and the damaged fence. With both births delivered first, the
same close is refused and an ordinary client still reads “draft” after reboot.
