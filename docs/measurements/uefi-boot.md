# 2026-12-17, Garden from a UEFI disk on QEMU virt

**Two files and two partitions sufficed.** EDK II started Linux from
the FAT32 EFI System Partition (ESP). Linux loaded the small archive
from that partition. Bedrock resumed the installed program on the raw
second partition. The firmware could try another kernel once and return
on reset even when the trial never ran Bedrock.

[Milestone 12 toward 14](../machines_plan.md#boot-media-by-target),
Garden `ad3ac7e2`. Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host
pages. Virtualization.framework for preparation and direct cross-checks.
QEMU 11.0.3 TCG, EDK II stable202408, arm64 Linux 7.3.3, 4 KiB guest
pages, EL0 cells, no nesting. Disposable files throughout. No changes
to Garden, the installed root, its selection protocol or store format.

## What booted

| Boot | Input | Committed visit |
|---|---|---|
| Mac VM | Stage and activate the counter on the whole 510 MiB disk | 1, current confirmed |
| QEMU direct, twice | Copy that stopped store into GPT partition 2 once | 2, 3 |
| QEMU firmware, twice | Populate partition 1 on a copy after visit 3 | 4, 5 |
| QEMU firmware, smaller disk | Fresh GPT around a copy after visit 1 | 2, 3 |

The counter commits before writing its visit and signaling ready.
The four successive QEMU starts opened store generations 15 through
18. Each found `/dev/vda2` (534,773,760 bytes), the same current root
`d8cea5fc…`, its 88,194-byte first cell and 94,748-byte program. Each
logged G root readiness and cell 11 exit 0. SHA-256 before and after
each firmware run changed only for the store. I checked the first MiB,
the whole ESP, partition 2 and the final MiB separately.

| Payload | Bytes |
|---|---:|
| Shipped Image, also size of same-recipe control rebuild | 4,913,160 |
| Image with Linux EFI stub | 4,981,248 |
| Five-entry uncompressed archive | 408,576 |
| **A, ordinary disk boot** | **5,389,824** |
| B, EFI Image and archive with stripped Bedrock | 5,342,720 |
| **Both ordinary foundations** | **10,732,544** |
| Optional guest compiler and SDK archive | 35,579,904 |
| Optional management cells and matching build grants | 1,489,408 |
| **A plus B with maintenance available on B** | **47,801,856** |

These are file lengths. The existing 256 MiB ESP on a 768 MiB disk
had 261,976,064 bytes free with A and 256,630,784 with both. Retaining
A while keeping B costs about 5.4 MB. Adding B to A used 5,345,280
allocated bytes with 2 KiB clusters. The maintenance disk had
219,559,936 free. A **548 MiB** disk also booted with 1 MiB at each
end, a 36 MiB FAT32 ESP (512-byte clusters, 31,760,384 bytes free
with A) and the same store capacity. That ESP fits two ordinary sets
but cannot also hold the toolkit. Neither partition size is a lower
bound. Firmware code and per-VM variables occupied two separate
64 MiB pflash files in QEMU, outside the installation disk.

## Repeat the disk boot

1. Build Garden and repeat the [direct control](qemu-boot.md#repeat)
   through visit 3. Keep a stopped copy. The archive contains `/dev`,
   `/dev/console`, `/proc`, the 2,824-byte launcher at `/cell` and
   404,800-byte Bedrock at `/init`. No application list, compiler,
   system asset bundle, network, host share or root override.
2. In a disposable copy of [the kernel build](../../linux/build.sh)
   use the pinned tarball and Garden hook, Homebrew clang 23.1.5 and
   add `CONFIG_EFI=y` to [garden.config](../../linux/garden.config).
   GPT support was already enabled. The one request enabled nine
   symbols including the [EFI stub](https://docs.kernel.org/admin-guide/efi-stub.html).
   Keep ACPI off in QEMU for the device tree. With default ACPI I
   saw firmware start the image but no init or visit within 18 s.
   Firmware reads FAT. Linux needs no FAT driver here.
3. For generic EFI boot, pass the following load options in a firmware
   entry. For automatic boot from blank variables I also built A with
   this default in the kernel fragment. The default added zero bytes
   to the Image length. Leave `CONFIG_CMDLINE_FORCE` off.

```text
console=hvc0 driver_async_probe=virtio-pci store=/dev/vda2 initrd=\ROOT.CPI
```

```text
CONFIG_CMDLINE="console=hvc0 driver_async_probe=virtio-pci store=/dev/vda2 initrd=\\\\ROOT.CPI"
```

4. Put A and the archive on FAT32. The following assumes a fresh
   directory with the stopped direct disk, rebuilt Image and archive.
   Both QEMU invocations use the same disk and variables.

```sh
cp -c garden.raw uefi.raw
mkfile -n 256m esp.fat
mformat -i esp.fat -F -H 2048 -v GARDEN ::
mmd -i esp.fat ::/EFI ::/EFI/BOOT
mcopy -i esp.fat fallback.Image ::/EFI/BOOT/BOOTAA64.EFI
mcopy -i esp.fat root.cpio ::/ROOT.CPI
dd if=esp.fat of=uefi.raw bs=1048576 seek=1 conv=notrunc
fw=/opt/homebrew/share/qemu
cp "$fw/edk2-arm-vars.fd" vars.fd
for visit in 4 5
do
  qemu-system-aarch64 -machine virt,accel=tcg,gic-version=3,acpi=off \
    -cpu max -smp 2 -m 512 -no-reboot -display none -monitor none \
    -serial file:uart.$visit -nic none -device virtio-serial-pci \
    -chardev stdio,id=con -device virtconsole,chardev=con -device virtio-rng-pci \
    -drive if=none,file=uefi.raw,format=raw,id=store -device virtio-blk-pci,drive=store \
    -drive if=pflash,unit=0,readonly=on,format=raw,file="$fw/edk2-aarch64-code.fd" \
    -drive if=pflash,unit=1,format=raw,file=vars.fd
done
```

The command supplies no kernel, archive, device tree or command line.
The firmware fallback path needs no shell script. In separate shell
controls, renaming the original Image to `.EFI` gave `Unsupported`.
The EFI-only rebuild ran twice from `startup.nsh` with the options
above, and twice more without `driver_async_probe`. I kept the Mac
probe setting for the other comparisons.

A one-file alternative also ran visits 4 and 5. A disposable EFI
wrapper carried the unmodified Mac kernel, the same archive and a
7,856-byte QEMU device tree. Total 5,331,456 bytes. Saving 58,368
bytes cost a custom [arm64 handoff](https://docs.kernel.org/arch/arm64/booting.html),
a fixed 512 MiB board description and fixed kernel, tree and archive
addresses. One placement already failed firmware allocation. I would
use the Linux stub.

## Trial outside the kernel

```mermaid
flowchart LR
  F[EDK II] -->|BootNext consumed| B[B.EFI and TRIAL.CPI]
  B -->|Panic before init, reset| F
  F -->|BootOrder A| A[BOOTAA64.EFI and ROOT.CPI]
  A -->|Bedrock| S[Same installed store]
  B -->|If init works| S
```

A stayed at the fallback path. B used the EFI-only rebuild and
a 361,472-byte archive. I stripped the same Bedrock ELF and restored
its 16-byte `GRDNSV01` trailer, retaining store range 7–7. This changes
identity without testing a new store version. I preallocated contiguous
B files, wrote only their data extents, flushed and checked SHA-256 by
readback. Copies after each half-write model interrupted payload writes.

I used EDK II's shell on a separate scratch disk to prepare disposable
variables. Entries 001A and 001B used short file paths and UTF-16 load
options, with B pointing to its own archive. I set BootOrder to A and
BootNext to B. The [UEFI boot manager](https://uefi.org/specs/UEFI/2.10_A/03_Boot_Manager.html)
consumes BootNext before handing off. The trial disk had no shell script.

| Stopped copy or reset point | Observation |
|---|---|
| Half B kernel, then complete kernel and half B archive | Each copy started A, visit 4 |
| B with `rdinit=/absent panic=0` | Kernel panic before `/init`. Killed QEMU at 18 s. All four disk regions unchanged |
| Restart that disk and its exact variable file | Firmware started 001A, visit 4 |
| Working B once, reset before changing order | 001B visit 4, then 001A visit 5 |
| Instead supply confirmed order B,A after that trial | 001B visit 5 |
| Discard variables after that boot | Default path A, visit 6 |

The confirmed order was a separately prepared variable file substituted
while stopped. This tests both sides of selection and confirmation.
It does not test torn FAT metadata, an interrupted variable write,
a watchdog or automatic approval. A hang still requires a reset.
A fixed fallback survives lost variables only while its files and a
compatible installed root survive. Do not overwrite it during a trial.

## Maintenance on demand

I repeated the one-shot B boot on another copy with 2 GiB guest RAM.
The same ESP held both ordinary sets, plus two uncompressed archives
made with `gen_init_cpio`. SDK used [the build's](../../Makefile)
`_build/cc-files`, including the worker, guest LLVM, objects and SDK
digest. ADMIN used the three Garden directories, C init, gateway and
Source from `loader.list`, plus the 224-byte build grants regenerated
for B. B's maintenance entry used the same console and store arguments
followed by this single line.

```text
initrd=\TRIAL.CPI initrd=\ADMIN.CPI initrd=\SDK.CPI buildworker=1 gateway=0 source=1 first=2 -- /garden/_build/apps/gateway.g.bin /garden/_build/apps/source.bin /garden/_build/apps/init.bin
```

The agent used virtio serial port 1 and a private socket supplied a
fresh 32-byte cache key on port 8 after Linux brought up the worker.
QEMU warned about adding port 8 during firmware startup. The guest
subsequently compiled and linked successfully. Without the key device
the build port was withheld. With A's grants and B's Bedrock,
[the manifest check](../../bedrock/boot.c#L214-L224) stopped boot with
`Bedrock differs from boot manifest` and all disk digests unchanged.

With matching grants, `garden src build system.main main` matched
the same operation in a Mac VM on a separate copy, 94,732 bytes,
SHA-256 `2aff413f7b3afa954e900bda81dc69e75d5ef741fe064f6cfaf7f4419ad5a3fa`.
This compares two explicit builds, separately from the staged binary.
After halt, the same disk and variables resumed A at visit 4 with
512 MiB and neither maintenance port. A separate shell boot with
the original Bedrock and its matching grants also compiled successfully.

With this split, two different complete development sets would occupy
84,871,168 file bytes. Sharing an identical SDK archive would reduce
that estimate to 49,291,264. Keep grants with the matching management
set. Reuse an SDK only after checking exact identity and compatibility.
I used the same compiler release throughout. These tests leave durable
key provisioning and authentication of a replacement set open.

## What to change first

Enable `CONFIG_EFI=y` on the shared arm64 virt kernel (+68,088 bytes)
when adding a disk boot test. Keep the existing direct Mac boot. On
one whole-store clone the stock, EFI-only and fallback kernels booted
successively under `vzrun` with the same small archive, no `store=`
and visits 2, 3 and 4. The EFI-only Image works on both targets with
explicit load options. Keep blank-variable defaults, firmware, device
tree or board drivers, console and store location specific to the
target. In particular, avoid baking `/dev/vda2` into the common kernel.
That path assumes one disk in this fixture. Pi boot remains untested.

**A root reaching ready cannot by itself confirm a new Bedrock.**
On ordinary B boots the 357,776-byte `/init` identified itself as
`068b1489…`, then [executed the installed root's pinned Bedrock](../../bedrock/boot.c#L580-L609)
`177f8e0f…`. Maintenance ran B directly. A build-enabled boot refuses
that switch. Check the actual foundation and installed program
separately, including a local build on development installations.
Preserve the last working foundation and compatible root independently
of ordinary G4 choices. Before allowing a trial, require an authorized
complete set and a store both versions can still open after writes.
No incompatible migration, firmware-update machinery or G4 changes
were exercised here.
