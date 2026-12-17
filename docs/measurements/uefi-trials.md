# 2026-12-17, changing the default from a running Garden guest

**Use the firmware's one-shot entry and keep the working boot files
out of the write path.** On QEMU virt the guest could arm B with one
`BootNext` write and make B persistent with one `BootOrder` write.
This depended on writable, persistent firmware variables. For a
replaceable foundation I would test two small, independently written
boot volumes on the target. A shared FAT volume worked for ordinary
resets, but even overwriting a fixed-size file touched metadata that A
needed to start.

[Milestone 12 toward 14, foundation upgrades](../machines_plan.md#upgrading-a-foundation).
Same Garden build as the [disk boot control](uefi-boot.md), measured at
`ed6c9dbc`. M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages. Mac VM
preparation, QEMU 11.0.3 TCG with EDK II stable202408, arm64 Linux
7.3.3, 4 KiB guest pages, EL0 cells, no nesting. Disposable raw files
and private pflash copies. No network, toolkit, compiler partition,
custom EFI application or host-supplied kernel, archive or command line.

## What the guest did

```mermaid
flowchart LR
  A[Working A] -->|Verify inactive B then set BootNext| F[EDK II]
  F -->|Consume before transfer| B[Trial B]
  B -->|Reset without confirmation| A
  B -->|Guest writes BootOrder B then A| D[Default B]
  D -->|Try A once and confirm| A
```

The previous experiment substituted a prepared variable file for
confirmation. This time a disposable Linux init mounted
[efivarfs](https://docs.kernel.org/filesystems/efivarfs.html) directly.
Adding `CONFIG_EFIVAR_FS=y` to the EFI fallback configuration left
the Image at 4,981,248 bytes. It needed neither sysfs nor Linux FAT
support. The 413,696-byte test archive added 5,120 bytes to the
ordinary archive. A and B used the same kernel build, distinct probe
identities and unchanged production Bedrock. The probe could hand off
to Bedrock as PID 1 with `store=/dev/vda2`.

1. Install two active EFI load options once. 001A names the fallback
   `\EFI\BOOT\BOOTAA64.EFI` and `\ROOT.CPI`. 001B names `\B.EFI` and
   `\B.CPI`. Use the previous console and store options, short file
   paths and UTF-16 load options. Give each path a unique match on
   the one test disk. Keep B out of the normal order while preparing it.
2. From A, write 001B as a little-endian 16-bit `BootNext`. Each
   efivarfs write starts with the four-byte attributes value 7. Close,
   reopen and compare. In B read `BootCurrent` 001B, `BootNext` absent
   and A still first. [UEFI's boot manager](https://uefi.org/specs/UEFI/2.10_A/03_Boot_Manager.html)
   consumes the choice before handoff.
3. On explicit test approval from the console, the matching B probe
   changed `BootOrder` from 001A,0000,0001,0002 to
   001B,001A,0000,0001,0002 and checked readback. Those trailing
   numbers belong to this VM. Preserve the machine's unrelated
   entries. Subsequent B boot ran the installed counter at visit 2.
   B armed A once. A restored the original order. A resumed at visit 3.

**This tests the firmware commit only.** The test approval stood in
for the owner's checks. The probe wrote the order before a subsequent
boot ran the counter. It did not implement approval after G readiness.
BootCurrent identifies a load option. It cannot attest to the code that ran. The earlier
[Bedrock handoff](uefi-boot.md#what-to-change-first) is why the owner
must confirm the actual foundation and its own checked root before
changing the firmware default. Neither trial nor return edited G4.

## Power loss and hangs

I logged pflash with [QEMU blklogwrites](https://github.com/qemu/qemu/blob/master/block/blklogwrites.c).
For each stopped run I applied the writes in order to its starting
variable file and checked that the reconstruction matched the final
file byte for byte. I booted a fresh copy at each indicated boundary,
including partial variable records. Four unrelated startup writes
preceded these operations. Each changed pflash write here was 4 KiB.

| Operation | Copies booted in write order | Result |
|---|---|---|
| A arms B, before and after each of three writes | A A A B | B selectable only after the last write |
| B trial, immediately before and after consumption, then five writes to confirm B | B A A A A B B | The first copy still had its one attempt. The next four kept A |
| A trial returning from B, same seven points | A B B B B A A | B remained default until the new order became valid |

All 18 boots reached the expected probe, counter, G readiness and
cell 11 exit 0. Return trials used a store copy after visit 3 and
committed visit 4. No sector tearing inside a pflash write, variable
store reclamation or physical flash durability is inferred.

| Fault | Observed outcome |
|---|---|
| B's EFI header erased | EDK II failed to load B and started A in the same boot |
| B panicked before init or stopped responding inside init | A host deadline killed QEMU at 19 s. Relaunch with the same disk and variable file started A at visit 2 in both cases |
| Private variable writes discarded on every exit | B ran twice. Both times Linux saw BootNext absent |
| Armed variable flash made read-only | EDK II reported a NOR program error and asserted in BdsDxe twice. Neither foundation ran |

A reset source outside the candidate is necessary for unattended use.
The host timeout modeled that source. It did not test a hardware
watchdog. **This firmware did not guarantee a return to A on failed
variable writes.** Test storage and reset behavior per target before
enabling unattended trials. Keep independent recovery available.

## Updating a boot filesystem

On clones of the same 510 MiB store I replaced a 4,981,248-byte
inactive kernel from the running A probe. A test-only kernel with
`CONFIG_VFAT_FS`, code page 437 and ISO 8859-1 was 5,112,320 bytes
(+131,072). The extra replacement bytes in its initramfs were a test
input. I logged disk writes through unmount, replayed each complete
write and compared the result with the stopped disk.

| Linux operation, 36 MiB FAT32 volumes | Bytes written | Extra over kernel | Half payload or just after directory write | Damaged directory or volume header |
|---|---:|---:|---|---|
| Truncate and replace B on A's ESP | 5,140,992 | 159,744 | A both times | Neither boot reached A |
| Overwrite B in place, same length on A's ESP | 4,982,784 | 1,536 | A both times | Neither boot reached A |
| Truncate and replace B on its own ESP | 5,140,992 | 159,744 | A both times | A both times |

Each row used four separate resets. The damage model zeroed the
first 256 bytes of one 512-byte sector actually being written, leaving
the other half as issued. These were injected faults. **No ordinary
whole-write prefix damaged A.** Both A files still matched on every
shared-volume prefix. Even the same-length write updated the shared
root directory and marked the volume dirty then clean. Losing the
directory sector hid A from firmware. All writes on the separate
volume stayed within the inactive partition.

One shared ESP can work if its metadata stays immutable. Replaying
a direct half-copy into a known contiguous extent booted A. After the
full copy a trial ran B. That requires fixed placement, verified bounds
and space for future sizes. In this fixture B even shared a 4 KiB
block with the end of A's archive. Avoid making that allocation
convention part of the installation contract.

## Two small prebuilt volumes

A 524 MiB GPT disk used 1 MiB at either end, a 6 MiB ESP at MiB 1,
the same store at MiB 7 and a second 6 MiB ESP at MiB 517. Format
each with `mformat` using 512-byte sectors, one sector per cluster and
the partition's starting LBA as hidden sectors. These were FAT16,
accepted by this EDK II. The original 36 MiB FAT32 pair also worked.
Check the target's filesystem requirements before picking a size.

A guest without Linux FAT support copied a prebuilt inactive volume
from a temporary read-only input disk to `/dev/vda3`, flushed and
compared all bytes. QEMU logged 6,291,456 bytes and a flush. On halt
the host verified every byte outside that volume unchanged. The test
writer added 1,024 bytes to the probe archive. No input disk was
present on the subsequent boots. Prefixes of 512 bytes, 3 MiB and
6 MiB minus 512 bytes all started A. After the full write A armed B,
B changed the default and a fresh B boot ran the counter. This buys
isolation for 1,150,464 more bytes written than the FAT replacement,
without teaching Garden to edit a filesystem.

**Losing variables loses the choice.** In the two-ESP FAT32 fixture
with B confirmed, blank variables started A at visit 3. With A's
volume header damaged, intact variables still booted B. Blank variables
then reached the shell because only A had the default path. Adding a
second default path let firmware find B when A's header was unreadable.
With both readable it picked A. Damaging only A's archive instead
caused two consecutive pre-init panics, even with a valid B fallback.

Keep a known recovery path independent of a partition being reused.
Two boot volumes isolate preparation. They cannot reconstruct lost
approval or detect a kernel that loads and hangs. For this target the
smallest next production step is a disk-boot regression with the EFI
stub and efivarfs. Gate updates on target recovery tests. Keep the
toolkit optional and outside the selection protocol.
