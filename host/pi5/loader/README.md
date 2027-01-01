# Independent Pi 5 loader experiment

G4 standalone recovery. The question is whether the decision to start a
new foundation can stay outside that foundation without starting Linux
twice. The normal installer still uses the [Linux selector](../../../docs/running.md#keep-a-fallback-across-power-loss).
This experiment is limited to a disposable pair. It writes the SD card
before Linux starts. Keep it off a personal installation.

```mermaid
flowchart TD
  F[Pi firmware arms reset to A] --> L[Independent loader]
  L -->|missing or wrong ticket| R[Reset]
  L -->|exact B ticket| T[Clear first sector and read it back]
  T -->|error| R
  T --> H[Verify entire B bundle]
  H -->|changed| R
  H -->|match| B[B kernel and its own initramfs]
  B -->|second flip| W[Existing witness restores B ticket]
  B -->|reset before confirmation| R
  B -->|power lost before confirmation| F
  R --> A[Retained A arms reset to Pi OS]
  A -->|reset| P[Raspberry Pi OS]
```

The packer stores B's kernel as one raw LZ4 block followed by its unchanged
Linux archive and the independent witness. The firmware loads this bundle
as an initramfs at 32 MiB. A separate 64 KiB kernel file holds the loader
and a checksummed plan. Always build both with the same checkout. The plan
binds the expected ticket to a digest of the entire packed bundle and
carries the exact command line. Neither bank's own identity changes.

After checking the ticket and the bundle, the loader expands the kernel
at 192 MiB and checks those bytes against the original Image digest. It
cleans the output to the point of coherency and advances the initrd
start past the packed kernel. It enters the expanded Image with the MMU
and data cache off. A remains a separate, directly bootable image. A new
B needs a new bundle and plan, never a matching kernel in A.

The loader uses the firmware's selected SDHC card through the Pi 5 SDHCI
controller. It checks the MBR digest, partition bounds, ext4 UUID, inode
number, generation, owner, mode, links and extent against the position
reported by Linux FIEMAP. It reads all 4096 ticket bytes. Only the first
512 can contain nonzero data. A single CMD24 clears that sector. The
loader waits for transfer completion and verifies the contents with
CMD17. A missing match or I/O error resets to A. The observer in
[selector.c](../selector.c) still opens the ticket by name, requires an
empty file and rearms it only after presentation. The panel gesture,
standalone button and watchdog are unchanged.

## Reproducing the experiment

Build the existing isolated pair and its witness with their paths rooted
at `/garden-qualif` and `garden-qualif-{a,b}`. Never use the installed
ticket or a witness that targets the installed profile. Build and test
the standalone loader from the repository root. The test and Pi OS
packer need the liblz4 shared library. On Apple silicon use Homebrew
Python with `brew install python lz4` so it can find that library.
The loader itself is freestanding. The compressed bundle requires a
version 2 plan. A version mismatch resets before consuming the ticket.
The experiment accepts a kernel with up to 16 MiB of in-memory size and
a firmware device tree at or above 256 MiB.

```sh
gmake pi5-loader
/opt/homebrew/bin/python3 tests/pi5-loader.py
```

On Pi OS, in a private staging area with the loader directory, the
resulting `loader.bin` and the matching qualification `witness.cpio`,
prepare a **new** directory. The ticket must already be armed for B.

```sh
python3 host/pi5/loader loader.bin witness.cpio \
  /boot/firmware/garden-qualif-b /garden-qualif/next bundle
```

This only builds files. Keep the output private because the initramfs
may contain the debug pairing. For the test the firmware's selector
branch uses the bundle's `garden8.img` and `trial.txt` and loads
`garden.cpio` at `0x02000000` instead of `followkernel`. Keep the reset
target, 15 s watchdog, retained branch and Pi OS escape intact. Verify
those routes and all files before any boot. See the [hardware measurements](../../../docs/measurements/pi5-firmware-payload.md).

## Limits

This assumes the firmware and loader are trusted and the card honors
completed writes. The digest detects damaged data. It does not authenticate
a replaced loader. The prototype supports the measured MBR, 4 KiB ext4
blocks, 256-byte inodes, 32-byte group descriptors and a single initialized
extent. Keep that allocation fixed. It cannot replay a journal, recover
from a broken controller or provide durability on a card that acknowledges
volatile writes. A clean halt with a spent ticket tests the persistent
decision, not interruption during the write itself. Qualify hard power
cuts and filesystem recovery before considering adoption. The production
installer, upgrade, retry and restore commands do not manage these bundles.

## Early panel trial

The optional [RP1 DSI patch](early-panel.patch) applies only to the
Raspberry Pi Linux revision `b68af3acd8894101cbe9da72a6c22402bd7b5fb9`
pinned by `linux/build.sh`. The patch uses exact line positions. From
the Garden repository root, use a **separate** copy of that configured
kernel tree on the case-sensitive build volume. Verify the unmodified
files before applying it.

```sh
(
  set -e
  cd "${TREE:?set TREE to the disposable kernel copy}/drivers/gpu/drm/rp1/rp1-dsi"
  shasum -a 256 -c <<'SUMS'
b8ed97f4395ab71c9f9014f38d9268d1e9da5eee24c6a424241c3fd2c8ffec40  rp1_dsi.h
b4d00056de14e4f98eb8b582f2bb32eb8936594ac177d7d4abed15b432c1a325  rp1_dsi.c
SUMS
) && patch -p1 -d "$TREE" <host/pi5/loader/early-panel.patch
```

Rebuild `Image` with the same Pi configuration and toolchain. The
kernel is part of the bank identity. Prepare both selections again on
a private test store before packing the new B. Keep retained A unchanged.
The regular Garden build does not apply this patch. See the
[measurements and remaining checks](../../../docs/measurements/pi5-early-panel.md).
