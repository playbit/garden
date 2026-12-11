# Linux compiler verification

This exercises the backend of milestone 12, building a G program from source.
The live test boots Garden with its regular supervisor, init, gateway and
Source on a disposable disk. It imports the G source graph, asks Source to
build Hello and Home, and compares each flat binary with an independent build
by the pinned Mac helper. Both boots use the normal Garden image.

The supervisor selects the guest service with `buildworker=1`. Two anonymous
pipes carry the existing build protocol. Init reads the private cache grant
and gives the endpoint to the verified Source cell. Source checks G and sends
emitted C. The Linux service runs one fresh static `garden-llvm` process per
phase with fixed arguments. Both phases use the read-only SDK and one fresh
scratch filesystem per request. The compiler children inherit only their
diagnostic file on stdout and stderr and run under a syscall filter.

```mermaid
sequenceDiagram
    participant I as Init and its local cache
    participant S as Source
    participant W as Linux service
    participant C as Clang process
    participant L as LLD process
    I->>I: Look up program hash and toolchain
    alt Cache miss
        I->>S: Build this program
        S->>W: Checked, emitted C
        W->>C: Compile in private scratch
        C-->>W: Object file, then exit
        W->>L: Link object and runtime
        L-->>W: Flat binary, then exit
        W-->>S: Binary and SHA-256
        S-->>I: Checked bytes and dependency metadata
        I->>I: Verify and commit cache entry
    end
    I->>I: Start cell from verified bytes
```

An explicit build and a start both fill init’s authenticated cache on a
miss. The tests count compiler jobs on a fresh disk, on a start by program
hash after an export and on another export and start after reboot. The runner
provides the private profile key to the verified guest on both boots.

## Repeat on Apple silicon

The image build needs CMake, Ninja, native LLVM TableGen tools and an
AArch64 Linux cross toolchain with static libc, libc++ and libc++abi.
Set `MUSL_CROSS_ROOT` to the Playbit toolchain's `build-target/aarch64-linux`
directory or set `TOOLCHAIN` to an equivalent CMake toolchain file.

```sh
export MUSL_CROSS_ROOT="$HOME/playbit/llvm/build-target/aarch64-linux"
gmake
trial=$(mktemp -d _build/worker-trial.XXXXXXXX)
python3 tools/linux-worker-prototype/compare.py "$trial"
python3 tools/linux-worker-prototype/live.py "$trial"
```

A separate probe boots the kernel with a minimal Linux init and pre-emitted C.
It also compares the intermediate ELF objects with the Mac’s.

```sh
python3 tools/linux-worker-prototype/compare.py "$trial" --guest \
  _build/linux-worker/garden-llvm _build/linux-worker/build/bin/garden-worker-probe
```

The build reuses the release source digest, AArch64/ELF patch and baked cc1
flags. The comparison uses the release SDK’s ordered runtime objects and
linker script. Headers come from the dependency closure of the two emitted
units. They are ordinary read-only files in the test initramfs.

A successful run prints the phase PIDs, elapsed times, peak RSS, file sizes,
SHA-256 digests and output directory. The host checks the probe’s completion
record as well as the VM exit status. To exercise the guest-built G Hello on
the normal Garden image, pass its output path relative to the checkout to
`./run.sh incognito=1`.
