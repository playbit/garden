# 2026-12-17, an installed arm64 virt disk

[Milestone 12 toward 14](../machines_plan.md#boot-media-by-target).
[Build the disk or repeat the test](../running.md#boot-an-arm64-virt-disk).
Garden at `bbce1bf5` with this test, Apple M5 Max (Mac17,7), macOS
27.2, 16 KiB host pages. Virtualization.framework for preparation.
QEMU 11.0.3 TCG, EDK II stable202408, arm64 Linux 7.3.3, 4 KiB pages,
EL0 cells, no nesting. Two virtual CPUs and 512 MiB. Disposable files.

## Disk and console

| GPT partition | Start | Capacity | Contents |
|---|---:|---:|---|
| 1 | 1 MiB | 3 MiB | B at `\EFI\GARDEN\B.EFI` |
| 2 | 4 MiB | 256 MiB | Raw Garden store |
| 3 | 260 MiB | 3 MiB | A at `\EFI\BOOT\BOOTAA64.EFI` |

264 MiB total including one MiB at each end. Bedrock refused a
64 MiB store. The [minimum](../../lib/ostore.h) is 65,536 pages.
Host mtools 4.0.50 formatted each EFI System Partition as FAT16.
Each held one 2,413,056-byte gzip EFI file with 698,880 bytes free.
Before compression each initramfs occupied 411,136 bytes including
Bedrock as `/init` (407,240 bytes), the 2,824-byte launcher, console
and mount points. Garden needs neither a FAT driver nor access to
firmware variables.

Both kernels share the Mac recipe and mapping hook. Only the disk
build enables EFI, its built-in decompressor, the PL011 UART, an
embedded archive and a default command line naming `/dev/vda2`.
The UART carries the Linux banner, Bedrock and the counter. Ordinary
boots need no console input, external kernel or initramfs, host
directory share, network, application list, asset bundle or compiler.

## One store and two revisions

```mermaid
flowchart LR
    F[EDK II] -->|Default or fallback| A[Linux A and initramfs]
    F -->|BootNext| B[Linux B and initramfs]
    A -->|Bedrock| S[Partition 2]
    B -->|Bedrock| S
    M[Mac preparation VM] -->|Stage and activate while stopped| S
    S -->|Confirmed selection| C[G first cell]
    C -->|Start| R[Counter]
    R -->|Commit visits| S
```

The preparation VM imports a small G program and its source dependencies,
stages by root hash and activates offline. For the second revision it
edits one function in that same source graph. Only partition 2 travels
to the Mac VM and back. The test hashes **all** bytes outside it,
including FAT metadata and both GPTs, before and after the change.
They matched. This check caught a draft image whose primary partition
table started immediately after the 92-byte header. Firmware repaired
it from the backup on first boot. Each header now occupies a full sector.

| Boot in order | Linux | G revision | Committed visit |
|---|---|---:|---:|
| First activation on Mac | Direct | 1 | 1 |
| Cold start and offline restart | A | 1 | 2, 3 |
| Activate edit on Mac | Direct | 2 | 4 |
| Restart with only the store changed | A | 2 | 5 |
| One-shot trial, then restart with the same variables | B, A | 2 | 6, 7 |
| Second trial with faulty load options | B | None | No write |

Check the stage receipt against the UART log on **each** successful
QEMU boot. Linux releases `7.3.3-garden-a` and `7.3.3-garden-b`
distinguish the kernels. Both embed the same Bedrock. Require one
[self-hash](../../bedrock/boot.c) from `/init`. A second Bedrock
executed from the store would invalidate the run. Require the checked
init hash, first cell 11 from the confirmed current slot, G code and
binary hashes, cell 0 started by 11, the expected counter, readiness
and both clean exits. These are observations on a controlled VM.
A release suffix and console log cannot authenticate a kernel.
I read both EFI files back from the finished disk with `mtype` and
compared them with the build outputs. The files include build times.

| Identity | SHA-256 prefix on this build |
|---|---|
| Linux A and B with their archives, on disk | `9842e1a827ac3a56`, `44c505f9c35f9553` |
| Bedrock | `d608742591966906` |
| G first cell (88,194 bytes) | `a2b9be949a787faa` |
| Root 1 and binary | `c16346babefd89db`, `f1f0c4e927243f30` |
| Root 2 and binary | `89daa4d75a7857e0`, `3962cc1d716a3a92` |

## Reset and lost variables

A is deliberately last. In the [previous study](isolated-boot.md)
both volumes had the fallback filename. Fresh variables could then
select the first partition before its trial. Keeping that filename
only on A lets this firmware find A when it has lost its entries.
The explicit B path still works for a trial.

The test uses the stock EDK II shell on a scratch FAT disk to make
private variable flash. `BootOrder` starts with 001A. Only `BootNext`
names 001B for the next boot. Neither option contains a Garden root.
For the failed trial, give B `console=ttyAMA0 rdinit=/missing
root=/dev/vda4 panic=0`. Linux panics trying to mount a nonexistent
fourth partition. The independent host deadline expires after 45 s,
kills QEMU and leaves the same disk and writable flash for restart.

From the identical post-panic disk, the following independent restarts
all reached revision 2 at visit 8. The panic itself left the **entire**
disk unchanged.

| Boot files | Variable flash | Result |
|---|---|---|
| Only A has the fallback name | Kept after B | Explicit 001A |
| Same | Reset to stock | A by fallback |
| Copy with B's same EFI bytes also at the fallback name on partition 1 | Reset to stock | B without a trial |

### Separate controls

I also simulated a stale explicit entry on the ordinary disk. On a
copy after visit 9, keep the normal trial setup's two paths but omit
`BootNext` and set `BootOrder` to `1b001a00000001000200`. EDK II ran
001B and B committed visit 10. Only A had the fallback filename.
This is enough to bypass the filename precaution without changing
either volume.

On a separate copy after visit 9, I repeated the failed trial with
reboots enabled. I replaced `-serial stdio -monitor none -no-reboot`
with `-serial file:uart.log -qmp stdio`. After `qmp_capabilities` and
a fixed 40 s from launch, I sent `system_reset` without consulting
the UART. QEMU reported `host-qmp-system-reset`. In the same process,
B's panic was followed by A, the same Bedrock and first cell, revision
2 and visit 10. The guest shut down 7.27 s after reset in that run.
With an empty store, A reached Bedrock and reported no root. A host
can supervise a VM before any guest driver runs. Neither control
qualifies an unattended device watchdog.

## Boundary for an update

Keep the sole fallback on a known working A for this disk. B's explicit
path avoids accidental discovery here. It cannot protect against a
stale entry naming B, direct launch or reuse of A's volume for the
next candidate. A reset after lost variables can launch a perfectly
functional **unapproved** kernel, even one that passes every G check.

Today both kernels consume the same confirmed slot. The G first cell
comes from that slot and [starts the checked root](../../src/sys/bootstrap.g).
The test uses the CLI, stage receipts and console reports. It never
decodes the store or overrides slot choice. G4 still owns admission,
bootstrap selection, retention and any future per-foundation selection.

Before unattended use, keep durable local approval for the exact
foundation and selected build independent of firmware variables.
Distinguish a fresh, authorized trial from an ordinary boot and refuse
an unknown pair before launching the normal root. If the kernel itself
is untrusted, enforce that decision before handing it control. Preserve
a known recovery path when variables disappear. Confirm only after
checking what ran and the root's useful result. Target reset and
power-loss durability still need qualification. No update or confirmation
service runs on this disk.
