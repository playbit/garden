# 2026-12-17, replacing just the inactive Garden foundation

**Two independent boot volumes fit in the same 4,224 KiB as one
shared volume.** Each held one compressed EFI file. Replacing one
left the other byte-identical, including all filesystem metadata.
A staged root change needed no boot volume writes at all.

[Milestone 12 toward 14](../machines_plan.md#upgrading-a-foundation).
Garden `ce071c76`, Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host
pages. Virtualization.framework for preparation. QEMU 11.0.3 TCG,
EDK II stable202408, 2 CPUs, 512 MiB, Linux 7.3.3 arm64 with 4 KiB
pages, EL0 cells, no nesting. All disks and firmware variables were
disposable files. [Replay the original study at 083419a2](https://github.com/playbit/garden/tree/083419a2341d5aec2311e6913073f65842ff6c08/tools/boot-study)
or [boot an ordinary disk](../running.md#boot-an-arm64-virt-disk).

## One boot file per foundation

Use the [firmware trial setup](uefi-trials.md) with each boot entry
naming a GPT partition by unique GUID and extent, followed by the same
file path `\EFI\BOOT\BOOTAA64.EFI`. The entries carried **no load
options**. The disk provided Linux and its initramfs in a single EFI
file. Firmware selected only a foundation. No source selection, root
digest, ordinary application, toolkit or compiler went into firmware
configuration. No host kernel, archive or command line was supplied.

I used the repository kernel build in a scratch directory with
`CONFIG_EFI=y`, `CONFIG_EFIVAR_FS=y`, `CONFIG_EFI_ZBOOT=y` and
`CONFIG_CMDLINE="console=hvc0 store=/dev/vda2"`. Give
`CONFIG_INITRAMFS_SOURCE` the absolute path of the uncompressed
413,696-byte test cpio and build both `Image` and `vmlinuz.efi`.
The latter uses the kernel's own EFI decompressor. Use
`CONFIG_KERNEL_GZIP=y` or `CONFIG_KERNEL_ZSTD=y` and put the
corresponding compressor on the kernel build path. The archive
contained Bedrock, the launcher, the temporary test init, console
and mount points. The probe handled the two test EFI entries, a
bounded copy and the handoff to Bedrock. Linux had no FAT driver.

| File or files | Payload bytes |
|---|---:|
| Previous EFI Image and ordinary external archive | 5,389,824 |
| Single Image with this experiment's archive | 5,374,464 |
| Single EFI file, gzip | 2,392,576 |
| Single EFI file, Zstandard | 2,089,472 |
| Zstandard with the 88,194-byte trusted first cell also present | 2,134,528 |

The last row is a capacity test. The probe booted. I did not switch
the running system to the added copy of the first cell. The separate
[installed bootstrap experiment](foundation-root.md) measured the
actual Bedrock at readiness with a different first cell. Its archive
sizes and store I/O belong to that experiment.

A 2 MiB FAT volume ran out of room for the 2,089,472-byte file.
With mtools 4.0.50, 512-byte sectors, one sector per cluster and
hidden sectors set to the partition LBA, a 2,064 KiB FAT12 volume
held it with 512 bytes left (fit only). The 2,112 KiB FAT16 test
volume left 46,592 bytes, or just 1,536 with the first cell added.
The 3 MiB FAT16 volume left 719,360 bytes even with gzip.

## Where the root comes from

```mermaid
flowchart LR
    F[UEFI] -->|HD 1 and fallback path| A[Foundation A]
    F -->|HD 3 and fallback path| B[Foundation B]
    A -->|Current in this test| S[One Garden store on partition 2]
    B -->|Staged in this test| S
    S -->|Checked local launch| G[Counter and its committed visits]
```

Use [the earlier counter](qemu-boot.md) with the same persistent
integer and two revisions of the same entry. Print the revision
letter before the visit. On the Mac VM confirm A, then stage B in
a management boot without activating it. I used these two existing
store locations as a test double for the installation owner's two
selections. A took the default path. After B had actually booted,
its probe used Bedrock's existing internal `slot=2` resume argument
to exercise the staged root. This test-only shortcut skips the normal
choice of slot. Neither firmware entry knows the slot number.
I changed no store records directly and added no prepared-program format.

On a separate stopped copy I extracted only partition 2 for a Mac
management boot and staged revision C. I copied that stopped store
back to the same offset. The resulting QEMU runs were offline.

| Firmware choice | Selected program | Committed visit |
|---|---|---:|
| B | B, `6a705088…` | 2 |
| A after restaging | A, `4c8f21bd…` | 3 |
| B again | C, `f4d92234…` | 4 |
| A again | A, `4c8f21bd…` | 5 |

The SHA-256 of every disk byte outside the store, in order, remained
`489d2c6e8a26e21fa85f51f7399cab057698ad1582e213623cff795a535dc52e`.
The firmware entries and both EFI files were independent of this change.

**Slot position cannot establish approval.** Before staging B the trial
slot still held A. Booting B on that copy ran A's program to readiness.
On an empty store the same probe powered off without launching a root.
The owner must check the exact selected pair and refuse a stale binding.
The experiment leaves authorization, durable per-foundation selection,
retention and useful-work confirmation to the owner. It exercises no
change to the trusted bootstrap, prepared program or collection rules.

## Shared FAT or separate volumes

I reserved 4,224 KiB in either arrangement, plus the same 510 MiB raw
store and 1 MiB at each end of the disk. Both used the standard Linux
EFI stub and existing UEFI boot manager.

* **One fixed FAT16 volume.** Preallocate two 2 MiB files. A 1,536-byte
  spacer aligned their contiguous data to 4 KiB in this layout. Pad the
  unsigned test payloads with zeros to the file length.
  A stopped host copy wrote half of B's extent and then replaced it
  completely. All bytes outside each write compared equal, including
  the entire filesystem metadata. A ran visits 2 and 3, the new B ran
  visit 4 and A resumed at 5. These unsigned files worked with this
  firmware. Each left just 7,680 bytes inside its extent. The first-cell
  capacity test exceeded that by 37,376 bytes despite 77,824 free bytes
  elsewhere. Updating this way depends on stable extents and exact sizes.
  An ordinary FAT write had [updated shared metadata](uefi-trials.md#updating-a-boot-filesystem).
* **Two 2,112 KiB FAT16 volumes.** Put the first ESP at LBA 2048,
  the store at 6272 and the second ESP at 1050752. The kernel provided
  the partition bounds. The guest wrote 2,166,784 bytes including one
  extra 4 KiB write. A, replaced B and A ran visits 2, 3 and 4. The
  guest and host both verified the entire replacement. No fixed file
  extents or FAT implementation in the guest were required.

## Replacing in either direction

For the longer run I used 3 MiB per ESP and a 518 MiB GPT disk.
The ESPs began at MiB 1 and 514. I built four gzip files with
different probe identifiers. Both kernel and Bedrock versions stayed
compatible. A new identifier changed the EFI file's digest. The
partition GUIDs and paths never changed.

During the copy only, QEMU attached a read-only prebuilt FAT volume
as an input. The guest checked its running entry against the default,
required no pending one-shot and checked both lengths. It opened only
the opposite boot partition for writing. I logged disk writes using
[the same QEMU block driver](uefi-trials.md#power-loss-and-hangs).

| Guest writes, in order | Bytes | Then |
|---|---:|---|
| Zero the inactive volume's first 4 KiB | 4,096 | Flush |
| Copy the rest of that volume | 3,141,632 | Flush |
| Restore its new first 4 KiB | 4,096 | Flush and compare the full volume |

Each direction cost 3,149,824 bytes. Every logged disk write was inside
the inactive partition. On shutdown I compared the replacement with its
source and **every byte outside it** with the pre-copy disk. Both GPTs,
the entire working filesystem including its metadata, and the Garden
store were unchanged during copying. A separate firmware variable write
armed the trial only after checking the replacement.

On the same disk, A ran visit 2, the new B ran visit 3 once and
A resumed at 4. After a second trial with test approval, B ran visit
5 as default. The new A ran visit 6 once and B resumed at 7. After
the reverse approval A ran visit 8 as default. As in the earlier
trial, a console action simulated the owner's approval.

I constructed three interrupted states on stopped disk copies from the
old and new bytes. I left the header invalid with none, half or all of
the body written. I booted each with saved variables and again with
fresh ones. While replacing B all six copies ran A. While replacing A
all six ran the confirmed B replacement.
The installed counters reached visits 3 and 6 respectively.

The first write matters on this firmware. With blank variables and
a half-overwritten but recognizable first volume, EDK II tried the
mixed EFI file and ended in its shell. With freshly rebuilt files
at `0c631bb4` the same half-copy instead stalled at a synchronous
exception after exiting boot services. Neither reached a probe.
Clearing the first 4 KiB let it reach the second volume.
This is a FAT16 observation on this VM.
It assumes the underlying device respects completed flushes. It does
not prove atomic publication on hardware or cover recovery of a
header from a backup.

**After publication, a lost default can still start an unconfirmed
foundation.** With both headers valid and variables erased, EDK II
chose partition 1 in both directions, including the newly written A
before a trial was armed. Firmware fallback cannot infer approval.
A device needing that guarantee must check a trusted local decision
before ordinary launch or use independent recovery. Keep a reset
source outside the candidate.

## First production step to consider

Start with a disk boot test for arm64 virt. Build one compressed Linux
EFI file with its own initramfs per foundation. Use two prebuilt EFI
System Partitions (ESPs) and one raw Garden store. Budget 3 MiB per ESP
for this fixture and remeasure on each target. Keep the Mac runner's
direct boot and keep the console and store location target-specific.

* **Firmware selects a foundation.** A single file retires the earlier
  [separate kernel and archive](uefi-boot.md#repeat-the-disk-boot),
  their pairing by filename and the per-entry `initrd=` arguments on
  this path. A whole inactive partition can be replaced without fixed
  file extents, guest FAT code, GPT edits or a custom loader.
* **The installation selects the root.** Use the
  [installed bootstrap](foundation-root.md) and a local selection for
  each foundation. A [prepared result](../system.md#prepared-programs)
  can arrive with an application or come from a local or remote builder.
  Verify compatibility and approval locally. Retain the exact program,
  dependencies and return choices in Garden storage. Changing those
  choices, distributing an application or provisioning a compiler needs
  no ESP or firmware edit. Ordinary disk boot can omit the loader's
  [preparation programs, compiler files and asset bundle](../../Makefile#L992-L1006).
  Retain setup and recovery. Retire [slot-driven Bedrock replacement](../../bedrock/boot.c)
  only when every supported installation boots its own verified bootstrap.

Defer unattended replacement. Before arming `BootNext`, verify the
inactive copy and its retained selection. Change `BootOrder` only after
the owner confirms the actual running pair and useful work. First test
lost variables, independent reset and device flushes on the target.
The experiment provides neither authenticated confirmation nor a
hardware power-loss guarantee.
