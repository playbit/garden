# Measurements

Numbers from `apps/hello` (docs/project.md section 4). Synchronous = one slot, one
doorbell, one `KVM_RUN` return and re-entry per op. Batched = 1,000 pushed
`NOP`s per doorbell. Both are timed with `CNTVCT_EL0` inside the cell and
cross-checked against two host `CLOCK` calls. Every entry names the machine,
the host kernel, the host page size and whether the host was nested. Any
change on the cell-to-sv path gets a new entry (AGENTS.md section 2.5).

## 2026-11-05, M0, Mac, nested

| Item | Value |
|---|---|
| Machine | Apple M5 Max; Lima VM `garden`, named `os` at the time (`vmType: vz`, nested virtualization on), 4 vCPUs, 6 GiB |
| Host kernel | Ubuntu 24.04, Linux 6.8.0-147-generic, **4 KiB pages** |
| Nested | **yes**: macOS Virtualization.framework, then Linux KVM, then the cell |
| KVM | API 12, IPA size limit 40 bits, preferred target 5 (generic v8) |
| Counter | `CNTFRQ_EL0` = 24,000,000 Hz |
| Code | M0 as of the commit that added this file |

| Run | sync, ns per round trip | CLOCK cross-check | batched, ns per op | vCPU exits | wall |
|---|---|---|---|---|---|
| 1 | 33,220 | 33,220 ms for 1,000,000 | 35 | 1,001,033 | 33,258 ms |
| 2 | 33,680 | 33,680 ms for 1,000,000 | 35 | 1,001,033 | 33,719 ms |
| 3 | 33,436 | 33,436 ms for 1,000,000 | 35 | 1,001,033 | 33,475 ms |

Runs 1 and 2 used an `sv` built inside the VM with Ubuntu clang 18; run 3
used the `sv` built on the Mac with Homebrew clang 22 and no host headers
(M1 step 1, `sv/kvm_abi.h`), on the same VM. Batched is about 950 times cheaper per op than synchronous. The spec asked
for two orders of magnitude.

Baseline for the synchronous number: a four-instruction guest looping on a
doorbell store with the MMU off, no ring and no sv code, measured 33.4 to
34.5 µs per `KVM_EXIT_MMIO` on the same VM (three runs of 200,000 and
1,000,000 exits). The whole synchronous cost is the nested exit; the ring,
the validation and the result write add nothing measurable.

## Raspberry Pi 5, native

Pending: no Pi 5 was reachable when M0 was measured. docs/project.md expects
single-digit microseconds per synchronous round trip on the Cortex-A76.

## 2026-11-06, M1 step 2, the Garden host image on the Mac

The first boot of our own kernel and initramfs under Virtualization.framework
(docs/m1.md section 1). No cell runs yet: `sv` is `/init`, prints one line
and powers off. The targets in docs/m1.md 1.1 were `Image` under 6 MiB and
kernel boot to `sv` under one second.

| Item | Value |
|---|---|
| Machine | Apple M5 Max, macOS 27.2; `_build/vzrun` (Virtualization.framework, `VZLinuxBootLoader`, nested virtualization on), 4 vCPUs, 1 GiB |
| Kernel | Linux 7.3.3 (the stable release of that day), pristine, `tinyconfig` + `linux/garden.config`, **4 KiB pages**, built on the Mac by `linux/build.sh` with Homebrew clang 22 and lld 22 |
| Configuration | 486 options set in `.config`, 431 of them `=y` |
| `Image` | 3,913,736 bytes (3.73 MiB), uncompressed |
| Command line | `console=hvc0` |
| Code | M1 step 2 as of the commit that added this section |

| Run | kernel to `Run /init` (kernel clock) | `vzrun` start to exit 0 (wall) |
|---|---|---|
| 1 | 16.99 ms | 0.13 s |
| 2 | 16.64 ms | 0.11 s |
| 3 | 16.87 ms | 0.12 s |

The kernel clock starts when the kernel does; the wall number adds creating
the VM and the console output of `sv`'s line and the power-off. Nothing is
tuned yet: `tinyconfig` is `-Os`, and no option was removed for speed.

Two things the console shows that are not failures: the first line printed
is at about 16 ms (`clk: Disabling unused clocks`), because the virtio
console's backlog replay happens before the port joins the driver's console
list and the earlier lines are dropped; and the kernel's own `reboot: Power
down` never arrives, because the VM stops before that late write reaches
the device (a 200 ms grace period in `vzrun` after the guest stopped did not
recover it). `sv`'s line is written synchronously before the `reboot` call
and arrived in every run.

`linux/build.sh` from a clean tree (after `make mrproper`, tarball present)
takes 21 s wall on this machine; a second run with nothing changed takes
1.8 s and rebuilds nothing.

## 2026-11-06, M1 step 3, apps/hello on the Garden image

The first cell on the Garden image: `sv` is `/init`, the kernel is ours.
Same `apps/hello` and same cell-to-`sv` path as M0; only the host changed,
from Ubuntu's kernel in the Lima VM to our kernel booted directly by
Virtualization.framework. docs/m1.md acceptance 3 (from the shared
repository) and 4 (from the initramfs alone).

| Item | Value |
|---|---|
| Machine | Apple M5 Max, macOS 27.2; `_build/vzrun`, 4 vCPUs, 1 GiB |
| Host kernel | Linux 7.3.3, `linux/garden.config`, **4 KiB pages**, the Garden image |
| Nested | **yes**: Virtualization.framework, then our kernel's KVM, then the cell |
| Counter | `CNTFRQ_EL0` = 24,000,000 Hz |
| Code | M1 step 3 as of the commit that added this section |

From the share (`tools/run.sh apps/hello/hello.bin`, image read from
`/garden`):

| Run | sync, ns per round trip | CLOCK cross-check | batched, ns per op | vCPU exits | wall |
|---|---|---|---|---|---|
| 1 | 31,222 | 31,223 ms for 1,000,000 | 33 | 1,001,033 | 31,258 ms |
| 2 | 31,420 | 31,421 ms for 1,000,000 | 33 | 1,001,033 | 31,456 ms |
| 3 | 31,511 | 31,511 ms for 1,000,000 | 35 | 1,001,033 | 31,550 ms |

From the initramfs alone (`console=hvc0 -- /apps/hello.bin`, no share):

| Run | sync, ns per round trip | CLOCK cross-check | batched, ns per op | vCPU exits | wall |
|---|---|---|---|---|---|
| 1 | 34,162 | 34,162 ms for 1,000,000 | 35 | 1,001,033 | 34,199 ms |
| 2 | 32,637 | 32,637 ms for 1,000,000 | 33 | 1,001,033 | 32,673 ms |
| 3 | 33,450 | 33,450 ms for 1,000,000 | 36 | 1,001,033 | 33,490 ms |

`vzrun` start to exit 0 was 31.4 to 34.3 s wall, that is the run plus about
0.1 s of boot and power-off. The synchronous number is the same as under
Ubuntu in the Lima VM (33.2 to 33.7 µs in M0): the cost is the nested exit
through Virtualization.framework, and the guest kernel we boot does not
change it. The spread between the two tables is run-to-run noise on a
shared machine, not the share.

## 2026-11-06, M1 step 4, the window region in the stage-1 map

Step 4 adds a third level-1 entry to the cell's constant tables (the window
region) and two ops to `sv`'s dispatch, nothing on the doorbell path itself.
One `apps/hello` run on the Garden image afterwards, same machine and image
as the step 3 section: 31,005 ns per synchronous round trip, 33 ns batched,
1,001,033 exits, 31,041 ms wall. Inside the step 3 spread; no change.
`apps/memory` (create, map, write and read 1 MiB, the refusals) takes 17
vCPU exits and 9 ms of wall time.

## 2026-11-06, M1 step 5, two cells and the scheduler

Same machine and image as the step 3 section, plus `CONFIG_POSIX_TIMERS`
for the timeslice timer. One host thread, round robin, 10 ms timer ticks
when two or more cells run (docs/m1.md 2.4). Each tick that lands during
`KVM_RUN` is one more vCPU exit for the running cell.

| Run | Result |
|---|---|
| `apps/hello` alone | 28,948 ns per sync round trip, 33 ns batched, 1,001,033 exits (no timer: one cell), 28,985 ms wall |
| `apps/hello` beside `apps/wait` | hello 29,057 ns and 31 ns, 1,002,392 exits (1,359 ticks); wait 2 exits before and after, then the deadlock report |
| two `apps/hello` | 57,358 and 57,591 ns per sync round trip, 42 and 29 ns batched, 1,002,401 and 1,002,412 exits; both exit 0; 57.8 s wall for the run |
| `apps/wait` alone | 2 exits, deadlock reported, 0.17 s wall for the run |
| `apps/memory` beside `apps/fault` | memory exits 0 after 17 exits; fault's record ends the run |

Two cells each get half the thread: the synchronous number doubles and the
wall time of the run is one hello, not two, because the batched phase and
the exits are the same work serialized. A cell that only waits costs two
exits in total (its greeting and the `WAIT` itself) and is never run again:
docs/m1.md section 3, "WAIT cost", and acceptance 6.

## 2026-11-06, M1 step 6, Channels

Same machine and image as the step 5 section. Nothing on the doorbell path
changed; `sv`'s dispatch gained three ops and the drain a delivery path.

| Run | Result |
|---|---|
| `apps/hello` alone | 28,963 ns per sync round trip, 31 ns batched, 1,001,033 exits: unchanged |
| `apps/channel` alone | the whole suite in 59 exits and 4 ms |
| `apps/channel` beside `apps/wait` | channel 61 exits; wait woke on the knock and exited 0 after 4 exits (greeting, WAIT, the wake-up line, EXIT) |
| `apps/readonly` | a level-3 permission fault at the second window, the run ends |

## 2026-11-06, M1 step 7, ping and pong, and the ISA baseline

Same machine and image as the step 6 section. Cells are now compiled for
the baseline (`-march=armv8.2-a+fp16+dotprod+rcpc+crypto -ffp-contract=off`)
and `sv` writes the ID registers before a vCPU runs (cell/sys.h, the
`SYS_ID_*` masks and values).

Message round trip (docs/m1.md section 3): ping sends one byte, pong's
`WAIT` completes, pong sends one byte back, ping's `WAIT` completes. Each
side is two doorbells per round trip, and the scheduler switches cells
twice; 1,000 round trips, timed by ping with `CNTVCT_EL0`.

| Run | ns per round trip | ping exits | pong exits |
|---|---|---|---|
| 1 | 116,021 | 2,016 | 2,009 |
| 2 | 115,887 | 2,020 | 2,009 |
| 3 | 115,765 | 2,016 | 2,012 |

About four nested exits per round trip at about 29 µs each: the message
path adds nothing measurable to the exit cost. pong's count is two per
round trip plus its setup, so it was never run while it waited
(acceptance 6).

The ID registers a cell sees (apps/idregs, acceptance 7), the host's
values on the left:

| Register | Host (VZ guest on the M5 Max) | Cell |
|---|---|---|
| `ID_AA64PFR0_EL1` | `0x1101000010110111` | `0x1100000010110111` (DIT off) |
| `ID_AA64PFR1_EL1` | `0x0000000000000001` | `0x0000000000000000` (BTI off) |
| `ID_AA64ISAR0_EL1` | `0x0221100110212120` | `0x0000100010211120` |
| `ID_AA64ISAR1_EL1` | `0x0010221100211002` | `0x0000000000100001` |
| `ID_AA64ISAR2_EL1` | `0x0000000000000010` | `0x0000000000000000` |
| `ID_AA64MMFR0_EL1` | `0x000010000f100022` | unchanged |
| `ID_AA64MMFR1_EL1` | `0x0000100011312020` | `0x0000000011212020` (PAN 2, AFP off) |
| `ID_AA64MMFR2_EL1` | `0x1001001100001011` | `0x0000001000001011` (LSE2, TTL, E0PD off) |

`apps/hello` with the baseline and the new compile flags: 28,905 ns per
synchronous round trip, 31 ns batched, 1,001,033 exits: unchanged.

## 2026-11-06, after M1, events on the completion queue

The ring gained its completion queue (docs/m1.md 2.3): `sv` writes each
event into one page of the cell's CQ at send time and the cell reads it in
place. Same machine and image as the step 7 section.

| Run | Result |
|---|---|
| ping and pong, 3 runs | 117,992, 119,232 and 119,518 ns per round trip (116 before) |
| `apps/channel` alone | 57 exits, 5 ms (59 before: fewer doorbells, since three events come from one `WAIT`) |
| `apps/hello` alone | 29,144 ns per sync round trip, 32 ns batched: unchanged |

The round trip grew by two to three microseconds: the payload is copied
once more, from `sv`'s queue into the receiver's CQ page, on each leg.
`apps/channel` beside `apps/wait` showed a cell booting with an event
already on its CQ, sent before its first instruction.

## 2026-11-06, M2 step 1, the store device and the entropy device

The Garden image gained the block layer, virtio-blk, devtmpfs and the
virtio entropy driver (linux/garden.config); `vzrun` attaches
`_build/store.img` as a virtio-blk disk and always attaches a virtio
entropy device; `sv` mounts devtmpfs on `/dev`, opens `/dev/vda` and
prints its size (docs/m2.md 8, step 1). Same machine as the M1 sections:
Mac M5 Max, macOS 27.2, the Garden image nested under
Virtualization.framework, 4 vCPUs, now 2 GiB.

| Run | Result |
|---|---|
| `apps/hello` alone, 3 runs | 28,946, 28,744 and 28,805 ns per sync round trip, 31 ns batched, 1,001,033 exits: unchanged |
| `apps/channel` beside `apps/wait` | 59 exits, 5 ms: unchanged |
| the kernel `Image` | 4,114,440 bytes (3,913,736 before) |
| `_build/store.img` | 17,181,966,336 bytes apparent, 0 KiB on disk (sparse) |
| boot to `Run /init`: console only, no share, no disk, no entropy | 17.3 ms, the M1 number |
| each virtio device attached: share, disk or entropy | about 8.5 ms more, each |
| boot as `run.sh` runs it: share, disk and entropy | 42.5 ms |
| the kernel's `crng init done` with the entropy device | at 34 ms, before init |
| the same without the entropy device | 21 s into `apps/hello`'s run |

The kernel options cost nothing measurable: the base boot is M1's. Each
virtio-pci device the framework attaches costs about 8.5 ms of probing
before init runs, measured twice each over seven combinations of share,
disk and entropy, the last with a runner variant built in the scratchpad
without the entropy device (not committed). Two M1-era logs show a boot
with the share at 17.7 ms, so the cost is not always paid; today it was,
every time, within 0.2 ms. The entropy device stays: without it the
kernel's generator seeds itself from interrupt timing 21 s into a run, so
`getrandom` for a space id would block that long. The way to remove the
device, if 8.5 ms of boot ever matters, is a per-store secret in the
superblock and a counter (docs/m2.md 8).

## 2026-11-06, M2 step 2, the store's superblocks and table

`sv` formats an all-zero store image at the first boot and opens it at the
next: two superblock copies, a 528 KiB table slot, SHA-256 on the Arm
instructions (docs/store.md, docs/m2.md 8 step 2). Same machine and image
as step 1. Wall times are `vzrun` start to exit 0 for a boot with no cell
image, so they include the kernel's boot and the power-off.

| Run | Result |
|---|---|
| boot, no disk attached (`sv` refuses the missing store) | 0.15 s wall |
| boot that opens the store: two superblocks, 528 KiB table, two hashes | 0.17 s wall |
| boot that formats it: 528 KiB table, three `fsync`s with full synchronization | 0.19 s wall |
| `_build/store.img` after a format | 784 KiB on disk |
| `apps/hello` alone, store open | 30,140 ns per sync round trip, 33 ns batched, 1,001,033 exits: unchanged |
| superblock A corrupted by hand | reported, B used, generation 1 |
| both corrupted | refused, not formatted |
| table slot 0 corrupted | both superblocks' tables fail, refused |

Opening costs about 10 ms beyond the disk's probe and formatting about 20
ms more, with `fsync` through to the drive. Nothing on the ring path
changed.

## 2026-11-06, M2 step 3, the dirty log on RAM

A cell's RAM memslot is mapped with `KVM_MEM_LOG_DIRTY_PAGES`, and the
exit line reports the pages the cell itself wrote, from `KVM_GET_DIRTY_LOG`
(docs/m2.md 8, step 3; sv/vm.h). Same machine and image as step 2. On
arm64 a logged page that is not yet mapped at stage 2 is mapped writable
and marked at its first write in one fault, so logging a fresh slot costs
nothing beyond the first touch every slot pays; the write-protect faults
come after a `KVM_GET_DIRTY_LOG`, which clears the log, and are measured
when `COMMIT` is the one clearing it.

| Run | Result |
|---|---|
| `apps/hello` alone, 3 runs | 33,145, 30,983 and 31,173 ns per sync round trip, 33 ns batched, 1,001,033 exits: within M1's 29 to 34 µs |
| `apps/hello`'s RAM dirty at exit | 52 pages: the ring, the stack, the runtime's tables and data |
| `apps/memory`, `apps/channel`, `apps/wait` | 37 pages each; `apps/memory`'s 1 MiB object is not RAM |
| `apps/ping` with `apps/pong` | 123,157 ns per round trip (118 to 120 in the CQ section); 52 pages each |

The one `KVM_GET_DIRTY_LOG` per cell, at exit, is not on any measured
path. The image load and the boot info are sv's writes through the host
mapping and are not in the count.

## 2026-11-06, M2 step 4, the space ops

`SPACE_CREATE`, `SPACE_OPEN`, `SPACE_MAP`, `SPACE_GROW` and `COMMIT` in
`sv` (sv/space.c, the store's spaces and transactions in sv/store.c), the
block pool, every cell's windows, `CAP_DROP` unmapping, the heap keyed by
the image and `fork=` (docs/m2.md 8, step 4). Same machine and image.
Nothing writes a block yet, since the runtime maps nothing before step 5;
`apps/space` drives the ops through the raw ring.

| Run | Result |
|---|---|
| `apps/space` on three boots | ok each time; the store line goes from 0 spaces at generation 1 to 2 at 2 and 3 at 3: the heap and one space per boot come back |
| `apps/space` with `fork=0` | the heap forked under a new id, printed; ok |
| `apps/space`'s run | 35 exits, 18 to 33 ms wall, 37 RAM pages dirty |
| `apps/hello` alone | 30,866 ns per sync round trip, 33 ns batched: unchanged |
| `apps/ping` with `apps/pong` | 126,349 ns per round trip (123 in step 3) |
| `apps/memory`, `apps/channel` with `apps/wait`, `apps/readonly` | unchanged |

The one number that moved is `sv`'s size, 28,840 to 41,024 bytes. The
first version of the flush kept the superblock's generation unless a
transaction had bumped it, and a boot after a run that only created
spaces found two superblocks at generation 1 and took A, the old table:
a flush of table changes now takes a generation of its own
(docs/store.md, "Writing").

## 2026-11-06, M2 step 5, the heap in the high half

`TTBR1_EL1` is on in every cell, the runtime maps the heap at
`SYS_HEAP_VA` before `cell_main` and installs other spaces at slots one
TiB above it (docs/m2.md 4, 8 step 5; cell/mmu.S, cell/heap.c,
cell/mmu_space.c). Same machine and image as step 4. Every cell now pays
one `SPACE_MAP` at init, two when its heap has more than one block, and
the first map of a block in a run reads 2 MiB from the store and hashes
it.

| Run | Result |
|---|---|
| `apps/hello` alone, 3 runs | 29,124, 29,596 and 29,546 ns per sync round trip, 31 to 32 ns batched: within M1's 29 to 34 µs |
| `apps/hello`'s exits and RAM pages | 1,001,034 exits (one more: the heap's map at init); 61 pages dirty (nine more: the five level-2 tables and the slot table, zeroed with `.bss`) |
| `apps/counter` on two boots | `counter: 1`, then `counter: 2`, each boot one transaction of one block, 15 to 28 ms wall |
| `apps/counter` twice in one boot | consecutive values on the shared heap; with `fork=1` the same value from both; the next boot one ahead of cell 0 |
| `apps/uncommitted` on two boots | committed 1 then 2; the increment made after the commit is gone on the next boot |
| `apps/space`'s first boot | a record across three heap blocks: one transaction of 3 blocks, then one of 2 for the slot-mapped space; 50 exits, 80 ms wall |
| `apps/space`'s later boots | the three blocks mapped at init with the record intact; 46 exits, 49 to 60 ms wall |
| `apps/ping` with `apps/pong` | 117,650 ns per round trip (126 in step 4) |
| `apps/memory`, `apps/channel` with `apps/wait`, `apps/readonly`, `apps/fault`, `apps/idregs` | unchanged |

The images grew by the three constant high-half tables, 12 KiB, and
the runtime's two new files; `sv` is unchanged, 41,024 bytes. Nothing on
the ring path changed; the TCR and TTBR1 writes are in the MMU enable
sequence, before the first doorbell.

## 2026-11-06, M2 step 6, the flush timing and the committed event

A transaction without `SYNC` is written inside the doorbell and flushed
at the next tick, or at once when no cell can run; the cell then gets
`SYS_EVENT_COMMITTED` (docs/m2.md 3, 8 step 6; sv/main.c, sv/cell.c).
Alone, a cell has no timeslice tick, so such a transaction arms one
tick. Same machine and image as step 5. The times inside a cell are
`CNTVCT_EL0` differences printed by `apps/space`; the store's table is
528 KiB and every flush writes it and a superblock with two `fsync`s
through to the drive.

| Run | Result |
|---|---|
| `COMMIT` with `SYNC`, nothing dirty, the table changed: a flush alone | 10.5, 12.2 and 10.5 ms (8.1 to 13.0 over five boots) |
| `COMMIT` of 2 blocks without `SYNC` | 3.0 ms to write and hash 4 MiB, the doorbell then returns |
| its event, the cell waiting at once | 9.2 to 10.5 ms after the commit: the flush, run as soon as nothing could run |
| its event, the cell busy, alone | 20.7 to 22.7 ms after the commit: the one tick 10 ms away, then the flush |
| its event, the cell busy, beside `apps/wait` | 0 µs: the periodic tick landed inside the commit's writes and the flush came before the cell resumed |
| `apps/counter`, its newest revision's extent corrupted | the next boot reports the extent once, maps the block at the parent and prints the previous value again; the boot after goes on |
| `apps/counter`, the newer superblock corrupted | the next boot reports the copy, runs from the older generation and reproduces the lost transaction to the extent |
| `apps/hello` alone | 28,685 ns per sync round trip, 31 ns batched, 1,001,034 exits: unchanged by the tick flag `cell_run` now reads before each `KVM_RUN` |
| `apps/ping` with `apps/pong` | 118,115 ns per round trip |
| the rest | unchanged |

`sv` grew from 41,024 to 42,168 bytes. The flush is the cost to watch:
10 ms during which no cell runs, most of it the two `fsync`s, so a
transaction without `SYNC` costs a cell nothing at the call and
everyone a stall within the timeslice. A writer thread is the way to
take that off the cells' path (docs/m2.md 3).

## 2026-11-06, M2 step 7, apps/board and the M2 numbers

`apps/board` posts a message with a 64 MiB photo per boot and commits
both without `SYNC`; `apps/bench` measures docs/m2.md 7's list
(acceptance 9), each number as the cell sees it with `CNTVCT_EL0`. Same
machine and image as step 6: nested virtualization under
Virtualization.framework, a 4 KiB host page, the store on a sparse
image on APFS with full synchronization. One run of `apps/bench`.

| Measurement | Result |
|---|---|
| a flush alone, the table changed | 11.0 ms (10.5 to 12.3 across the runs of `apps/space` and `apps/bench`) |
| `COMMIT` of 1 block without `SYNC` | 1.5 ms at the doorbell; its event 9.1 ms later |
| `COMMIT` of 1 block with `SYNC` | 10.9 ms |
| `COMMIT` of 32 blocks without `SYNC` | 44.8 ms at the doorbell (64 MiB hashed and written); its event 15.7 ms later |
| `COMMIT` of 32 blocks with `SYNC` | 61.2 ms |
| `COMMIT` of 256 blocks with `SYNC` | 395 ms: 512 MiB hashed, written and on the drive |
| `SPACE_MAP` of 32 blocks without revisions | 42.3 ms: 32 memslots and 64 MiB zeroed in the pool |
| `SPACE_MAP` of 32 blocks with revisions, read and hashed | 32.9 ms, 2.0 GB/s |
| `SPACE_MAP` of 256 blocks with revisions, read and hashed | 423 ms, 1.3 GB/s |
| filling 64 MiB through a Memory object | 459 ms |
| filling 64 MiB through a space, the dirty log on | 438 ms: the log costs nothing visible |
| filling 512 MiB through a space | 3.63 s |
| the boot to `sv`'s first line, no cell, with the store | 0.193 to 0.195 s wall from `vzrun` start to power-off |
| the same without the store, `sv` refusing at the open | 0.164 to 0.171 s |
| `apps/board`, one boot | 660 to 700 ms wall: the photo filled, 33 blocks committed, the flush, every photo opened |
| `apps/hello` alone | 30,656 ns per sync round trip, 32 ns batched, 1,001,034 exits: unchanged |
| `apps/ping` with `apps/pong` | 120,670 ns per round trip |
| the rest | unchanged |

The fills are the number to understand: 64 MiB is 16,384 pages and each
first touch of a page is a stage-2 fault that the nested host resolves
in about 27 µs, so the fill is 440 ms whatever the log says, and 512
MiB is 3.6 s. Writing the same 64 MiB again, into pages already mapped,
is the memory speed. Two things would change it: a kernel with
transparent huge pages, so that a block is one stage-2 fault instead of
512 (the pool is 2 MiB aligned for that), and a host that is not nested.
The store's own path is as expected: SHA-256 at about 2 GB/s on the
instructions, the drive behind it, and 10 ms of `fsync` per flush. The
store costs the boot about 27 ms: the device's probe and the open.
`_build/store.img` is 956 MB on disk after this step's runs.

## 2026-11-06, M2 step 8, the snapshot

`snapshot=<cell>` commits that cell's 32 RAM blocks as one transaction
when it exits and verifies the previous run's at boot (docs/m2.md 5,
8 step 8; sv/space.c). Same machine and image as step 7; the snapshot
is timed by `sv` with `CLOCK_MONOTONIC`, outside any cell.

| Run | Result |
|---|---|
| `apps/hello` with `snapshot=0`, first boot | none to verify; at exit 32 blocks written and flushed: `commit N: 32 blocks` |
| the next boot with the flag | 32 of 32 blocks verify (64 MiB read and hashed before the cell runs), then 32 more at exit |
| the snapshot at exit | 72 and 80 ms on `apps/counter`: 64 MiB hashed and written, the table and a superblock flushed |
| `apps/hello`'s own numbers with the flag | 28,978 and 28,881 ns per sync round trip, 31 ns batched, 1,001,034 exits: unchanged |
| `snapshot=1` beside `apps/channel` | cell 1's RAM taken at its exit, cell 0's not |
| `apps/counter`, `apps/space`, `apps/channel` with `apps/wait`, `apps/board` | unchanged |

Every snapshot writes all 32 blocks, 64 MiB, most of them zero: the
log is per page and already cleared by the exit line, and the first
snapshot has to write everything. Writing only the dirtied blocks, from
the same log a `COMMIT` reads, is the refinement when a snapshot is
taken more than once per run. `sv` is 43,992 bytes.

## 2026-11-06, M2 step 8, an experiment: huge pages for the stage-2 map

Step 7 found the fills bound by stage-2 faults, one per 4 KiB page at
about 27 µs each under the nested host, the cost of one nested exit,
which the doorbell round trip also shows. The experiment: transparent
huge pages in the Garden kernel (`CONFIG_TRANSPARENT_HUGEPAGE`,
`CONFIG_TRANSPARENT_HUGEPAGE_ALWAYS`), `sv`'s host allocations aligned to
2 MiB (`vm_alloc_host`), and `apps/bench` on the same machine and store.

| Measurement | before | kernel option alone | with `thp_anon=2M:always` |
|---|---|---|---|
| filling 64 MiB through a Memory object | 438 to 459 ms | 438 to 454 ms | 38 ms |
| filling 64 MiB through a space, the dirty log on | 419 to 438 ms | 425 ms | 414 ms |
| filling 512 MiB through a space | 3.3 to 3.6 s | 3.5 s | 3.3 s |
| `SPACE_MAP` of 32 blocks without revisions (`sv` zeroes 64 MiB) | 42 ms | 30 to 42 ms | 20 to 22 ms |
| `COMMIT`, the flush, `SPACE_MAP` with revisions | unchanged | unchanged | unchanged |
| the boot with the store, no cell | 0.193 to 0.195 s | 0.185 to 0.192 s | |
| `apps/hello` | 28.7 to 30.7 µs | 30.3 µs | 29.8 µs |

Two things had to be true for the option to do anything. KVM maps a
2 MiB stage-2 block only where the host address and the IPA agree modulo
2 MiB, and the Memory pool was aligned to 64 KiB; every host allocation
is aligned to a block now. And a kernel without sysfs never hands out
anonymous huge pages, whatever the global default: the per-size policy
the 2 MiB size inherits is set in the sysfs initialisation, so the
policy comes from the command line, `thp_anon=2M:always`, which `run.sh`
passes. With both, an unlogged mapping is filled at memory speed: 64 MiB
in 38 ms, 32 nested faults instead of 16,384.

A logged mapping gains nothing: KVM maps a memslot with the dirty log
on in 4 KiB pages, since the log has one bit per page. That is every
space window a cell can write, and every cell's RAM. The way to the same
win for spaces is to track dirt per block instead of per page: map a
writable window read-only, take the cell's first write to a block as one
exit that marks the block dirty and remaps the window writable without
the log, and put it back to read-only after the commit. One exit per
block per commit instead of 512, at the cost of the per-page log that a
later page-granular revision format would want. That is a design change
to docs/m2.md 3 and docs/project.md 5 and is not made here.

## 2026-11-07, M2 step 9, dirt per block by write protection

The dirty log is gone: every space window is a read-only memslot until
the cell's first store to it, which leaves the cell as `KVM_EXIT_MMIO`
or `KVM_EXIT_ARM_NISV`, marks the block dirty and makes the memslot
writable with no log, and a commit makes every open window read-only
again (docs/m2.md 3, 8 step 9; sv/space.c). A cell's RAM is unlogged
too. The host then backs every mapping with 2 MiB stage-2 entries,
which the step 8 experiment showed a logged memslot never gets. Same
machine and image as step 8, with `thp_anon=2M:always`; three runs of
`apps/bench`, two of the rest.

| Measurement | step 8 | now |
|---|---|---|
| filling 64 MiB through a space, its windows closed | 414 to 438 ms | 23.9 to 28.5 ms: 32 exits, then memory speed |
| filling 512 MiB through a space | 3.3 to 3.6 s | 216 to 224 ms |
| filling 64 MiB through a Memory object | 38 ms | 39.7 to 40.3 ms |
| the first store to each of 32 blocks after a commit | | 6.1 to 10.4 ms: 190 to 320 µs per block |
| `COMMIT` of 32 blocks without `SYNC` | 44.8 ms; its event 15.7 ms later | 45.6 to 51.2 ms, the 32 windows closed in it; its event 18 to 43 ms later |
| `COMMIT` of 32 blocks with `SYNC` | 61.2 ms | 84.7 to 87.4 ms |
| `COMMIT` of 1 block without `SYNC` | 1.5 ms; its event 9.1 ms later | 1.5 to 1.6 ms; its event 9.8 to 11.4 ms later |
| `COMMIT` of 1 block with `SYNC` | 10.9 ms | 11.4 to 11.6 ms |
| `COMMIT` of 256 blocks with `SYNC` | 395 ms | 445 to 460 ms |
| `SPACE_MAP` of 32 blocks without revisions | 20 to 22 ms | 20.8 to 33.6 ms |
| `SPACE_MAP` of 32 blocks, read and hashed | 32.9 ms | 39.2 to 52.3 ms |
| `SPACE_MAP` of 256 blocks, read and hashed | 423 ms | 331 to 401 ms |
| a flush alone, the table changed | 10.5 to 12.2 ms | 9.3 to 10.4 ms |
| `apps/board`, one boot | 660 to 700 ms | 164 and 192 ms wall |
| the snapshot at exit, `apps/counter` | 72 and 80 ms | 57 and 75 ms; 32 of 32 blocks verify at the next boot |
| `apps/hello` alone | 28.7 to 30.7 µs, 1,001,034 exits | 29,386 and 30,460 ns per sync round trip, 31 and 32 ns batched, 1,001,035 exits |
| `apps/ping` with `apps/pong` | 118 to 121 µs | 116,177 and 127,520 ns per round trip |
| `apps/counter`, `apps/uncommitted`, `apps/space`, `apps/readonly`, `apps/memory`, `apps/channel` with `apps/wait`, `fork=1` | | unchanged |

The fills are what the step was for: 64 MiB through a space in 25 ms
where it took 430, 512 MiB in 220 ms where it took 3.4 s. The space
fill is now faster than the Memory object's because the pool's pages
were touched by `sv` at the map and the object's are first touched by
the fill. What the protection costs is the first store to each block
after a commit, 190 to 320 µs per block under the nested host: the exit
(27 µs), the memslot deleted and made again writable (two ioctls whose
stage-2 and TLB work traps to the outer hypervisor) and the stage-2
fault that maps the block (27 µs). 32 blocks cost 6 to 10 ms against
the 45 ms their commit takes, and the close at the commit, the same two
ioctls per window, is inside the commit's 1 to 6 ms over step 7. The
`SYNC` commits of 32 and 256 blocks are 25 to 60 ms slower than in
step 7; the drive is the likely reason, not the cell: the fill between
two commits took 430 ms and takes 25 now, so the `fsync` finds the
previous transaction's 64 MiB still in the host's cache and waits for
both. That is not verified. `apps/hello` has one exit more: the
runtime writes the header to hello's heap, which no `COMMIT` has ever
kept, at every boot, and that store is now an exit. `apps/readonly`
still faults at stage 1, inside the cell. `sv` is 43,584 bytes.

## 2026-11-07, lang A4, apps/hello in the app language

`apps/hello.g` is `apps/hello.c`'s twin: the same program, compiled by
`lang build` to C and then by clang with the cell flags, on the ring
code of the C runtime (docs/lang_plan.md A4; lang/emit.c), built beside
it to `_build/apps/hello.g.bin`. Same machine and image as M2 step 9: Apple M5 Max, macOS
27.2, the Garden image under Virtualization.framework with nested
virtualization, our kernel with 4 KiB pages and `thp_anon=2M:always` as
`run.sh` passes it, each image alone in its boot, three boots each, both
series at this commit, after the huge-page change.

| Run | `apps/hello.c`, `hello.bin`, 45,233 bytes | `apps/hello.g`, `hello.g.bin`, 45,520 bytes |
|---|---|---|
| sync, ns per round trip | 29,152, 28,983 and 30,241 | 29,365, 31,209 and 30,885 |
| batched, ns per op | 31, 31 and 34 | 31, 35 and 33 |
| exits | 1,001,035 | 1,001,035 |
| `apps/panic` | | the message, then a BRK fault record with ELR in `main`, exit 1 |

Within noise: both spreads sit inside M1's 29 to 34 µs and the exit
counts are equal, since the emitted loops are the C ones, `hcall` per
synchronous NOP with its result compared and `hcall_push` per pushed NOP
with one `hcall_flush` after the inner loop. The image is 287 bytes
larger: the prelude's integer printer and the overflow and bounds
checks. The rest of the apps are unchanged.

## 2026-11-07, M3 step 1, cells on host threads

Every cell runs on a host thread of its own, `sv` holds one lock around
every drain, a cell in `WAIT` sleeps on a futex, the completion queue is
written under a running cell with release and acquire, the timeslice
tick is gone and a commit closes its windows before it hashes
(docs/m3.md 1 to 4). Same machine and image as M2 step 9, the Garden
kernel now with `CONFIG_FUTEX`; `vzrun` gives the VM four CPUs. The
store image was deleted before the bench runs: its block table held
3,902 of its 4,096 entries after the M2 runs, and `apps/bench`'s
256-block commit was refused with `SYS_E_FULL`, which is the limit at
work, not a fault.

| Run | Result |
|---|---|
| `apps/hello` alone | 31,980 and 30,783 ns per sync round trip, 33 ns batched, 1,001,035 exits |
| two `apps/hello` at once | 34,530 and 35,313 ns, then 36,504 and 36,684 ns per sync round trip; 31 to 42 ns batched; the runs 35.6 and 36.9 s wall, against 32.3 and 31.0 s for one |
| `apps/ping` with `apps/pong` | 109,052 and 100,696 ns per round trip |
| `apps/channel` with `apps/wait`; `apps/wait` alone | unchanged; the deadlock reported by the exiting cell's thread |
| `apps/space`'s flush after a `COMMIT` without `SYNC` | 9.9 and 11.7 ms at the wait; 25.6 ms at the tick with the cell busy (8.7 once, from a tick an earlier flush had left armed) |
| `apps/bench`, two runs on a fresh store | fill 64 MiB through a space 27.5 and 27.9 ms; the first store to 32 blocks 8.9 and 10.3 ms; `COMMIT` of 32 blocks 50.0 and 50.2 ms without `SYNC`, 69.0 and 71.8 with; of 1 block 1.6 and 1.7 ms, 10.5 with `SYNC`; fill 512 MiB 224 and 237 ms; `COMMIT` of 256 blocks with `SYNC` 424 and 426 ms; `SPACE_MAP` read and hashed 42.6 and 64.2 ms for 32 blocks, 429 and 431 for 256 |
| `apps/counter` twice, with `fork=1`, `apps/board`, the snapshot, the rest | unchanged |

Two cells run in parallel: the pair takes 10 to 19% longer than one
hello, not the 100% of running them one after the other. But each is
slower beside the other, 35 to 37 µs per round trip against 31 to 32,
and so is the batched loop, which never leaves the cell: 42 ns against
33 in one of the two. The lock is held for about a microsecond per
doorbell and the two cells ring 30 µs apart, so contention cannot be
it; the likely cause is the host's placement of two busy vCPU threads
across the Mac's performance and efficiency cores, which the guest does
not control. `apps/hello` alone is within its range. The message round
trip is 10 to 20 µs faster than before: the receiver's thread is woken
by a futex instead of waiting for the scheduler's next turn. `sv` is
46,888 bytes, 3.3 KB more than M2's, for the lock, the threads and the
line buffer.

## 2026-11-07, M3 step 3, the commit under a concurrent writer

`apps/race` commits a space of 32 blocks with `SYNC` twenty times, 25 ms
apart, while `apps/writer` on another core fills it round after round;
the next boot of `apps/race` alone maps every block, which verifies
every revision's hash (docs/m3.md 4, 6; acceptance 5). Every entry of
`sv/space.c`, every change in `sv/cap.c` and every transaction in
`sv/store.c` now asserts the lock. Same machine and image as step 1;
two races, each with its verifying boot.

| Run | Result |
|---|---|
| a commit of 29 to 32 blocks with `SYNC`, the writer running | 47 to 77 ms in one race, 67 to 127 in the other; `apps/bench`'s same commit alone is 69 to 72 ms |
| the writer, 100 rounds of 64 MiB beside the 20 commits | 1.82 and 2.62 s, 54 and 38 rounds per second; 583 and 617 exits, about 30 window opens per commit |
| the writer once its windows are open, from the first form of the test | 64 MiB in under 4 ms: 274 rounds per second with the commits mostly blocking it |
| the verifying boot | 32 blocks verify; 32 and 31 hold one round throughout, 0 were never written |
| `apps/hello`, the M2 apps | unchanged, with the assertions in |

The first form of the test had the commits back to back, and every
commit found one dirty block: a commit holds the lock through its hash,
its writes and its `fsync`, 11 ms for a block, and the writer's first
store to the window the previous commit closed waits for the lock, so
between two commits the writer got the time to open one window. That is
the convoy docs/m3.md decision 4's refinement is for: hashing and
writing outside the lock, which the closed windows make safe. With the
gap the commits find the writer's blocks, and the writer runs at a
third to a fifth of its speed alone, since a commit of 30 blocks still
blocks it for 50 to 120 ms. The two rounds a block can hold are the
writer's, not a torn revision: the hash is of what was there at the
close. `sv` is 47,704 bytes, 816 more for the assertions.

## 2026-11-07, lang B1, data stacks in the cell runtime

The cell runtime maps the pages of a program's data stacks itself, on
the first touch, from a pool of its free RAM: a translation fault inside
a declared stack's GiB is handled in `cell/vectors.S` and `cell/stack.c`
and the instruction retries, and every other exception still ends the
cell (docs/stacks.md; docs/lang_plan.md B1). The vectors and the stage-1
tables changed under every app, so every app ran again. Same machine and
image as M3: Apple M5 Max, macOS 27.2, the Garden image under
Virtualization.framework with nested virtualization, our kernel with
4 KiB pages and `thp_anon=2M:always` from `run.sh`; `CNTFRQ_EL0` is
24 MHz, so one tick is 41.7 ns and a per-page number is an average.
`apps/stack` takes the stack numbers, three boots; `apps/hello` three
boots before, at main's tip, and three after, same image.

| Measurement | Result |
|---|---|
| one page-in, the fault alone: 4,096 pages of stack 1 touched one byte each, on RAM the cell had touched (the same pages after a trim) | 10,517, 10,782 and 10,631 ticks: 106, 109 and 108 ns per page; the slowest page 375, 5,833 and 458 ns |
| the same, on RAM the cell had never touched: the host's first touch too | 239,379, 238,680 and 232,099 ticks: 2,435, 2,427 and 2,361 ns per page; the slowest 749, 752 and 746 µs; 9, 11 and 9 pages over 10 µs; 1,993, 2,061 and 1,847 pages between 1 and 10 µs |
| growing by 1 MiB on one stack, 256 page-ins, warm RAM | 552, 555 and 528 ticks: 23.0, 23.1 and 22.0 µs; the same 256 pages touched once mapped, 1.8 and 1.9 µs |
| trim of 4,096 pages and 8 level-3 tables, with a TLBI per page | 12,593, 12,162 and 12,069 ticks: 525, 507 and 503 µs, 124 ns per page |
| the timer: two `cell_ticks` back to back; a mapped page touched between two | 0 to 1 tick; 1 to 2 ticks |
| the pool with `apps/stack`'s image (50,364 bytes) | 15,949 pages, 62.3 MiB; a scratch cell that fills stack 0 until the pool is empty got 15,918 pages and 31 tables, then `cell: stack 0: the pool is empty at byte 65200128` and the fault record, FAR at that byte |
| `apps/stack`'s checks | 1 MiB on stack 0 and a page on stack 1 written and read back, 259 pages taken; trim to a page gave 255 back and kept the page's words; regrowth took 255 and read back; 76 exits, 16 ms wall |
| `apps/guard` | `fault: data abort, current EL`, `esr=0x96000045` (a write, translation fault at level 1), `far=0x140000000`, ELR at the store; the run ends |
| `apps/hello` before: 45,233 bytes | 30,790, 29,243 and 30,004 ns per sync round trip; 32, 32 and 37 ns batched; 1,001,035 exits |
| `apps/hello` after: 49,337 bytes | 29,029, 29,987 and 29,430 ns per sync round trip; 31, 31 and 31 ns batched; 1,001,035 exits |
| `apps/hello.g` after | 28,975 ns per sync round trip, 31 ns batched, 1,001,035 exits |
| `apps/ping` with `apps/pong` | 102,516 ns per round trip |
| `apps/fault`, `apps/memory`, `apps/wait`, `apps/channel` with `apps/wait`, `apps/readonly`, `apps/idregs`, `apps/space`, `apps/counter` (twice, two in one boot, `fork=1`), `apps/uncommitted` (twice), `apps/board`, `apps/race` with `apps/writer` and alone, `apps/panic.g` | unchanged: the same lines, records and exit counts as M3 |

A page-in inside the cell is about 108 ns, 2.6 ticks: the exception,
the classification, twenty registers saved and restored, the C that
takes a page off the pool and writes the descriptor, the `dsb` and the
`eret`. Growing by 1 MiB on warm RAM is 23 µs, against 2 µs to touch
the same 256 pages once mapped. On RAM the cell has never touched the
page-in is 4% of the cost: 2.4 µs per page on average, of which the
cell's handler is 0.1. The rest is the host's, and it has two parts.
Nine of 4,096 pages, one per 2 MiB block plus a straggler, take about
750 µs each: the stage-2 fault KVM resolves by backing the block with a
huge page it zeroes, under a nested host, where the outer hypervisor
takes its own faults on the zeroing. And about every second page takes
1 to 10 µs, 1.7 µs on average: the outer hypervisor's own lazy backing
of the VM's memory, at a granule the cell cannot see. One nested fault
at KVM's level covers 2 MiB, as M2 step 9 found; the outer host's does
not. `sv` pre-populating the RAM memslot would move these costs to the
cell's creation, about 40 ms for 64 MiB most cells never touch, and
remove none of them, so `sv` is unchanged. `SYS_DATA_STACK_PAGES_PER_FAULT`
stays 1: the page-in is a twentieth of what a fresh page costs anyway,
a value of a hundred bytes takes one page and not four, and the number
to revisit is A5's, where the fill of a `vec byte` is in the
measurement with the faults. The trim is 124 ns per page, mostly the
TLBI by VA each page gets. hello is within noise, with the same exit
count: the fast path adds two system-register writes and three compares
before the record path, which hello never takes, and the image is 4 KiB
larger, the page-in's code and the alignment of the tables after it.

## 2026-11-07, lang A5, growable values

The compiler emits the growable and sized values on the data stacks B1
built: a `vec` or `arr` is its length then its elements at the base of
its own stack, reached through a pointer, `push` writes past the length
and adds one with no check, and the tops are kept nowhere, since one
value per stack makes a stack's top the end of its value (docs/lang.md
3, "What the emitter settled"; docs/lang_plan.md A5). Same machine and
image as B1: Apple M5 Max, macOS 27.2, the Garden image under
Virtualization.framework with nested virtualization, our kernel with
4 KiB pages and `thp_anon=2M:always` from `run.sh`; `CNTFRQ_EL0` is
24 MHz, so one tick is 41.7 ns and a per-element number is an average.
`apps/grow.g` takes the numbers, three boots, each image alone in its
boot. Nothing under `cell/` or `sv/` changed, so every C app is the same
image as at B1; `apps/hello.g` ran once since its emitted C changed in
shape (a string literal is now an `arr` header, and `g_write` tests its
address once).

| Measurement | Result, three boots |
|---|---|
| 1,048,576 pushes of a byte on a `vec byte`, on RAM the cell had never touched: 256 page-ins and the host's first touch too | 36,063, 35,628 and 36,339 ticks: 1,503, 1,485 and 1,514 µs; 1.43, 1.41 and 1.44 ns per push |
| the same after `trim`, on the same pages: the 256 page-ins alone | 29,218, 29,068 and 29,116 ticks: 1,217, 1,211 and 1,213 µs; 1.16, 1.15 and 1.15 ns per push |
| the same with the pages mapped (the `var` assigned an empty `vec`, which keeps the pages): the cost of `push` itself | 30,428, 28,678 and 28,980 ticks: 1,268, 1,195 and 1,208 µs; 1.20, 1.13 and 1.15 ns per push |
| 1,048,576 reads by index, a bounds check each | 12,520, 9,241 and 9,268 ticks: 522, 385 and 386 µs; 0.49, 0.36 and 0.36 ns per element |
| 1,048,576 reads by `for` over the `vec`, no check | 8,753, 6,311 and 9,260 ticks: 365, 263 and 386 µs; 0.34, 0.25 and 0.36 ns per element |
| `apps/tree.g`, `apps/memory.g` | the lines at their tops; 36 and 12 exits, 3 and 13 ms wall |
| `apps/hello.g` after, 49,624 bytes | 29,114 ns per sync round trip, 32 ns batched, 1,001,035 exits |
| `apps/panic.g`, `apps/memory`, `apps/readonly`, `apps/stack` | unchanged: the same lines and records as at B1 |

The push loop the compiler emits costs 1.15 ns per push with nothing to
fault: a load of the length, the store of the byte, the store of the
length plus one, and the loop; 1 MiB in 1.2 ms. The 256 page-ins of the
1 MiB are the difference between the fill after a trim and the fill on
mapped pages, and that difference is -50, +16 and +6 µs across the three
boots: B1's 22 to 23 µs for the same page-ins measured alone is inside
the noise of two 1.2 ms loops, so the generated code adds nothing to the
page-in that this program can see, and what it adds is the push itself,
1.15 ns, fifty times the 23 µs over the 1 MiB. The fill on fresh RAM
costs another 290 µs: the pool hands out the pages right after `.bss`,
in the 2 MiB block the image already backed, so there is no 750 µs block
fault, and what is left is the outer hypervisor's lazy backing, about
1.7 µs for every second page (docs/stacks.md 7). The bounds check costs
about a tenth of a nanosecond per element, 0.36 against 0.25 to 0.36 ns,
and nothing in one boot: every check stays, and the removal lang.md 5
allows where a linear fact proves a check waits for a program in which
the check is measurable. `apps/hello` is untouched in `cell/` and on the
ring path, and its numbers are inside M1's range with the same exit
count. The image of a program in the language is 4 KiB larger than at A4
for the same reason every image is since B1 (the page-in's code and the
tables), and within 300 bytes of its C twin.

## 2026-11-07, M4 step 1, the display device and first light

`run.sh display=1` makes `vzrun` attach a virtio-gpu device with one
1280 × 800 scanout and show the VM in a window; the Garden kernel gains
the DRM core and the virtio-gpu driver with its modesetting; `sv` opens
`/dev/dri/card0`, finds the connector's preferred mode, makes two dumb
buffers, maps each at a 2 MiB-aligned host address, fills the first
with a gradient and sets the CRTC (docs/m4.md 2, 8 step 1). Same
machine and image as M3; the boot is `apps/wait` alone, which ends at
once, timed on the Mac from `run.sh`'s start to `vzrun`'s exit.

| Run | Result |
|---|---|
| `sv`'s display lines | `1280x800 at 60 Hz, connector 41, crtc 40`; `two buffers of pitch 5120, the first frame is on screen` |
| the boot without the device | 0.203, 0.224 and 0.218 s |
| the boot with the device and the window | 0.377, 0.376 and 0.385 s |
| `apps/hello` with the display up | 31,003 ns per sync round trip, 33 ns batched, 1,001,035 exits |
| the window | a gradient, green along x and blue along y, 1280 × 800 points at the Mac's scale |

The device and the window together cost the boot about 160 ms, far
more than the 8.5 ms a virtio device cost in M2, and the guest's share
is small: the kernel's timestamps put the driver's probe at 51 ms and
`init` at 53 ms, a millisecond for virtio-gpu, so the rest is the Mac's
side, the application, its window and the scanout, which this step does
not split further. The kernel grew from 4,188,168 to 4,651,016 bytes for
DRM. `sv` is 51,208 bytes. Nothing on the ring path changed.

The same day the modeset became atomic and `sv`'s main thread an `epoll`
loop at `SCHED_FIFO`'s highest priority, the flush tick a timerfd and the
POSIX timer gone from the kernel (docs/m4.md 2, decisions 8, 9 and 16).
The display line gained the plane, `plane 35`; `apps/space`'s flush came
13.6 ms after a commit at the wait and 23.2 ms at the tick, as before;
`apps/hello` with the display up 30,133 ns per sync round trip;
`apps/ping` with `apps/pong` 103,714 ns per round trip. `sv` is 56,016
bytes and the kernel 4,585,480.

## 2026-11-07, M4 step 2, the Display object and apps/framebuffer

`compositor=0` gives `apps/framebuffer` the Display as the capability in the first
message on its boot endpoint; it maps both frame buffers, paints a moving
gradient into the one the display is not showing, presents it and waits
for `SYS_EVENT_FRAME`, sixty times; `frames=3` makes `sv` write the first
three presented frames as PNG files and print their hashes (docs/m4.md 2,
8 step 2). The times are the cell's, from `CNTVCT_EL0`. Same machine and
image as step 1; the Garden kernel with epoll and timerfd.

| Run | Result |
|---|---|
| frame intervals, the device | 16,678 and 16,679 µs for 58 of 59, one of 33,356 |
| frame intervals, the memory display | 16,666 µs for every frame but one of 33,333 |
| the present's doorbell, no dump, the memory display | 33 to 174 µs, mean 73 |
| the present's doorbell, no dump, the device | 108 to 718 µs, mean 247: the 4 MB copy into the scanout buffer and the atomic commit |
| the present's doorbell, a dumped frame | 20 to 24 ms: the conversion, the hash and 3 MB of PNG to the share, inside the doorbell |
| the first paint of a buffer | 2.5 to 2.9 ms with the buffers in whole blocks; 15 and 28 ms when the memslot ended inside a block |
| a later paint of 1280 × 800 | 0.25 to 2.5 ms |
| the dumped frames' hashes | `8f5b8ab82faca18a`, `aa3bf43029438a4b`, `78acfeba66dbff0f`, the same headless, on the device and over three boots |
| `apps/framebuffer` | sixty frames in 1.02 to 1.08 s, exit 0, 672 exits (789 with the dumps) |
| `apps/hello`, `apps/ping` with `apps/pong`, `apps/space`, `apps/board`, `apps/channel` with `apps/wait`, `apps/race` | 30,109 ns per sync round trip; 102,389 ns per round trip; the rest unchanged |

The first form of this step mapped the device's dumb buffers into the
holder so that `sv` would copy nothing, and the host refused the
memslot with `EINVAL`: its KVM takes a cacheable `PFNMAP` mapping as a
memslot only where the hardware has stage-2 forced write-back, which the
nested host lacks and so does the Cortex-A76. So the holder's buffers
are `sv`'s own memory and a present copies 4 MB into the scanout buffer,
about 0.2 ms of the 0.25 ms a present costs on the device. The buffers
are whole 2 MiB blocks: a memslot that ends inside a block gets that
block in 4 KiB pages, a nested fault each, and the first paint of such a
buffer took 15 and 28 ms. The one long interval is the second or third
frame, where the dump's 20 ms inside the present pushed the next present
past a vblank. `sv` is 65,744 bytes.

## 2026-11-07, M4 step 3, the clients' Channels and the scene ring

`compositor=0` now also makes a Channel between the compositor and every
other cell, with a `CLIENT` message per cell and `GONE` at its exit;
`cell/scene.c` is the client library over cell/scene.h, and
`lib/sha256.c` is the hash on both sides (docs/m4.md 3, 8 step 3). The
Memory pool and the window region grew from 64 to 512 MiB, which is 256
window tables in every cell's BSS instead of 32. Same machine and image
as step 2.

| Run | Result |
|---|---|
| `apps/compositor` with `apps/rects`, `compositor=0` | five records printed on the present, `rects: shown in frame 1`; the client 18 exits and 7 ms, the compositor 127 exits and 8 ms, exit 0 |
| `apps/framebuffer`, the memory display, 300 frames | 16,666 µs for every interval; paints 511 to 2,970 µs, mean 1,473; presents 36 to 282 µs, mean 95 |
| `apps/hello`, two runs | 31,401 and 31,133 ns per sync round trip, 34 and 33 ns per batched op (step 2: 30,109 and 34) |
| `apps/memory`, `apps/ping` with `apps/pong`, `apps/space`, `apps/readonly`, `apps/channel` with `apps/wait`, `apps/stack`, `apps/board` | unchanged |

`sv` is 68,776 bytes.

## 2026-11-07, M4 step 3, what the Mac window shows

A report of about 30 frames a second in the window, against the 60 the
cell measures. Three measurements, same machine and image as above, the
screen a 120 Hz one.

`apps/deadline`: the cell presents 120 frames at each of nine delays
after the previous vblank, and counts how many were shown at the next
vblank. Every present made it, the one 16,359 µs after the vblank (320
µs before the next) included: the host takes a frame at once.

| Presents after the vblank | Shown at the next vblank | One later | The longest wait |
|---|---|---|---|
| 3,084 µs (asked 0: the paint) | 120 | 0 | 16,679 µs |
| 4,831; 8,484; 10,386; 12,370; 13,356; 14,345; 15,353 µs | 120 each | 0 | 16,679 µs |
| 16,359 µs (asked 16 ms) | 120 | 0 | 16,679 µs |

A copy of `vzrun` that walks the `VZVirtualMachineView`'s layers after
1.5 s and samples them 2,000 times a second: the view is an
`NSViewBackingLayer` with one `CALayer` whose contents is an `IOSurface`.
How often that surface object changes, per second, while
`apps/framebuffer` presents:

| The guest | Contents changes a second | Seed changes a second |
|---|---|---|
| 1280 × 800, two scanout buffers, the cell at 16,678 µs per frame | 29 to 30 | 14 to 15 |
| 640 × 400, two scanout buffers | 29 to 30 | 15 |
| 1280 × 800, one scanout buffer (no `SET_SCANOUT` per frame) | 29 to 30 | 14 to 15 |
| 640 × 400, one scanout buffer | 30 | 15 |
| 1280 × 800, the mode blob at 120 Hz: the cell at 8,339 µs per frame | 30 | 15 |

So Virtualization.framework presents the guest's display 30 times a
second whatever the guest does, on a screen that does 120. The guest's
side is as it should be: the kernel's virtio-gpu driver (7.3) completes
a page flip at the next tick of its own vblank timer at the mode's rate
(`DRM_CRTC_VBLANK_TIMER_FUNCS`), after the flush's fence, which the
host signals within the 320 µs above; `sv` reads the flip event from
the KMS descriptor in its `epoll` loop; the only timer in sv/display.c
is the memory display's. Decision 17 in docs/m4.md 9.

The same from the window server's side, with Instruments on the command
line: `xcrun xctrace record --template 'Animation Hitches' --time-limit
12s --output vz.trace --launch -- _build/vzrun <the run.sh line, with
absolute paths> display=1`, then `xcrun xctrace export --input vz.trace
--xpath '/trace-toc/run[@number="1"]/data/table[@schema="metal-io-surface-access"]'`
and a count of the rows whose surface is 1280 × 800: they are all the
`WindowServer` reading the VM window's two `IOSurface`s to composite
it, and it read them 19 to 30 times a second (25, 24, 25, 30, 23 and 19
in the seconds of the run) while the cell presented 60. `vzrun` itself
commits its layer tree ten times in the run: the frames do not pass
through it. The Metal HUD (`MTL_HUD_ENABLED`, tools/macos-metal-debug.sh)
has nothing to attach to, since the view's layer is not a Metal layer.

Two settings tried afterwards. The framework's scanout configuration
has only a width and a height: there is no refresh rate to ask for
(`VZVirtioGraphicsScanoutConfiguration` in the macOS 27 SDK; no
`VZVirtioGraphicsDisplayConfiguration` exists). The view's
`automaticallyReconfiguresDisplay` makes the guest's display the window's
pixels, 2560 × 1600 on this screen, with the cell's frames 16,669 µs
apart, and the window's surface still changes 30 times a second; `vzrun`
does not set it, since `sv` reads the mode once and a live resize would
reconfigure the display under it.

## 2026-11-07, M4 step 4, the compositor

`apps/compositor` is the compositor of docs/m4.md 4 in C: the tree per
client, the renderer, the tiles, refusals and drops. The memory display,
same machine and image as above. The composite is the time from the
start of the render to the present, the whole 1280 × 800 frame cleared
and drawn, measured by the compositor with `CNTVCT_EL0`.

| Run | Result |
|---|---|
| `compositor=0 frames=2 apps/compositor apps/rects` | frames 1 and 2 hash `605d5ae9604e5eb5`: the scene, and the scene again after the refusals; composites 2,962 and 2,657 µs for the first touch of each buffer, then 506 µs; 9 frames, 6 refusals |
| two `apps/rects` | tiles of 640 × 800; frame 1 `dd58577c0b72e8bb` (one tile drawn), frame 3 `d732b30dae03ba21` (both), frame 16 `1e870964b8819bd1` after the first client's exit (its tile empty), frame 18 `82ccdb3270299fc0` after the second's (both empty); composites 469 to 2,884 µs, mean 855 over 18 frames |
| `apps/rects` with `apps/badring` | frame 2 `650af483225e5129` with the second tile's rect, frame 3 `dd58577c0b72e8bb` after the drop, the first tile unchanged; `compositor: cell 2 dropped: its ring is corrupt`, `badring: dropped as expected` |
| the refusals `apps/rects` earns | id 0, an id past the table, a parent that is the node itself, an unknown kind, a hash nobody sent, a chain deeper than the limit: each answered with its sequence number and reason, the frame after it the same scene; text one byte too long refused by the library |
| `apps/hello` | 29,270 ns per sync round trip, 31 ns per batched op (step 3: 31,133 and 31,401; `sv` unchanged by this step) |

## 2026-11-07, M4 step 5, resources and images

`RESOURCE` messages, the hash check, the dedup and image nodes
(docs/m4.md 8 step 5). The memory display, same machine and image as
above. The client's time is `cell_resource_put` whole: the Memory object
created, mapped, filled, hashed and sent; the compositor's is the hash
of the mapped object, first touch of its pages included.

| Run | Result |
|---|---|
| `apps/rects`, the 64 × 64 disc, 16 KiB | sent in 479 µs; mapped and hashed in 145 µs |
| `apps/rects`, the 512 × 512 gradient, 1 MiB | sent in 7,981 µs; mapped and hashed in 7,094 µs, the first touch of 256 pages (the hash itself is under 1 ms per MiB) |
| the same beside a second `apps/rects` | the second's disc, gradient and font `already held`; its gradient sent in 70,225 µs while the first's was being hashed |
| `compositor=0 frames=2 apps/compositor apps/rects` | frames 1 and 2 hash `a595d1d4f6dd2afa`; composites 2,939 and 2,882 µs for the first touch of each buffer, then 606 to 645 µs with the three images; 10 refusals, 3 resources |
| two `apps/rects`, frames 1 and 4 | `002ce3cdd9ef0328` (one tile), `2b81c474e20559c1` (both) |
| the refusals `apps/rects` earns now | the six of step 4, then a font where an image is wanted, a source rectangle outside the image, a hash that is not the bytes', a size that is not the image's |
| `apps/hello` | 28,945 ns per sync round trip, 31 ns per batched op (step 4: 29,270 and 31; `sv` unchanged by this step) |

## 2026-11-07, M4 step 6, frames and motion

`apps/slide` beside the compositor (docs/m4.md 8 step 6): the mover's
second of ease-out and the list's two seconds of linear scroll, the
compositor compositing every frame; the memory display, same machine
and image as above.

| Run | Result |
|---|---|
| `apps/slide`, no dumps | 120 frame messages for the two seconds, numbers 2 to 121 consecutive, every interval 16,666 µs, none off the period by more than 2 ms; composites 561 to 2,831 µs, mean 1,099 over 123 frames |
| `frames=125`, twice | the 125 hashes the same on both boots; frame 121, the motion's last, `b10c90ef1eee62f4`, and frame 122, the mover put at its target without motion, the same; with a dump inside every present 26 of the 120 intervals were a period late, as expected |
| `apps/rects` after the change | frame 1 `a595d1d4f6dd2afa`, as in step 5 |
| `apps/hello` | 29,129 ns per sync round trip, 31 ns per batched op (step 5: 28,945 and 31; `sv` unchanged by this step) |
## 2026-11-07, lang A6, coroutines and channels in a cell

The compiler emits the coroutines and channels of docs/lang.md 4 inside
one cell: a coroutine started by `go` is a state machine over a frame in
a table of fixed-size slots, a channel is a record and a buffer in the
cell's own tables, and the scheduler is a run queue in generated C
(docs/lang_plan.md A6). Nothing under `cell/` or `sv/` changed, so every
C app is the same image as at M4 step 3. Same machine and image as A5:
Apple M5 Max, macOS 27.2, the Garden image under Virtualization.framework
with nested virtualization, our kernel with 4 KiB pages and
`thp_anon=2M:always` from `run.sh`; `CNTFRQ_EL0` is 24 MHz, so one tick
is 41.7 ns and a per-round-trip number is an average. `apps/pingpong.g`
takes the number, three boots, each image alone in its boot: two
coroutines exchange 1,000,000 values over two unbuffered channels, so a
round trip is two sends that each wait for their receiver, two handoffs
and two returns to the scheduler. The exit count `sv` prints is the
check on `WAIT`: a program in one cell makes no exits beyond its writes,
its exit and the two the runtime makes at init.

| Measurement | Result, three boots |
|---|---|
| 1,000,000 round trips between two coroutines over two unbuffered channels | 388,486, 395,425 and 391,864 ticks: 16,187, 16,476 and 16,328 µs; 16.18, 16.47 and 16.32 ns per round trip |
| `apps/pingpong.g`, 58,832 bytes | the lines at its top; 16 exits: 12 writes, the exit, the runtime's 2 at init; 0 `WAIT`s; exit 0, 18 to 19 ms wall |
| `apps/fetch.g`, 58,688 bytes | `fetch: 100 200`, `fetch: ok`; 9 exits: 6 writes, the exit, 2; 0 `WAIT`s; three boots the same |
| `apps/actors.g`, 58,696 bytes | `actors: 10 20 30`, `actors: the worker ended`; 12 exits: 9 writes, the exit, 2; 0 `WAIT`s; three boots the same |
| `apps/closed.g`, 54,192 bytes | `closed: sending on a closed channel`, `main:4 send on a closed channel`, then the BRK fault record; three boots the same |
| a deadlocked program (main awaits a coroutine parked on a recv, a third parked in a select on two channels) | `fatal: every coroutine is asleep`, then `main: await of sink`, `picker: select on channel 2, 3`, `sink: recv on channel 1`; exit 2 |
| `apps/hello.g` after, 54,048 bytes | 31,138 ns per sync round trip, 32 ns batched, 1,001,035 exits |
| `apps/tree.g`, `apps/memory.g`, `apps/grow.g`, `apps/panic.g` | the lines at their tops: unchanged |
| `apps/hello` and every other C app | unchanged images: nothing under `cell/`, `sv/` or `build.sh`'s C path changed |

A round trip between two coroutines costs 16.3 ns, about 390 cycles of
work that is all inside the cell: four calls into the generated
runtime, two direct handoffs through the channels' queues (the sender
copies 8 bytes to where the parked receiver's frame expects them and
wakes it), two returns to the scheduler and two switches back into the
coroutines at their resume points, with every local of both coroutines
a field of its frame. No `WAIT` happens, since nothing in A6 waits on a
completion-queue event: the scheduler's quiescence rule has the branch
and no producer until A7's messages. This is the number the mailbox's
in-cell path has to match: `apps/ping` with `apps/pong` through `sv`
cost 102,389 ns a round trip at M4 step 2, six thousand times more, so
an in-cell channel that goes through `sv` would be a different language.
hello.g is inside M1's range with the same exit count; its C is
unchanged except that the emitted header names A6, since a program
without coroutines gets no scheduler and no frame. Every image in the
language is 4.4 KiB larger than at A5 for the reason every image is since
M4 step 3: `cell/scene.c` and `lib/sha256.c` are in the runtime.

## 2026-11-07, M4 step 7, text and the board's view

The runtime's font (cell/font.c, 95 cells of 8 × 16, a 760 × 16 atlas),
text nodes in the compositor, and the board's view (docs/m4.md 8 step
7). The memory display, same machine and image as above.

| Run | Result |
|---|---|
| the font as a resource | 48,640 bytes, mapped and hashed by the compositor in 336 to 364 µs |
| `apps/slide` with twenty text lines of 48 glyphs | 120 frame messages, intervals 16,666 µs every one; composites 483 to 3,147 µs, mean 764 over 123 frames (the lines were rects alone in step 6: mean 1,099, the same frames with fewer fills); frame 121 and the rest frame 122 `73e2fa96e5793556`; two boots' 125 hashes the same |
| `apps/board` with six messages, `frames=3` | six 64 × 64 thumbnails, each mapped and hashed in 111 to 121 µs; composites 518 to 2,919 µs, mean 610 over 181 frames; the view up 180 frames, the cell 3,216 ms |
| the next boot, seven messages | the six older thumbnails hash as they did (`ac231a5e99777908`, `0728595898f82c92`, `f1efbdac42d36cc4`, `ff1650df2ccc2d73`, `b35648822421fa55`, `764dadbc9a8469a8`), one new; the compositor, fresh, maps each once |
| `apps/rects` after the change | frame 1 `a595d1d4f6dd2afa`, as in step 5 |
| `apps/hello` | 30,202 ns per sync round trip, 31 ns per batched op (step 6: 29,129 and 31; `sv` unchanged by this step) |

## 2026-11-07, M4 step 8, the compositor's numbers and the budget

`apps/scenebench` beside the compositor (docs/m4.md 7, acceptance 10
and 11): five scenes, twenty presents each, the frame messages' new
`composite_ns` for what each frame cost and the clock before each
present against the frame's shown time; alone, and with two `apps/hello`
spinning beside it as busy cells. The memory display, same machine and
image as above. Composite times are of the whole 1280 × 800 frame,
cleared and drawn; "idle" is the compositor and the bench alone, "busy"
with the two cells.

| Scene | Composite, idle (min, mean, max µs) | Composite, busy (min, mean, max µs) |
|---|---|---|
| an empty frame | 498, 925, 2,881 | 512, 790, 3,065 |
| 100 rects of 40 × 40, half of them translucent | 649, 1,394, 1,963 | 607, 635, 680 |
| 1,000 rects | 1,127, 1,627, 2,857 (2,220, 2,562, 2,788 in the run before the kernel's timers below) | 1,045, 1,134, 1,799 |
| a full-tile image, 1280 × 800 drawn at its size | 1,272, 1,874, 3,490 | 778, 798, 842 (426 × 800: the tile is a third with two cells beside) |
| 50 lines of 48 glyphs | 1,243, 1,877, 2,476 | 720, 735, 782 |

The busy numbers are the lower ones: with the machine idle the
compositor's vCPU sleeps between frames and wakes on whatever core at
whatever clock the host gives it, and every composite pays for that;
two spinning cells keep the host's cores up and the compositor's frames
drop by half. The max of every scene's first frame is the first touch of
the buffer's pages.

| Measure | Result |
|---|---|
| the budget, acceptance 11 | 1,000 rects in 1.6 to 2.6 ms idle and 1.0 to 1.1 ms busy, within 4 ms: damage tracking waits |
| present to shown | 15.2 to 16.7 ms mean idle, 16.0 to 16.5 busy, 5.3 ms min: a present right after a frame's message waits for the next vblank of the memory display's grid, and the sooner the message comes the longer the wait; the image scene's first present 31,023 µs idle, the first touch of a 4 MB resource's pages |
| the compositor's turn after a vblank, the kernel's timers at jiffies | idle: min 246, mean 1,990, max 3,837 µs, under 0.5, 1, 2 and 4 ms 15, 9, 27, 50 of 101; two busy cells: min 161, mean 2,212, max 3,940, 7, 11, 33, 52 of 103; and `sv` itself read the frame events 410 to 4,717 µs after their vblank, mean 2,189: the whole turn was the timerfd firing on the next jiffy, 4 ms apart at the default HZ |
| the same with `CONFIG_HIGH_RES_TIMERS` | `sv` reads the events 121 to 9,314 µs late idle, mean 591, and 34 to 754 busy, mean 204; the compositor's turn idle min 229, mean 732, max 9,582 (35, 57, 7, 1, 1 of 101: the host waking an idle vCPU), with two busy cells min 101, mean 271, max 831 (81, 22, 0, 0, 0 of 103): the priority's number |
| `NODE_PUT` | 1,584 ns per node idle, 1,078 busy, after 1,728 and 1,139 for the first thousand on the ring's fresh pages; `NODE_DELETE` 350 and 235 ns |
| `RESOURCE` per MiB | the 4,000 KiB image sent in 22,139 µs idle: 5.7 ms per MiB for the object created, mapped, filled, hashed and sent, its pages fresh; step 5's 1 MiB: 8.0 ms sent, 7.1 mapped and hashed |
| the boot with the graphics device against without | the kernel's `Run /init` at 42.7 to 46.8 ms without, 47.5 to 64.4 ms with: 5 to 18 ms of probing; sv's display open and the window on top (step 1: about 160 ms together) |
| `apps/hello`, the kernel with high-resolution timers | 30,679 ns per sync round trip, 33 ns per batched op (29,281 and 32 on the kernel before, in the same hour; step 7: 30,202 and 31) |

## 2026-11-07, M5 step 1, the input devices

The Mac's keyboard and pointer reach the guest as USB HID devices on an
xHCI controller (docs/m5.md 2); the kernel gains USB, HID, evdev and
sysfs, and `sv` looks for `/dev/input/event*` from a timer until it has
a keyboard and a pointer. Same machine as above.

| Measure | Result |
|---|---|
| the kernel's image | 5,122,056 bytes, from 4,585,480: 537 KB for USB, HID, evdev and sysfs (558 options, 499 of them y) |
| the kernel's `Run /init` with the window | 57.7 and 65.4 ms, against 47.9 and 47.3 without: about 10 ms of xHCI probing before init; the controller and hubs registered at 64 to 72 ms |
| the devices | `usb 1-1: new full-speed USB device` at 324 ms, the keyboard an input device at 470 ms; the pointer's at 593 and 738 ms: enumeration is after init, which is why `sv` looks again |
| `sv`'s looks | every 100 ms, both found by the eighth; a headless run does not look |
| `apps/hello` | 31,210 ns per sync round trip, 33 ns per batched op on the kernel with USB (M4 step 8: 30,679 and 33; 29,199 and 31 after the rebase, the same day) |

## 2026-11-07, lang A6b, handles, stacks per coroutine, any value over a channel

The compiler's channels have two handles, `wchan T` and `rchan T`, whose holders
the generated runtime counts; a coroutine `go` starts owns its data
stacks, taken from the free list above the static count and reached as
its frame's base plus a number; and a value of any size crosses a channel
(docs/lang_plan.md A6b). Nothing under `cell/` or `sv/` changed, so every
C app is the same image as before. Same machine and image as A6: Apple
M5 Max, macOS 27.2, the Garden image under Virtualization.framework with
nested virtualization, our kernel with 4 KiB pages as of M4 step 8 (with
`CONFIG_HIGH_RES_TIMERS`, before M5 step 1 added USB; the step was
rebased onto it after these runs) and `thp_anon=2M:always` from
`run.sh`; `CNTFRQ_EL0` is 24 MHz, so one tick is 41.7 ns and a
per-round-trip number is an average. A6's `apps/pingpong.g` image, built
from the C the A6 compiler emitted, and A6b's were booted alternately in
the same minutes, since the day's boots of the A6 image alone ranged from
17.0 to 20.7 ns against the 16.3 recorded at A6; each image alone in its
boot.

| Measurement | Result, three boots |
|---|---|
| A6's `apps/pingpong.g`, 1,000,000 round trips over two unbuffered channels | 404,024, 400,471 and 412,945 ticks: 16.83, 16.68 and 17.20 ns per round trip |
| A6b's, alternated with it | 421,620, 416,919 and 412,553 ticks: 17.56, 17.37 and 17.18 ns per round trip; 16 exits, 0 `WAIT`s, exit 0 |
| the same with the runtime's park left out of line by the compiler (the first A6b build) | 19.5 to 21.4 ns on eight boots against 16.1 to 17.3 for A6 in between: a fifth of the round trip |
| `apps/cogrow.g`, 1,048,576 pushes of a byte on a `vec byte` inside a coroutine `go` started, on stacks it took at its start, the addresses its base plus a number | fresh RAM 51,173, 54,292 and 51,209 ticks: 2.03, 2.15 and 2.03 ns per push; after a `trim` 29,086, 31,401 and 29,086 ticks: 1.15, 1.24 and 1.15; with the pages mapped 28,667, 29,533 and 28,671 ticks: 1.13, 1.17 and 1.13 |
| `apps/grow.g` the same day, main's constant addresses, its C unchanged from A5 | fresh RAM 2.01, 2.05 and 2.03 ns per push; after a `trim` 1.15, 1.16 and 1.15; with the pages mapped 1.13, 1.13 and 1.13 (A5: 1.43, 1.15 and 1.15) |
| `apps/fetch.g`, 68,848 bytes: two fetches of an `arr byte` of 100 and 200 bytes over a reply channel each, awaited together | `fetch: 100 200`, `fetch: aaaa bbbb`, `fetch: ok`; 14 exits, 0 `WAIT`s; three boots the same |
| `apps/actors.g`, 64,608 bytes: two workers on cloned handles, `drop jobs` ending both | `actors: 10 20 30`, `actors: the workers ended`; 12 exits; three boots the same |
| `apps/closed.g`, 60,104 bytes | `closed: sending on a closed channel`, `main:4 send on a closed channel`, then the BRK fault record; three boots the same |
| `apps/stacksout.g`, 60,064 bytes: a `go` loop of coroutines needing one stack each | `stacksout: 64 stacks, 1 static`, then on the 64th `go` `stacks: go hold needs 1, none left` and the BRK record; three boots the same |
| `lang/test/build_co.g`, `build_chan.g`, `build_select.g`, `build_vchan.g`, `build_drops.g`, linked by hand | their `-- run:` lines; `build_vchan.g`, an `arr byte` at a rendezvous, two in a byte queue drained after the `wchan` dropped, a root with a variable-size parameter and result, three boots the same |
| `apps/hello.g`, 59,936 bytes | 28,574 ns per sync round trip, 31 ns batched, 1,001,035 exits; its C, `apps/grow.g`'s, `apps/tree.g`'s and `apps/panic.g`'s unchanged from A6 but for the header |
| `apps/hello` and every other C app | unchanged images: nothing under `cell/`, `sv/` or `build.sh`'s C path changed |
| after the rebase onto M5 step 1, its kernel with USB: A6's `apps/pingpong.g` and A6b's alternated | A6 16.48, 16.30 and 16.21 ns; A6b 16.73, 17.26 and 16.80 ns per round trip; `apps/cogrow.g` 1.11 ns per push with the pages mapped; every language app, the five build tests and `apps/tree.g`, `apps/memory.g`, `apps/panic.g` their lines; `apps/hello.g` 31,682 ns sync and 33 batched, `apps/hello` 31,092 and 33 (M5 step 1: 31,210 and 33) |

The round trip is within noise of A6's: 17.4 against 16.9 ns on the same
boots, with every send carrying its value's size and every channel
operation reading a count where it read a flag. The first A6b build cost
20.5 ns: the receive path had grown by the byte queue of buffered values,
and the compiler stopped inlining the park, the function that puts a
coroutine's case on a channel's queue, into `g_send` and `g_recv`. The
byte queue's functions are out of line now and the park is `always_inline`
(`lang/crt.c`), and the number is back; the base add of a coroutine's
stacks is not on this path, since `pingpong` holds no variable-size value,
and it costs nothing measurable where it is: `cogrow`'s fill inside a
coroutine matches `grow`'s in `main` to the tick with the pages mapped,
1.13 ns per push, so the add of `co->sbase` is folded into the address the
loop already computes. The day's grow numbers on fresh RAM are 2.0 ns
where A5 measured 1.4: the kernel's timers changed since (M4 step 8), and
the number is the host's first touch, not the language's.

## 2026-11-07, M5 step 2, the Input and the scripted path

The Input object and its event, moves coalesced and the rest queued in
`sv`, and `input=<file>` delivering a script's records at their times
(docs/m5.md 3). The memory display, same machine as above; the holder
`apps/framebuffer`, which reads its queue once per frame.

| Measure | Result |
|---|---|
| apps/framebuffer.input, ten events over 2.15 s | every record delivered in order with the pointer where the script put it; the script's zero at 58,497 µs of the clock, the 300 ms event's record made at 358 ms, the 2,150 ms one's at 2,208: each within a millisecond of its time |
| a script of 50 moves and 300 key presses at 100 ms, a release at 200 ms | 16 moves delivered, then the latest; 256 presses, then the release; `sv: input: 44 records dropped: the holder was slow` |
| the records' times | `time_ns` is `sv`'s clock when the record was made, 59 ms after the kernel's zero in these runs, which is when `sv` started |
| `apps/hello` | 29,307 ns per sync round trip, 31 ns per batched op (step 1: 31,210 and 33) |

## 2026-11-07, M5 step 3, routing in the compositor

The cursor, hit testing, enter, leave, move, down, up, the focus and
keys in the compositor, and `apps/clicker` and `apps/typer` with their
scripts (docs/m5.md 4 and 6). The memory display, same machine as above.

| Measure | Result |
|---|---|
| apps/clicker.input, 14 events | 14 pointer and 2 key messages, in the order of the script; a record's time within a millisecond of its scripted time (the 300 ms move's at 346 ms, the script's zero at 46 ms); frame 200, the state after every event, `dc8f576116b3719d` on two boots, the clicker's line saying the click's time from its first message to 10 ms so that a boot's frames hash as the last's |
| the same with `frames=250` | every present dumps a PNG for about 20 ms under the lock, which holds the main thread's timers back: the 300 ms move's record at 374 ms, the compositor's turns after a vblank 3 to 34 ms; dumps are for hashes, not timing |
| apps/typer.input, 35 events | 32 key messages, the field "Hello Garden" |
| two clickers, the script in the left tile | the left 14 pointer and 2 key messages, the right none |
| a flood: a click, then 50 moves and 300 presses at one instant | 277 records reached the compositor, 278 messages sent, 241 lost to the clicker's queue of sixteen, counted in the summary; `sv: input: 44 records dropped: the holder was slow` |
| a frame with the cursor | composites 484 to 613 µs minimum, as without it: the arrow is 209 pixels |
| `apps/hello`, `apps/rects` | 29,470 ns per sync round trip, 32 ns per batched op (step 2: 29,307 and 31); rects' frame 1 `a595d1d4f6dd2afa` as in M4 |

## 2026-11-07, M5 step 4, scroll by the wheel

A scroll group moved by the compositor on a wheel step, clamped to its
content, the client told after (docs/m5.md 4); `apps/list` with its
script. The memory display, same machine as above.

| Measure | Result |
|---|---|
| apps/list.input, a move and 25 wheel steps | 25 `SCROLLED` messages: twenty of 40 pixels, the clamp at the top (`0,0`) and at the bottom (`0,-1400`, a content of 2,000 in a clip of 600), the cell's own put to -400 honoured, three steps from there |
| frames | 29 composited for 2 presents by the cell: the rest were the wheel's and the cursor's; frames 28 and 29 `babf4550e986d296` and `8cc223c8878e1851` on two boots |
| a scroll frame | composites 478 to 481 µs minimum: the hundred lines of 64 glyphs, 30 of them in the clip |
| `apps/slide` with the flag | frames 121 and 122 `73e2fa96e5793556`, as in M4 step 7 |
| the deadlock rule | `apps/wait` alone still ends with `sv: deadlock`; a script with events to come or an open device holds it off |
| `apps/hello` | 30,030 ns per sync round trip, 32 ns per batched op (step 3: 29,470 and 32) |

## 2026-11-07, M5 step 5, the input numbers

`apps/inputbench` beside the compositor (docs/m5.md 7, acceptance 6):
12 and then 1,000 rects that ask for input, a script of 50 moves and 10
clicks over each; the compositor's summary with its hit tests and its
input-to-screen time. The memory display, same machine as above; "idle"
is the compositor and the bench alone, "busy" with two `apps/hello`
beside them.

| Measure | Idle (min, mean, max µs) | Busy (min, mean, max µs) |
|---|---|---|
| a record's time to the cell's reading of its pointer message, 12 rects | 150, 392, 743 over 61 | 113, 149, 227 over 61 |
| the same, 1,000 rects | 212, 468, 948 over 131 | 109, 171, 304 over 104 |
| a click's record to the frame that shows the rect turned, the cell presenting at once | 2,402 to 4,831, 10,541 to 11,997, 18,938 over 11 each | 2,888, 9,862, 16,232 |
| the compositor's hit test, up to 1,000 nodes walked | 0, 29, 189 over 122 | 0, 4, 80 over 122 |
| input to screen: a move's or a wheel's record to the vblank of its frame | 1,954, 10,852, 18,962 over 122 | 2,832, 9,668, 16,241 over 122 |
| the same for `apps/list`'s wheel, a step every 50 ms | 15,119, 15,469, 15,836 over 26: every step lands at the same place of the period |

The path costs under half a millisecond; what a person sees waits for
the next vblank, which the memory display's grid makes 2 to 19 ms and
10 on average. Busy cells beside the compositor shorten every number,
as M4 step 8 found: an idle host wakes a sleeping vCPU slowly.

| Also | Result |
|---|---|
| `apps/rects`, `apps/slide`, `apps/board` | frame 1 `a595d1d4f6dd2afa`, frames 121 and 122 `73e2fa96e5793556`, the view up 180 frames: as in M4 |
| `apps/hello` | 28,614 ns per sync round trip (step 4: 30,030) |
| the boot's cost of USB | M5 step 1: 537 KB of kernel, about 10 ms before init |

## 2026-11-07, vzrun step 1, the input port

The Mac's keyboard and pointer as records on a port of a virtio console
device, written by `vzrun`'s own view over the framework's, in place of
the USB devices of M5 step 1 (docs/vzrun.md 2). Same machine as above.

| Measure | Result |
|---|---|
| the kernel's image | 4,651,016 bytes, from 5,122,056 with USB, HID, evdev and sysfs: 471 KB less (540 options, 484 of them y) |
| the kernel's `Run /init` with the window | 65.2 to 81.1 ms, against 57.7 to 65.4 with USB and 47.1 without the window: the console device's probe about where the controller's was |
| the port | `/dev/vport5p0`, found at `sv`'s first look, since the console device probes before init; the first four virtio devices are the serial console, the block device, the share and the entropy, the fifth the graphics device |
| headless runs | `apps/clicker`'s script as before, frame 200 `dc8f576116b3719d`; `apps/hello` 28,630 ns per sync round trip |

A scripted record's time is the script's own from here on, not the
delivery's: a dumped run's presents held the script's timer back by up
to 20 ms, and `apps/clicker`'s line, which rounds a click's time from
its first message to 10 ms, flipped a glyph between boots. With the
script's time frame 200 is `dc8f576116b3719d` on every boot, dumped or
not, and `apps/inputbench`'s "record to the cell's message" now counts
the delivery's lateness too: 333 to 1,087 µs, mean 771, idle, over 12
rects, and 424 to 1,358, mean 808, over 1,000.

## 2026-11-07, vzrun step 2, the display device

`vzrun`'s own virtio-gpu device (docs/vzrun.md 1) in place of the
framework's graphics device and view: the frames through a Metal layer
on a `CAMetalDisplayLink`, the EDID's one timing at the screen's rate.
Same machine as above; the screen the built-in display, 120 Hz, scale 2.

| Measure | Result |
|---|---|
| the mode the kernel's driver takes | `sv: display: 1280x800 at 120 Hz`, from the EDID (`-virgl +edid`, one scanout, no capsets); its vblank timer at that rate |
| `apps/framebuffer`, 300 frames | intervals 8,333 µs min and mean, 8,334 max over 299 (16,666 on the framework's device); paints 592 to 3,076 µs; presents 120 to 878 µs; `sv` read the frame events 41 to 2,035 µs after their vblank, mean 608 |
| the device's side of that run | 301 transfers, 301 flushes, 0 dropped, 0 bad commands |
| `apps/compositor` with `apps/clicker`'s script, and with `apps/slide` | 245 transfers and 245 flushes each, no bad command: the driver's flips between the two buffers, the scanout set per flip, the damage transferred; composites mean 1,205 and 1,228 µs, turns after a vblank mean 790 and 742 |
| the kernel's `Run /init` with the window | 65.3 to 65.6 ms over three boots, against 65.2 to 81.1 with the framework's device in step 1 and 47.2 without a window; the device probes in 0.9 ms, `virtio-gpu-pci detected` to `Initialized virtio_gpu` |
| headless runs | `apps/rects` frames 1 and 2 `a595d1d4f6dd2afa`, `apps/slide` frames 121 and 122 `73e2fa96e5793556`, `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/hello` 28,640 ns per sync round trip, 31 ns per batched op |
| the presents on screen | not measured: the Mac's screen was locked for every run (`loginwindow` the frontmost process), so the window server displayed no window; the display link ticked at 60 Hz and stopped once the layer's three drawables were presented and never shown, and a plain Metal window outside `vzrun` did the same. The first run on an unlocked screen gives this number (docs/vzrun.md 5, step 2) |

`apps/clicker` and `apps/typer` count 240 frames for their four seconds,
which at 120 Hz are two: the scripted clicker on the device heard 12 of
its 16 messages before it exited. The scripts are headless at 60 Hz and
unchanged; a hand on the window gets two seconds until the two apps
count time instead of frames. (They do since the next change: four
seconds of the display's period from the info message, 240 frames at
60 Hz as before, 480 at 120; the scripted runs' hashes are the same.)

## 2026-11-08, vzrun step 3, the presents on the screen

The number step 2 could not take: `./run.sh compositor=0 display=1
_build/apps/framebuffer.bin` run by hand on the unlocked Mac, the window
on the built-in 120 Hz display. `vzrun`'s last line is the count.

| Measure | Result |
|---|---|
| `apps/framebuffer`, 300 frames, on the screen | 301 transfers, 301 flushes, 0 dropped; 300 presented of 324 ticks at 120 Hz, 119.3 a second over 2.5 s; 0 bad commands. Every frame the cell presented was blitted into a drawable and presented, one per tick of the display link; the 24 ticks without a present are the boot's before the first flush and the end's after the last |
| the framework's view, for the record | 30 a second whatever the guest did (docs/measurements.md M4 step 3, docs/m4.md decision 17) |

Decision 17 of docs/m4.md is closed: the Mac window shows the cell's
frames at the screen's rate, and the cell's vblank is the screen's.
The boot and the headless numbers are step 2's entry. Not measured:
acceptance 2, a hand on `apps/clicker`, `apps/typer` and `apps/list`
over the window, and acceptance 5, `apps/slide`'s hashes on a 60 Hz
screen, where the device's mode is the memory display's.

## 2026-11-08, lang A6c, the second app: apps/clicker.g beside apps/clicker.c

The compiler's boot channel (`endpoint T`, its `send` one `MSG_SEND`, its
`recv` the scheduler's first producer of `WAIT`), `decode` with the checks
the compiler generates per message type, `encode`, `sendraw` with its
gift, `store` and `load` into a mapped object, `sha256` and the integer
conversions (docs/lang_plan.md A6c), and `apps/clicker.g`, which speaks
the protocol of cell/scene.h itself. Nothing under `cell/` or `sv/`
changed, so every C image is the same as before and `apps/hello` is as
vzrun step 3 measured it (28,640 ns per sync round trip, 31 ns batched),
said rather than re-measured, since the ring path did not move. Same
machine and image as above: Apple M5 Max, macOS 27.2, the Garden image
under Virtualization.framework with nested virtualization, our kernel
with 4 KiB pages as of vzrun step 3, `thp_anon=2M:always` from `run.sh`,
the memory display, on `main` at d47f093 merged in, whose scripted
records carry the script's own times (7f8c99c) and whose C clicker
counts its frames from the display's period, as the twin does since.
Each run is `./run.sh compositor=0 input=apps/clicker.input frames=250
_build/apps/compositor.bin` and the clicker's image: two boots of the
twin, one of the C clicker, and one of a copy of the twin's C that
prints its scheduler's counters at exit.

| Measure | Result |
|---|---|
| the twin's transcript, 14 pointer and 2 key messages, and its summary line | the C clicker's lines, word for word; a message's time is the script's plus the boot's start of `sv` (353 to 364 ms here), the one thing that differs from boot to boot, for the C clicker as for the twin |
| the font resource | `45c95ab2b1a3d2f4`, the runtime's, from the atlas the twin draws and hashes itself |
| frame 200, the state after every event | `dc8f576116b3719d` on both boots of the twin and on the C clicker's, the hash M5 step 3 recorded |
| the nine states a boot's frames pass through: the tile, the cursor arrived, three clicks and three moves, the empty tile after the exit | every state's hash the same for the twin and the C clicker, on both boots; a state begins one or two frames earlier or later from boot to boot, which is the only difference: 1 of 242 frames between the C clicker and the twin's second boot, 16 between it and the twin's first, 15 between the twin's own two |
| exits, `sv`'s count of the cell's doorbells | 674 for the twin, 674 for the C clicker, on every boot: 240 presents, one `WAIT` per frame but two, and the writes of the transcript |
| `WAIT`s | 238 for 240 frames, 0.99 per frame: the completion queue was empty when the frame's events were needed on every frame but two, where a message had arrived before the present's answer; the same count as before the merge |
| malformed messages, events that were not messages | 0 and 0 |
| from the scripted click to the frame that shows the rect | the `down` message is printed after frame n and frame n + 2 hashes as the turned state, for every click of every boot, the same for the twin and the C clicker; the compositor's own input-to-screen number (M5 step 5) says the same: mean 20.1 and 20.3 ms over the clicks for the twin's two boots, 20.3 for the C clicker's, with a frame about 20 ms here, since every present dumps a PNG |
| the images | `apps/clicker.g.bin` 85,320 bytes, `apps/clicker.bin` 59,960 |
| the sources | `apps/clicker.g` 319 lines, 14,795 bytes, of which the glyph table copied from cell/font.c is 97 lines, 6,764 bytes, so the program itself is 222 lines, 8,031 bytes; `apps/clicker.c` 236 lines, 7,022 bytes, plus the 157 lines, 8,694 bytes of cell/font.c and cell/scene.c's 145 it uses |
| `lang/test.sh` | 148 passed: the 138 of A6b, `build_bytes.g`, `build_bytes_later.g`, `err_bytes.g`, `err_bytes_flat.g`, `fmt_open.g`, the doc examples, and lang.md 2's answering cell, which builds now |

Before the merge, on 5c419e2, a record's time was its delivery's and the
dumps held the script's timer back by up to 20 ms, so the line under the
grid, which rounds a click's time to 10 ms, fell on either side of a
boundary from boot to boot: the C clicker's own two boots then differed in
as many frames (215 of 241) as the C's and the twin's (216), and the two
matched wherever the rounding agreed, frame 200 included. With the
script's times the question is gone.

The twin does what the C does with the same number of exits: every
message is one doorbell either way, and the generated scheduler waits
once per frame as `cell_scene_event` does. Its program is shorter than
the C's by a sixteenth in lines and longer by a seventh in bytes, since
every node is constructed with all 21 fields and every ABI field takes a
conversion; the glyph table it carries is the one piece of the runtime
it could not reach (docs/lang.md 8). The image is 25 KiB larger: the
generated scheduler, the message checks and the frames of a coroutine
program.

## 2026-11-08, M6 step 1, the agent port

`vzrun`'s port 1 bridged to a Unix socket, `sv`'s Channel to it,
`apps/gateway`, and `garden boot`, `ping`, `test`, `halt` (docs/m6.md 2,
3 and 9). Same machine as above, headless: no display, the memory
display's 60 Hz.

| Measure | Result |
|---|---|
| `garden boot gateway=0 apps/gateway`, the spawn of `vzrun` to the first pong | 244 ms, the kernel's boot and `sv`'s start included |
| `garden ping -c 1000`, Mac to gateway to Mac | min 102, mean 116, max 279 µs: the socket, `vzrun`'s thread, the console port, `sv`'s read into a message, the gateway's wake and MSG_SEND, `sv`'s write, and the same way back |
| `garden test` | an unknown type, a 1,048,577-byte record and a 3-byte ping each refused with ERROR, the gateway counting 4 taken and 3 refused; the ping after them in 154 µs |
| the 1 MiB record's back-pressure | `sv` paused the port's reading 23 times while the gateway drained its queue; 1,048,664 bytes in, none lost |
| the same beside `apps/compositor` and a busy `apps/hello`, `garden ping -c 10` | min 112, mean 151, max 272 µs while hello's million round trips ran; hello exited, the run stayed up for the port, and `garden halt` ended it |
| headless runs | `apps/hello` 29,369 ns per sync round trip, 31 ns per batched op; `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/rects` frames 1 and 2 `a595d1d4f6dd2afa`; `apps/fault` its record and the run's end, as before |

## 2026-11-08, M6 step 2, live input through the port

`SYS_OP_INPUT_WRITE`, the Input with WRITE to the gateway, the `INPUT`
record and `garden input` (docs/m6.md 4 and 9). Same machine as above,
headless, `apps/compositor`, `apps/gateway` and `apps/clicker` booted by
`garden boot`.

| Measure | Result |
|---|---|
| `garden input -f apps/clicker.input` | the 14 records over 2,350 ms at the file's times; the clicker's transcript the same 17 lines as the `input=` run's, the `t` fields apart (they are the records' times, which are the replay's), and the same end state, "on: 16" |
| a record to its DONE, Mac to gateway to `sv` to the compositor's queue and back | min 354, mean 422, max 525 µs without frame dumps; with `frames=200`, min 666, mean 9,702, max 20,636 µs, each dump holding the lock about 20 ms (docs/measurements.md M5 step 2 saw the same of the script's timer) |
| frame 200 with `frames=200` | `214d26c6e16f8249`, not the scripted run's `dc8f576116b3719d`: `sv` stamps a live record when it takes it (docs/m6.md decision 9), the dumps hold that back by up to 20 ms, and the clicker's line rounds a click's time to 10 ms. Without dumps the frames are the same scene; the check on the records themselves is step 4's |
| `garden input "move 5000 5000"` | refused by `sv` with `SYS_E_INVALID`, said by `garden`; the run goes on |
| `garden boot` to the first pong, with three cells | 218 to 304 ms |
| headless runs | `apps/hello` 30,276 ns per sync round trip, 34 ns per batched op; `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/typer`'s script 32 keys and "Hello Garden"; `apps/rects` frames 1 and 2 `a595d1d4f6dd2afa` |

## 2026-11-08, M6 step 3, cells at run time

`CELL_START` and `CELL_STOP`, slots reused, a fault ending its cell, the
`EXITED` events, `garden load` and `stop` (docs/m6.md 5 and 9). Same
machine as above, headless, `apps/compositor` and `apps/gateway` booted by
`garden boot`, the rest loaded over the port.

| Measure | Result |
|---|---|
| `garden load apps/clicker client` into a slot never used | 3,136 to 4,852 µs from the record's send to its DONE: the image over the port, a Memory object made, mapped and filled by the gateway, the slot's VM made, the image copied, the heap found, the client wired, the thread cloned |
| the same into the slot the clicker had just left | 24,274 µs: the slot's 64 MiB of pages dropped with `madvise`, its VM ended and made again (the vCPU re-initialized in place came up with x0 zero, docs/m6.md 9, step 3), the thread woken |
| `garden stop 2` on the running clicker | DONE, then its `EXITED` with `SYS_EXIT_STOPPED`; the compositor's "client cell 2 is gone" |
| `apps/counter` loaded ten times into one slot | each 3,328 to 6,279 µs to its DONE, each counting on in the heap a boot-time run made: 9 to 18; ten `EXITED` with code 0 |
| `apps/fault` loaded beside the compositor and the gateway | its record on the console, `EXITED` with the fault flag, `garden ping` answered in 285 µs after: the run went on |
| `garden input -f apps/clicker.input` against the loaded clicker | the 14 records, a record to its DONE 257 to 938 µs, the same transcript and end state as before |
| headless runs | `apps/hello` 28,896 ns per sync round trip, 31 ns per batched op; `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/typer`'s 32 keys and "Hello Garden"; `apps/rects` frames 1 and 2 `a595d1d4f6dd2afa`; `apps/slide` frames 121 and 122 `73e2fa96e5793556`; `apps/fault` its record and the run's end; `apps/ping` with `apps/pong` 106,143 ns per round trip; `apps/channel` with `apps/wait`, `apps/board` as before |
| `apps/counter` twice in one boot | both print the same value, 21 and 21, on three boots; so did the sv of the commit before this step, built apart and run on the same kernel: since M3 the two cells run at once and both read the count before either commits. M2's "consecutive values" (above) was the one-at-a-time scheduler's, and the app's comment still says so |

## 2026-11-08, K1 step 4, the key-value store's numbers

`apps/kvbench` (docs/kv.md 8, acceptance 5), each number as the cell sees
it with `CNTVCT_EL0`, the blocks from `sv`'s commit lines. Nested
virtualization under Virtualization.framework, a 4 KiB host page, four
CPUs, the store on a sparse image on APFS with full synchronization, the
kernel with `thp_anon=2M:always`. One run, in a store of its own, 10,000
entries of a 16-byte key and a 32-byte value, then 100 MiB of 4,080-byte
values, one run page each.

| Measurement | Result |
|---|---|
| 10,000 small entries put and `kv_commit`, one transaction | 1,806 µs: 180 ns per put |
| its `cell_commit` with `SYNC` | 11 ms, 1 block: the whole store fits block 0 |
| one small put and `kv_commit`, a transaction of its own | 389 µs: the first store to block 0 after a `cell_commit` reopens its window, 190 to 320 µs (M2 step 9 above); the tree work is the 180 ns |
| `cell_commit` after that one transaction, without `SYNC` | 1,616 µs, 1 block |
| `cell_commit` after one such transaction, with `SYNC` | 14 ms, 1 block |
| 1,000 small transactions, each one put and `kv_commit` | 12,508 µs: 12.5 µs each, the path of three pages copied every time, since each transaction starts a new in-place bound; the frontier moved 3,029 pages |
| `cell_commit` after the 1,000, with `SYNC` | 21 ms, 7 blocks: six of the frontier's and block 0 |
| bytes written per logical byte, the 1,000 | 7 × 2 MiB for 48,000 bytes: 306 to 1. 256 of it is the three 4 KiB pages a transaction copies; the blocks add the rest. One transaction of 1,000 puts is one block |
| `kv_get` of a present key, over 100,000 | 166 ns |
| a scan of 11,002 entries | 487 µs: 44 ns per entry |
| `kv_fork` | 434 µs and 0 pages: the time is block 0's window reopening after the `cell_commit` before it |
| 100 MiB of 4,080-byte values put and `kv_commit` | 100 ms: 3.9 µs per put, the 4 KiB copied into a fresh page; the store 58 blocks after |
| its `cell_commit` with `SYNC` | 111 ms, 53 blocks: 106 MiB hashed and written, about 1 GB/s |
| half of them deleted and `kv_commit` | 15 ms; its `cell_commit` 2 blocks, the leaves copied once each and block 0 |
| `kv_compact` with 50 MiB live | 67 ms: 58 blocks before, 84 after, 57 of them free; the 26 blocks written are the live runs, leaves and branches |
| the compaction's `cell_commit` with `SYNC` | 72 ms, 28 blocks |
| `cell_kv_close`, then `cell_space_open` and `cell_kv_open` of the 84-block store | 135 ms: the eager map of every block, 1.6 ms a block (M2 step 7 above: 1 ms a block when the pool still has the pages) |
| `kv_verify` of it | 17 ms |
| the run | 636 ms wall, 443 exits |

What to take from it: the tree is cheap and the block is the unit that
costs. A put is 180 ns in a transaction and a get 166 ns; a transaction
of its own copies its path, 12 µs and three pages, and the first store
to a block after a `cell_commit` is a 300 µs exit, so small transactions
want batching behind one `cell_commit`, which is what decision 5 of
docs/kv.md is for. A `cell_commit` is 11 ms of `fsync` plus 2 ms a block,
and a compaction copies every live page past the frontier at about
750 MB/s and then commits them all.

## 2026-11-08, M6 step 4, the inspector

`INSPECT` over sv's tables, the compositor's tree object written after
every composite, the gateway's `CELLS`, `CAPS`, `SPACES` and `TREE`, and
`garden cells`, `caps`, `spaces`, `tree` (docs/m6.md 6 and 9). Same
machine as above, headless, the cells booted by `garden boot` and loaded
over the port. The tree's round trip is from `garden`'s send to its DONE,
the records' parsing and printing after it; the compositor's write time
is the header's own, the records and the trailer.

| Measure | Result |
|---|---|
| `garden tree` with `apps/clicker` loaded: 14 nodes | 2.2 ms round trip the first time, the records' 416 bytes each; after a click at 420,220 the tree shows node 16's color changed and the pointer and focus over `cell/2/node/16`: the check acceptance 5 asked for |
| `apps/list`, 102 nodes, 30 of them visible through the group's clip | 0.7 to 1.5 ms round trip; after a wheel step the group's scroll reads 0,-120 and line 1 sits at y -58, not visible, line 31 at 542, visible; the compositor's write 656 µs for the first frame (the object's pages touched for the first time) and 22 µs after |
| `apps/inputbench`'s 1,001 nodes | 5.4 to 8.7 ms round trip; written in 260 µs, 102 pages of the object touched; with `apps/list` beside, 1,103 nodes in 10 ms, written in 93 µs on warm pages |
| the tree before the compositor's first frame | an empty header, frame 0, in 0.9 ms |
| `garden cells`, `caps 2`, `spaces` | the three cells with their states and holdings; the clicker's heap, its Channel to the compositor and its 1 MiB ring; the gateway's heap, two Channels, the System, the Input with WRITE and the 4 MiB tree object; 62 spaces, the gateway's heap open by cell 1 |
| the gateway's records one message each, before | 102 nodes in 14 ms: a header and a payload message per record, 70 µs each through sv's write; staged into messages of SYS_MSG_MAX they take 0.7 ms |
| headless runs | `apps/hello` 30,445 ns per sync round trip, 33 ns per batched op; `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/typer`'s 32 keys and "Hello Garden"; `apps/list`'s 25 scrolled messages ending at -520; `apps/rects` `a595d1d4f6dd2afa`; `apps/slide` `73e2fa96e5793556`; `apps/board` up 180 frames; without a gateway the compositor has no tree object and writes nothing |

## 2026-11-08, after K1, the default store

Every cell gets a store beside its heap (docs/kv.md 5, decision 13):
`sv` derives and creates the space at boot and the runtime maps it at the
first `cell_store()`. Same machine and image as K1 step 4; a fresh store
image.

| Run | Result |
|---|---|
| `apps/hello` | 29,404 ns per sync round trip, 31 ns batched, 1,001,035 exits: unchanged, since a cell that never asks for its store never maps it |
| `apps/notes`, boots 1 and 2 | found 0 then 1 notes, 10 blocks a commit, 60 and 51 ms wall |
| `apps/notes` with `fork=0` | `sv` forks heap and store together; the boot finds 2 notes and posts the third into the forks, 74 ms |
| `apps/notes` after it | finds 2 notes: the fork's commit touched neither original |
| `apps/kv`, `apps/counter` | unchanged |

## 2026-11-08, K2 step 4, the tree's numbers

`apps/kvtbench` (docs/kvt.md 7, acceptance 4), each number as the cell
sees it with `CNTVCT_EL0`. Same machine and image as K1 step 4: nested
virtualization under Virtualization.framework, a 4 KiB host page, four
CPUs, the store on a sparse image on APFS. One run; a plain store and a
tree at branch factor 32, 10,000 entries of a 16-byte key and a 32-byte
value each, then 1,000 more as transactions of their own.

| Measurement | Result |
|---|---|
| 10,000 entries into the map, one transaction | 1,939 µs: 194 ns a put |
| 10,000 entries into the tree, one transaction | 81,629 µs: 8.1 µs a put, 42 times the map's. The leaf's hash, its `kv_put2`, and per level two or three chunk hashes of about 1 KiB with their reads and writes |
| the tree store's `cell_commit` with `SYNC` | 16 ms, 2 blocks |
| 1,000 transactions of one put into the map | 10,099 µs: 10 µs each |
| 1,000 transactions of one put into the tree | 62,041 µs: 62 µs each, the re-chunk's map writes each copying a path in a transaction of their own |
| `kv_get` of a present key, over 100,000 | 125 ns |
| `kvt_get` of a present key, over 100,000 | 166 ns: the prefix and the header |
| `kvt_root_hash` | 1 µs: a seek and a step |
| the tree of 11,000 entries | 3 levels |
| `kvt_verify` of it | 1 ms: every leaf rehashed, every chunk recomputed |
| a diff of two forks 10 entries apart | 20 µs, 246 nodes visited of about 11,400: the ten chunks that differ and the levels above them |
| the merge of the 10 | 950 µs: 95 µs an entry, a put with its re-chunk in a transaction that also reads the clocks |
| a diff of two forks 1,000 entries apart | 52 µs, 1,278 nodes visited |
| the merge of the 1,000 | 11,731 µs: 11.7 µs an entry |
| the run | 292 ms wall, 1,211 exits |

`apps/kvt`: 1,000 entries in two orders under one clock give one root
hash; after edits on both sides the diff lists four differences visiting
270 nodes of two trees of 1,001 entries; merged both ways the roots have
one hash again, which the next boot finds, and the host's time it prints
is the Mac's to the second.

What to take from it: the tree costs the map about 8 µs a put in a
batch, almost all of it the chunk hashes, and gives a diff whose work is
the difference, 246 nodes for 10 entries in 11,000. A merge is a put per
winning entry. The map's own numbers are K1 step 4's.

## 2026-11-08, lang A6d, zero-default named construction and constants

The two forms the second app asked for (docs/lang_plan.md A6d): a named
construction whose unnamed fields are zero, and `const`, folded by the
compiler; `apps/clicker.g` rewritten with both, the protocol's numbers
under cell/scene.h's names and every node built by naming the fields that
matter. Nothing under `cell/` or `sv/` changed and nothing on a hot path
moved: the emitted C of the unchanged clicker was byte for byte the same
before the app was touched, so no timing. Same machine and image as
above: Apple M5 Max, macOS 27.2, the Garden image under
Virtualization.framework with nested virtualization, 4 KiB pages, the
memory display; `./run.sh compositor=0 input=apps/clicker.input
frames=250 _build/apps/compositor.bin _build/apps/clicker.g.bin`, one boot
before the change and two after.

| Measure | Before | After |
|---|---|---|
| `apps/clicker.g`, the file | 319 lines, 14,795 bytes | 360 lines, 16,410 bytes |
| the program, without the glyph table (`fn atlas`, 97 lines, 6,764 bytes, unchanged) | 222 lines, 8,031 bytes | 263 lines, 9,646 bytes, of which the 35 constants are 970 bytes |
| `rect`'s node | `Node { u32 (10 + i), 0, 2, 0, i32 (40 + i % 4 * 160), i32 (60 + i / 4 * 120), 120, 80, (if on[i] then 0xFF40C080 else 0xFF505860), 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, fix 32 byte }` | `Node { id = FIRST_RECT + u32 i, kind = NODE_RECT, x = i32 (40 + i % 4 * 160), y = i32 (60 + i / 4 * 120), w = 120, h = 80, color = (if on[i] then ON else OFF), flags = NODE_INPUT }` |
| the transcript: 14 pointer and 2 key messages and the summary line | | the same lines word for word on both boots; a message's `t` is the script's time plus the boot's start of `sv` (346 and 354 ms), as before |
| the font resource | `45c95ab2b1a3d2f4` | `45c95ab2b1a3d2f4` |
| frame 200 | `dc8f576116b3719d` | `dc8f576116b3719d` on both boots |
| the nine states the frames pass through | | the same nine hashes in the same order on both boots; 14 and 4 of 242 frames differ from the boot before by a state beginning a frame earlier or later, as A6c measured between boots |
| exits, `sv`'s count of the cell's doorbells | 674 | 674 on both boots |
| the image, `apps/clicker.g.bin` | 120,296 bytes | 120,200 bytes |
| `lang/test.sh` | 148 passed | 157 passed: `build_zero.g`, `err_zero.g`, `build_const.g`, `err_const.g`, `err_keyword.g`, the doc examples |

The program grew by the 35 lines that name the protocol, which the C
clicker takes from cell/scene.h, and by a statement that passed 100
columns once a literal became a name; each construction is about as long
as before, since a field's name stands where a zero stood, and says what
each number is. The exit count was the one number that moved on the way:
a first draft began every `print` with the string constant `CLICKER` in
place of the literal's first nine bytes, and `print` writes each
argument with a `WRITE` of its own, so the 16 message lines cost 16 more
doorbells (690); the constant stays where the prefix was an argument
already, the summary line, and the two message prints keep their one
literal each.

## 2026-11-08, K3 step 4, the sync's numbers

`apps/kvsyncbench` (docs/kvts.md 7, acceptance 4), each number as the
puller's cell sees it with `CNTVCT_EL0`, from its first frame out to the
last one in and the pull's commit. Same machine and image as K1 step 4:
nested virtualization under Virtualization.framework, a 4 KiB host page,
four CPUs, the store on a sparse image on APFS. A tree at branch factor
32 of entries with a 6-byte key and a 32-byte value: 10,000 written and
pulled as a snapshot by an empty peer, then 10 more and a pull, then
1,000 more and a pull. Two cells in one Garden over the boot Channel
(`./run.sh fork=1 _build/apps/kvsyncbench.bin _build/apps/kvsyncbench.bin`),
then two Gardens on the Mac through `garden link`, each a `vzrun` with a
gateway and the bench, the bytes crossing two console ports, two Unix
sockets and `garden`'s copy loop. One run each.

| Pull | Over the boot Channel | Through `garden link` |
|---|---|---|
| the snapshot of 10,000 entries | 2 frames and 850,100 bytes in, 2 frames and 68 bytes out, 2 round trips, 153,805 µs | the same frames and bytes, 163,443 µs |
| 10 entries apart | 6 frames and 9,357 bytes in, 7 frames and 132 bytes out, 7 round trips, 1,041 µs | 5 frames and 6,340 bytes in, 6 and 124 out, 6 round trips, 1,524 µs |
| 1,000 entries apart | 45 frames and 96,345 bytes in, 46 frames and 824 bytes out, 46 round trips, 25,216 µs | 42 frames and 93,224 bytes in, 43 and 780 out, 43 round trips, 28,638 µs |
| the link's own count | | 949,720 bytes one way, 1,028 the other, 198 ms from the connection to both cells' exits |
| the instances | one boot, two cells | each `garden boot` up in about 230 ms; the bench cells 447 and 211 ms wall |

The two columns differ in frames because the two runs are two trees:
the chunk boundaries follow the hash key, which is the store's, so the
same entries chunk differently in `_build/store.img` and in `a`'s store,
and the frames follow the chunks that differ.

What to take from it: a pull's work is the difference. Ten entries in
10,000 cost 6 frames and 9 KB, a thousand 45 frames and 96 KB, each
frame a round trip since one request is outstanding at a time
(docs/kvts.md decision 8). The snapshot's 154 ms are mostly the puller's
10,000 tree puts (K2 step 4: 8 µs each) and the 210 messages of
`SYS_MSG_MAX` that carry 850 KB; the link adds about 10 ms to it and
about 80 µs to each round trip of the small pulls. A port, a socket and a
copy loop between two Gardens cost the sync a tenth; the engine is the
same code on both sides of the link as beside itself.

## 2026-11-09, lang A6e, print builds one buffer and writes it once

`print` evaluates its arguments, then the prelude's printers format them
into one page of static data and one `write` empties it (docs/lang_plan.md
A6e), where A6d's `print` wrote each argument, and a sign before its
digits, with a `WRITE` of its own; a `print` of literals alone is one
`write` of their joined literal. Nothing under `cell/` or `sv/` changed,
so `apps/hello.c` is the control, booted on the same image between the
after boots. Same machine and image as above: Apple M5 Max, macOS 27.2,
the Garden image under Virtualization.framework with nested
virtualization, 4 KiB pages, the memory display; each app alone in its
boot, the clicker beside the compositor with `./run.sh compositor=0
input=apps/clicker.input frames=250 _build/apps/compositor.bin
_build/apps/clicker.g.bin`; two boots before and two after for hello and
the clicker, one each for the rest.

| Measure | Before | After |
|---|---|---|
| `apps/hello.g`, exits | 1,001,035 on both boots | 1,001,011 on both boots: the two report lines and the frequency line are 3 `WRITE`s for 27 |
| `apps/hello.g`, sync, ns per round trip | 29,111 and 30,773 | 28,955 and 29,094 |
| `apps/hello.g`, batched, ns per op | 31 and 35 | 31 and 31 |
| `apps/hello.c`, between the after boots | | 28,685 ns sync, 31 ns batched, 1,001,035 exits: within the spread above, as the ring path is unchanged |
| `apps/pingpong.g`, exits | 16 | 5 |
| `apps/fetch.g`, exits | 14 | 6 |
| `apps/actors.g`, exits | 12 | 9 |
| the clicker, exits, `sv`'s count of the cell's doorbells | 674 on both boots | 530 on both boots |
| the clicker's transcript, 14 pointer and 2 key messages and the summary line | | the same lines word for word on both boots; a message's `t` is the script's time plus the boot's start of `sv` (354 ms before, 362 and 358 ms after), as before |
| the font resource | `45c95ab2b1a3d2f4` | `45c95ab2b1a3d2f4` |
| frame 200 | `dc8f576116b3719d` | `dc8f576116b3719d` on both boots |
| the nine states the frames pass through | | the same nine hashes in the same order on both boots; 9 and 12 of 242 frames differ from the boot before by a state beginning a frame earlier or later, 17 between the two after boots, as A6c and A6d measured between boots |
| `lang/test/build_print.g` on the image, exits | 80 under A6d's compiler, its lines interleaved (`main: got producer: sending`) | 12: nine doorbells for its ten `print`s (the 4,207-byte line is two `WRITE`s, the two prints of literals alone one pushed run), the `EXIT`, and the two of every cell's start (`fn main = { exit 0; };` costs 3) |
| the images, `hello.g.bin`, `clicker.g.bin`, `pingpong.g.bin`, `fetch.g.bin`, `actors.g.bin` | 103,344, 132,680, 112,288, 112,528, 112,224 bytes | 103,296, 132,504, 112,336, 112,592, 112,272 bytes; the page of buffer is `.bss`, which the image does not carry |
| `lang/test.sh` | 157 passed | 160 passed: `build_print.g`, `err_arity.g`'s print line, the doc examples |

The clicker's 16 message lines and its summary cost 41 doorbells where
they cost about 185: a pointer line is two `print`s, three with a button,
each one `WRITE`, where each argument was one, eight for the line's head
alone; the rest of the count is the 240 presents and about one `WAIT`
per frame, as A6c measured. Hello's lines went from 27 doorbells to 3
in a count of a million, and its timing is the control's: the sync and
batched numbers sit where the C hello's do on the same boots, since the
ring code did not move. The coroutine apps lose most of their count:
`pingpong`'s two lines were 13 `WRITE`s and are 2. The clicker's `t`
times moved by the boot's start of `sv`, as they do between any two
boots; the frames that differ between boots are the one-or-two-frame
shifts of a state's start that every pair of boots has shown.

## 2026-11-09, K4 step 5, the replicator's numbers

docs/kvr.md 8, acceptance 6. Same machine and image as K1 step 4: nested
virtualization under Virtualization.framework, a 4 KiB host page, four
CPUs, each Garden's store on a sparse image on APFS. The snapshot and
`REVISION` numbers are `apps/revision` beside `apps/revreader` in one
Garden: the snapshot's as the reader's cell sees it with `CNTVCT_EL0`,
the `REVISION`'s by the host's clock, since the two cells' counters are
not one clock. The pulls are
two Gardens, each a `vzrun` with a gateway, `apps/replicator` and
`apps/kvrbench`, linked by `garden link`; the replicator times a pull
from its OPEN to the store's commit, or to the last ACK through the
owner's runtime, and the time from a commit to the other side's notice
is the host clock on both consoles. One run each.

| Measurement | Result |
|---|---|
| a snapshot mapping of 1 block | 1,033 µs: a 2 MiB read from the image into a pool unit of its own |
| a snapshot mapping of 32 blocks | 79,178 µs: 2.5 ms a block |
| `REVISION` after a commit of about 260 KiB | 4,536 and 5,459 µs on average over nine in two runs, by the host's clock, from the commit's call: the revision's blocks written, then the event; 3.3 ms with one dirty block, 12 ms with several. (The first figure here, 2,588 µs, was two cells' counters subtracted, which are not one clock; corrected 2026-11-09 under K5 step 1. The apps then summed nine delays and divided by ten, printing 4,082 and 4,913; rescaled 2026-11-09 under K5 step 2) |
| a direct pull, 1,000 entries apart, in a tree of 2,000 | 37 frames and 97,300 bytes to the puller, 36,452 µs from OPEN to the commit; the other way 47 frames, 96,815 bytes, 32,234 µs |
| a direct pull, 10 apart, in a tree of 2,010 | 6 frames and 16,079 bytes, 7,843 µs; the other way 4 frames, 9,688 bytes, 19,257 µs |
| a pull through the owner's runtime, 1,000 apart, in a tree of 4,020 | 43 frames and 113,227 bytes, 33,419 µs from OPEN to the last ACK; the other way 34 frames, 105,567 bytes, 40,924 µs |
| a pull through the owner's runtime, 10 apart | 5 frames and 7,177 bytes, 19,418 µs |
| a commit on one Garden to the program's notice on the other, linked | 29,004 µs: the REVISION, the hint, the round, the pull through the runtime, the owner's commit and its ACK |
| an idle pull in a round (the roots equal) | 1 frame and 88 bytes each way, about 13 ms from OPEN to the end, four snapshot mappings of it |
| the link's bytes, 1,000 apart | 97,884 one way and 98,639 the other over the round |

What to take from it: the owner path costs about what the direct path
costs, since the leaves travel once more, through the Memory object, and
the owner's merge transaction is the puller's writer moved to another
cell. A session's fixed cost is its snapshots, a millisecond per block on
each side, which is where an idle pull's 13 ms go and what a smaller
snapshot, of the meta page and the chunks that differ, would cut. Every
commit of a watched space costs the replicator a snapshot of the whole
store to read the root, 2 MiB a block, which a root hash in the meta
page would make free. A change crosses two Gardens and reaches a running
program in under 30 ms.

## 2026-11-08, M6 step 5, garden mcp

`garden mcp`, the Model Context Protocol over stdio (docs/m6.md 7 and 9):
the subcommands as tools, sent over one connection the server holds to
each instance. Same machine as above, headless, `apps/compositor` and
`apps/gateway` booted through the server, the rest loaded over the port.
A tool's round trip is from the client's request line to its response
line, measured by a Python client over the two pipes, the server's JSON
and the client's parsing included; "as a process" is the subcommand run
from a shell, its start, connect and request.

| Measure | Result |
|---|---|
| `garden_boot` of the compositor and the gateway | 233 to 274 ms to the first pong, as `garden boot` |
| `garden_load` of `apps/clicker` as a client | 4.9 to 5.5 ms to its DONE; its first frame 7.7 to 11.5 ms after that, frame 1 of the compositor's, found by reading the tree every 2 ms; `apps/list` 10.2 to 13.6 ms to its first frame |
| `garden_cells`, 1,000 calls | min 135, median 173, max 892 µs |
| `garden_input` of one move, 1,000 calls; of a click's three records, 200 | median 181 µs; median 186 µs |
| `garden_caps` of the gateway, 200 calls | median 183 µs |
| `garden_tree`, the clicker's 14 nodes, 200 calls | median 214, max 353 µs; the port's own round trip 168 µs of it |
| `garden_tree`, 116 nodes (`apps/list` beside the clicker), 200 calls | median 817, max 1,284 µs: 48 KiB of records over the port in 620 to 915 µs, then 10 KiB of text to the client |
| `garden_console` of 20 lines, 200 calls | median 404 µs: the console file read whole and split |
| the server's own JSON-RPC `ping`, 1,000 | median 11 µs: the two pipes and Foundation's JSON |
| `tools/list`, 200 | median 83 µs for the eleven tools' schemas |
| `garden cells`, `ping` and `tree` as a process each, 100 of each | 3.5 to 3.6 ms median: the process's start and the connect; the request is the rest |
| `garden ping -c 1000` on the same boot | min 64, mean 74, max 160 µs |
| `garden_halt` | 110 ms to vzrun's end. Before `alive()` reaped the child it ran into its 10 s timeout every time: the VM was off within 0.1 s, and vzrun a zombie of the server's |
| acceptance 7 by hand, 20 JSON-RPC lines | boot; the clicker loaded as a client, its first frame 9.6 ms later; `move 420 220`, `down left`, `up left`; the tree with `cell/2/node/16` in `ff40c080` and the pointer and the focus over it; the clicker's end as a notification; halt. A faulted cell is a notification at `error`, a refused input or stop an `isError` result, a missing instance or a bad instance name the same |
| a Python client reading the pipe unbuffered | 4.3 ms for the 116-node tree and 1.7 ms for `tools/list`: a read syscall per byte, the client's cost, not the server's. Buffered, the numbers above |
| headless runs | `apps/hello` 30,098 ns per sync round trip, 31 ns per batched op; `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/typer`'s 32 keys and "Hello Garden"; `apps/list`'s 25 scrolled messages ending at -520; `apps/rects` `a595d1d4f6dd2afa`; `apps/slide` `73e2fa96e5793556`; `apps/fault` its record and the run's end; `apps/board` up 181 frames |

## 2026-11-08, M6 step 6, the numbers of acceptance 6

What docs/m6.md 8, item 6, asked for and steps 1 to 5 had not measured
(docs/m6.md 9). Same machine as above, headless, `apps/compositor` and
`apps/gateway` booted by `garden boot`, the rest loaded over the port.
The ping's round trip is in M6 steps 1 and 5 above (min 64 to 102, mean
74 to 116 µs), the load to its first frame in M6 step 5 (7.7 to 11.5 ms
for the clicker's 76 KiB). `INSPECT`'s time is the gateway's, around its
hcall, printed on its halt line.

| Measure | Result |
|---|---|
| a record from `garden` to the cell's reading of its message: `apps/inputbench` loaded as a client, its script replayed by `garden input -f apps/inputbench.input`, idle | from `sv`'s stamp, the record's arrival at `INPUT_WRITE`: 12 rects min 182, mean 294, max 468 µs over 61; 1,000 rects min 135, mean 420, max 679 over 131. `garden`'s send to its DONE for the same records min 207, mean 425, max 803 µs; the send to the stamp is the port one way, half a ping, about 40 µs of that |
| the same with two `apps/hello` busy beside | 12 rects min 115, mean 151, max 219; 1,000 rects min 126, mean 229, max 319; the send to DONE min 157, mean 212, max 352 µs. Busy is faster, as M5 step 5 found: an idle host wakes a sleeping vCPU slowly |
| a click to the frame that shows it, the same runs | mean 9.6 ms idle, 9.3 busy: the vblank's wait, as the scripted run's (M5 step 5) |
| the tree's write per frame, 13 nodes (`apps/inputbench`'s first phase) | 740 to 875 µs for the compositor's first frame, the object's pages touched; 6 µs on the frames after |
| 1,001 nodes (its second phase, by a click and a key over the port) | 190 µs; `garden tree` 4.9 to 5.1 ms through the port, 416 KiB of records |
| 6,006 nodes: six inputbench clients in their second phase, the most six client slots hold | 1,134 to 1,374 µs the first frame at that size, 610 pages touched; 369 to 375 µs on the frames after; `garden tree` 26 to 46 ms through the port, 2.4 MiB of records. `SCENE_TREE_NODES_MAX` is 8,192, which no app there is reaches |
| `INSPECT`'s cost as the gateway pays it, 300 calls: 100 each of CELLS over 8 slots, CAPS of the gateway, SPACES of the store | min 33 to 34, mean 38 to 40, max 77 to 97 µs on two boots; the sync exit and its return are 30 µs of it (`apps/hello` above), the records the rest |
| headless runs | `apps/hello` 29,580 ns per sync round trip, 31 ns per batched op; `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/typer`'s 32 keys and "Hello Garden"; `apps/rects` `a595d1d4f6dd2afa`; `apps/fault` its record and the run's end |

## 2026-11-09, M6 step 5, the run from Claude Code

Acceptance 7 from a Claude Code session with `garden mcp` added, by the
person at the keyboard; then what it found fixed, and the same run again
through the server at an agent's pace. Same machine as above.

| Measure | Result |
|---|---|
| Claude Code's own run, headless | `garden_boot` in 271 ms, the pong in 131 µs; `apps/clicker` loaded as a client, and the agent's next call came after the clicker's four seconds: a tree with one tile and no nodes, and the agent read the source to learn why. The instructions now say which apps stay |
| an agent's pace through the server: `apps/inputbench`, five seconds between calls | boot 243 ms; the load's first frame 7.4 ms after it; a click at 20,20; the tree with `cell/2/node/100` in `ff40c080` and the focus on it |
| a display boot through the server, `display: true` | up in 308 ms; the clicker's first frame 7.3 ms after its load; 222 frames presented of 266 ticks at 120 Hz over 2.0 s |
| a client that dies inside a record | before: the gateway waited for the rest and took every later byte for it, `HALT` included, until a reboot; after, with `vzrun` forwarding whole records: `garden cells` and 100 pongs (min 87, mean 115, max 206 µs) answered right after a partial LOAD and an unread PING were left behind, and `garden test` after an oversize record cut short got its three refusals and a pong in 79 µs, the gateway counting the padded one as a fourth |
| a held socket | before: a second `garden` blocked without a word, in a write of a 78 KiB image into a connection vzrun had queued; after: "another garden holds it" in two seconds |
| headless runs | `apps/hello` 31,286 ns per sync round trip, 33 ns per batched op; `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/rects` `a595d1d4f6dd2afa`; `apps/typer`'s 32 keys and "Hello Garden"; `apps/fault` its record and the run's end |

## 2026-11-09, M6 step 5, the window by default

`garden boot` with a window in the front by default, `background=1` and
`offscreen=1`, and `vzrun` launched through `open` as an app bundle so
that macOS lets it take the front. Same machine as above; the Mac was
busy with other work during the runs.

| Measure | Result |
|---|---|
| `vzrun` spawned by `garden`, `display=1`, with iTerm2 in front | `activate(ignoringOtherApps:)` refused: iTerm2 stayed in front on two boots; the window was behind it. macOS 14 and later let a process take the front only when the user launched it or the application in front yields |
| the same through `open -a _build/vzrun.app` | "Garden" in front 2 s after the launch; the application that had been in front was back in front after the halt, on three boots |
| `garden boot` by default, the window in front | up in 355 and 503 ms, the pong in 184 and 244 µs; the display link ran 150 ticks at 120 Hz during the boot and the halt |
| `garden boot background=1` | up in 363 and 415 ms; the application in front unchanged; the window there, 146 ticks at 120 Hz |
| `garden boot offscreen=1` | up in 279 and 318 ms; `sv: display: memory` |
| `garden_boot` through the server, the parameters | a missing `gateway` and a negative one refused as invalid params in under 120 µs; `offscreen` with `background` an `isError` result; `{compositor: 0, gateway: 1, offscreen: true}` up in 350 ms, `apps/inputbench` loaded with its first frame 14.7 ms after, a click, the tree with the pointer and the focus on `cell/2/node/101`, the halt in 56 ms |
| headless runs | `apps/hello` 34,661 ns per sync round trip, 36 ns per batched op (nothing in `sv` or the cell runtime changed; the host was busy); `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/rects` `a595d1d4f6dd2afa`; `apps/typer`'s 32 keys and "Hello Garden"; `apps/fault` its record and the run's end; `garden test`'s three refusals and a pong in 134 µs |

## 2026-11-09, M6 step 5, the incognito boot

`incognito=1`: the store on an APFS clone of `_build/store.img` that
`vzrun` makes with `clonefile`, attaches, and unlinks once the VM holds
it open, so that a run's commits never reach the image. Apple M5 Max,
macOS 27.2, the Garden image under Virtualization.framework with nested
virtualization, 4 KiB host pages; headless unless said.

| Measure | Result |
|---|---|
| `clonefile` of the store image (17,181,966,336 bytes apparent, 68 MB on disk) | 135, 146 and 231 µs on three clones; the clone 68 MB by `du`, shared with the image, no block copied |
| the clone unlinked right after the attachment is made | refused by the VM's start: "The storage device attachment is invalid"; the start checks the path, so the unlink waits for the start's completion |
| `./run.sh incognito=1 _build/apps/counter.bin` twice | both boots at generation 9, both `counter: 1 at generation 10` (committed to the clone); the image's mtime unchanged, no `_build/store.img.<pid>` left |
| then `./run.sh _build/apps/counter.bin`, then incognito again | the plain run committed generation 10 to the image (its mtime moved); the incognito run after it started at 10 and printed `counter: 2 at generation 11`, the image at 10 still |
| `garden boot incognito=1 offscreen=1` with the desktop, `garden load apps/counter`, halt, twice | up in 284 and 320 ms, pongs in 139 and 95 µs; `counter: 2 at generation 11` on both; the image unchanged (an offscreen boot without the clone was 279 and 318 ms above: the clone costs nothing a boot can see) |
| two incognito instances side by side, `-n a` and `-n b`, the counter loaded into each | up in 292 and 295 ms; both answer pings (142 and 202 µs mean of 3) while the other runs; both committed `counter: 2 at generation 11` on clones of their own; both halted; the image unchanged |
| `garden_boot` through the server, `{compositor: 0, gateway: 1, offscreen: true, incognito: true}` | up in 291 ms, pong in 145 µs; `garden_load` of `apps/counter` with `wait: 2` ended in 24 ms with its exit 0 and `counter: 2 at generation 11`; the halt in 115 ms; the image unchanged |
| `garden boot incognito=1 background=1`, a window | up in 359 ms, the application in front unchanged, halted after 3 s; no clone left |
| a failure after the clone (`agent=` on a path that cannot be listened on) | `vzrun` ended with its message and the clone was gone with it, as `fail` removes it |
| refusals | `garden boot incognito=0` refused as `incognito=1 or nothing`; `vzrun incognito=1` without `disk=` refused as `incognito=1 needs disk=` |
| headless runs, the real store | `apps/hello` 30,146 ns per sync round trip, 33 ns per batched op (nothing in `sv` or the cell runtime changed); `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/rects` `a595d1d4f6dd2afa`; `apps/typer`'s 32 keys and "Hello Garden"; `apps/fault` its record and the run's end; `garden test`'s three refusals and a pong in 112 µs |

## 2026-11-09, M6 step 3 follow-up, any cell beside the gateway

`sv` wired the boot Channel of docs/m1.md between cells 0 and 1 whenever
there was no compositor, and so overwrote the gateway's boot capability
with the Channel's end when the gateway was one of them: the gateway's
first event, the AGENT message on the endpoint `sv` had given it, was
then "a message on an endpoint the gateway does not hold" and it ended
before the other cell had done anything. Now the Channel is not wired
when cell 0 or 1 is the gateway, and `cell_set_boot_cap` dies on a
second boot capability. Same machine as above; headless, incognito.

| Measure | Result |
|---|---|
| `garden boot gateway=1 apps/counter apps/gateway` before | the gateway `FAILED` at 20 ms, `sv: all cells exited`, the boot refused as "vzrun exited before the gateway answered" |
| the same after | up in 321 ms, pong in 155 µs; no boot channel line; the gateway held its three objects; `counter: 2 at generation 11`; the counter's `EXITED` arrived during the boot; halted |
| `gateway=2 apps/ping apps/pong apps/gateway` | the boot Channel wired between 0 and 1 as before; 1,000 round trips in 100 ms, both ok, under the gateway; halted |
| `./run.sh apps/ping apps/pong`, no gateway | unchanged: the Channel, 1,000 round trips in 101 ms |
| `garden_boot {images: [counter, gateway], gateway: 1}` through the server | up in 294 ms, pong in 137 µs, the counter's line in the console, the halt in 108 ms |
| the assertion under slot reuse and a client | the desktop, `apps/counter` loaded twice into slot 2 (2 at 11, then 3 at 12 on the clone), then `apps/clicker` as a client in the same slot with its first frame 9.3 ms after the load: no assertion fired, since the boot state is rewritten before any capability on both the create and the restart paths |
| headless runs, the real store | `apps/hello` 39,455 ns per sync round trip (the host busy; nothing on the ring path changed), 34 ns per batched op; `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/rects` `a595d1d4f6dd2afa`; `apps/typer`'s 32 keys and "Hello Garden"; `apps/fault` its record and the run's end; `garden test`'s three refusals and a pong in 68 µs |

## 2026-11-09, M6 step 5, the agent's instances go with the agent

A Claude Code run on 2026-11-09 left its instance up after the CLI had
quit, since `garden mcp` exited on stdin's end and left the instances
alone by design. Now the server halts the instances it booted when its
client closes stdin or the host sends SIGTERM, SIGHUP or SIGINT (a
`sigaction` without `SA_RESTART`, so the poll returns and the loop ends
the server between requests). Same machine as above; offscreen,
incognito.

| Measure | Result |
|---|---|
| stdin closed after a `garden_boot` | the instance halted and the server gone 108 ms after the close; `sv: halt` in the console; no pid file |
| SIGTERM, then SIGHUP, after a `garden_boot` | 111 and 109 ms to the same end |
| an instance booted by `garden boot`, the server only pinged it | the server gone at once on stdin's close; the instance still answered a ping, halted by hand after |
| `garden_boot` then `garden_halt`, then stdin closed | the server gone in 2 ms: a halted instance is not halted again |

## 2026-11-09, M6 step 5, what the agent is told about apps

The same Claude Code run, asked to start an app with a GUI, wrote one in
C instead of picking an existing one, since the server's instructions
named `apps/<name>.c` and no app. Now `garden_apps` lists the apps and
the instructions say a new app is written in the app language. Same
machine as above.

| Measure | Result |
|---|---|
| `garden_apps` through the server | 46 apps (36 in C, 10 in the language), one line each with the header's first sentence and the image's size, in 6.7 ms; `apps/clicker.c` reads "a client that takes input (docs/m5.md 6)", `apps/clicker.g` "the twin of apps/clicker.c (docs/m5.md 6), the second app in the language" |
| the headers whose first sentence runs past 240 characters (`apps/actors.g`, `apps/cogrow.g`, `apps/grow.g`, `apps/hello.g`, `apps/pingpong.g`, `apps/tree.g`) | cut at 240, mid-sentence |

## 2026-11-09, M6 step 5, the one-app build

`./build.sh apps/<name>.c` (or `.g`) builds that image through the full
build's own compile and link steps and nothing else, and `garden_build`
runs it for an agent (AGENTS.md 4, docs/m6.md 7). Same machine as above
(Apple M5 Max, macOS 27.2), the Mac shared with other sessions' builds;
the kernel built. A build from a shell is timed around the process by a
Python loop, five runs; through the server from the request line to the
response line. `garden load` reads the image from `_build/apps/` on the
Mac (tools/garden/port.swift, `load`) and a boot on the share does the
same, so the one-app build is all a load or a reboot needs; only the
shipped form without a share reads the initramfs.

| Measure | Result |
|---|---|
| `./build.sh`, the whole build, the kernel present, nothing Swift to rebuild | 37.8 s (user 18.0, sys 17.8): the language's 148 tests, the store's, the formatter, the runtime, 45 images, `sv`, the initramfs; 41.2 s with `garden`'s `swiftc` in it, 43.7 s with `vzrun`'s too |
| `./build.sh apps/hello.c` | 134 to 158 ms: the check that nothing under `cell/` or `lib/` is newer than the first runtime object, the compile, the link, `nm` and `objcopy` |
| `./build.sh apps/hello.g` | 208 to 255 ms: `lang build` first, after the same check on `lang/` against `_build/lang` |
| `./build.sh apps/clicker.c` | 147 to 177 ms |
| the images against the full build's | `hello.bin` and `hello.g.bin` the same byte for byte (md5) |
| `garden_build` of `apps/clicker.c` through the server, the child's end from `Process.waitUntilExit` | 223 to 231 ms, the same run from a shell beside it 158 to 177 ms: the script's output was at EOF 160 ms after the spawn and `waitUntilExit` returned 65 ms after that |
| the same, the end from `terminationHandler` | 147 to 152 ms, the shell's 148 to 151 ms beside it; the handler fired 19 to 25 µs after EOF. That is the server's way: `apps/hello.c` through the server as built, 143 to 145 ms, the shell's 143 to 146 |
| `garden_build` of `apps/hello.c` and `apps/hello.g`, before the change | 210 to 215 ms; 302 to 334 ms |
| a source with three errors, `apps/zz_broken.c`, untracked | `isError` in 127 ms; the text `build.sh apps/zz_broken.c exited 1:`, then clang's three errors with their carets |
| refusals | `apps/nosuch.c` "no such file" in 76 ms; `sv/main.c` "not apps/<name>.c or apps/<name>.g" in 86 ms; no `app` is invalid params in 0.1 ms; two sources the usage line; `cell/sys.h` touched: "changed after _build/obj/cell/font.o was built: run ./build.sh"; `lang/call.c` touched: the same for `apps/hello.g`, while `apps/hello.c` builds; the first runtime object missing: "no _build/obj/cell/font.o: run ./build.sh first"; another one missing is clang's own "no such file" |
| acceptance 7 with the build in it, offscreen and incognito | `garden_boot` up in 386 ms, the pong in 200 µs; `garden_build` of `apps/clicker.c` 226 ms; `garden_load` of its image as a client: DONE in 5.0 ms, its first frame 9.7 ms after; `garden_cells` the three cells in 0.8 ms; `garden_halt` in 111 ms |
| headless runs | `apps/clicker` from the one-app build, then the script: frame 200 `dc8f576116b3719d`, 14 pointer and 2 key messages, on: 16; `apps/hello` 30,522 ns per sync round trip, 32 ns per batched op (nothing in `sv` or the cell runtime changed) |

Landed on the branch after the listing and the exit, as 41e8eb8, with
the four files' conflicts resolved by hand (both texts kept): the
one-app build of `apps/counter.c` 144 to 148 ms and of `apps/hello.g`
232 to 236 ms from a shell, three runs each; `garden_build` of
`apps/tally.c` through the server 150 ms, then on an instance of its
own `garden_boot` up in 299 ms, `garden_load` of that image as a client
with its first frame 9.7 ms after, `garden_halt` in 106 ms; the server's
instructions name `garden_apps`, the language and `garden_build` in
that order. Headless runs: `apps/hello` 31,217 ns per sync round trip,
33 ns per batched op; `apps/clicker`'s script frame 200
`dc8f576116b3719d`; `apps/rects` `a595d1d4f6dd2afa`; `apps/typer`'s 32
keys and "Hello Garden"; `apps/fault` its record; `garden test`'s three
refusals and a pong in 66 µs.

## 2026-11-09, the branch rebased on main: K3's link through the split garden

The M6 step 5 branch, twelve commits, rebased on main at 3f04f7b, which
had K3 to K5 and the formatter first in the build. Main's `garden link`,
`peer=` and the per-instance store moved into the branch's split of the
tool (port.swift, main.swift); `vzrun`'s port bridge keeps main's `holds`
for the peer port and the branch's record framing for the agent port
only. Found on the way: the branch's `connectPath` makes a socket
non-blocking for `sendRecord`'s polled writes, which main's `link` never
had, so the relay threads took EAGAIN for the end of the stream and the
link moved 16 bytes each way; the link's peer sockets now block. Same
machine as above; offscreen.

| Measure | Result |
|---|---|
| `garden link -w 2 a b`, two `apps/kvsync` on stores of their own | 1,088 bytes one way, 875 the other; `one root hash 9b9228c0fbef1f23 over 12 entries` on both |
| `garden link a b`, until a cell of each has exited | both kvsync cells' `EXITED` through the held agent sockets, 1,514 and 1,301 bytes, 30 ms; one root hash on both |
| `garden link -w 4 a b`, two replicators with a journal each | 732 and 866 bytes; each journal's two entries in the other's store, `4 entries` on both |
| a Python relay in place of `garden link`, before the fix | the whole sync in 5 ms: the fault was the link's, not the port's |
| the branch's own paths after the rebase | `garden_apps`, `garden_build` of `apps/tally.c` in 151 ms, an incognito boot on a named instance's store, the load with its first frame 9.9 ms after, the halt; the server's exit; a background window with the application in front unchanged; `apps/hello` 30,657 ns per sync round trip, 33 ns per batched op, `apps/clicker` `dc8f576116b3719d`, `apps/rects` `a595d1d4f6dd2afa`, typer, fault, `garden test` |

## 2026-11-09, K5 step 1, format version 2 with whole revisions

`apps/bench` (docs/m2.md 7) on the head of K5 step 1, where a whole
revision is hashed by the page, 512 hashes of 4 KiB, and its name is the
hash of those; on an Apple M5 Max, macOS 27.2, the Garden image nested
under Virtualization.framework, a 4 KiB host page, four CPUs, the store a
fresh sparse image on APFS. One run; the base's numbers beside it are the
review's, `apps/bench` on `86732e1` and on the head alternating on the
same machine, two and three runs.

| Measurement | K5 step 1, one run | the base, two runs | the head `a0e5245`, three runs |
|---|---|---|---|
| `COMMIT` of 32 blocks without `SYNC` | 51,985 µs | 46.8, 50.3 ms | 52.6, 49.5, 50.3 ms |
| `COMMIT` of 32 blocks with `SYNC` | 68,807 µs | 65.2, 69.7 ms | 69.8, 82.8, 67.6 ms |
| `COMMIT` of 1 block without `SYNC` | 1,654 µs | 1.70, 1.88 ms | 1.68, 1.50, 1.49 ms |
| its flush | 9,633 µs | | |
| `COMMIT` of 1 block with `SYNC` | 10,815 µs | | |
| `SPACE_MAP` of 32 blocks without revisions | 22,472 µs | | |
| fill 512 MiB, a space | 246,223 µs | | |
| a flush alone, the table changed | 12,285 µs | | |

What to take from it: hashing by the page costs nothing measurable over
hashing the block whole; the two columns of the review differ by less
than the runs of one column do. The revision's name changed, the work
did not. The gains of K5 come with the deltas of step 2 and the shadow
of step 3, measured there against these.

## 2026-11-09, K5 steps 2 to 4, page revisions before and after

docs/revisions.md 7, acceptance 3. Apple M5 Max, macOS 27.2, the Garden
image nested under Virtualization.framework, a 4 KiB host page, four
CPUs, the store a fresh sparse image on APFS. "Before" is the merge base
`7dfa4db` (K5 step 1: version 2 with whole revisions hashed by the page,
which cost what M2's did, the table above), built in a worktree of its
own and run the same day, with K2's and K4's numbers where the base has
none; "after" is the head of step 3 with its review's fixes, `1391ab2`.
Each cell's number is as the cell sees it with `CNTVCT_EL0`; the commit
line's and the `REVISION`'s are the host's clock. One run before, one or
two after.

| Measurement | Before | After |
|---|---|---|
| a commit of one page in a block, bytes written | 2,097,152: the whole revision | 24,576: the page, the head and the four slots of hashes, in one write |
| the same in time: `apps/bench`'s `COMMIT` of 1 block without `SYNC` | 1,615 µs (1,490 to 1,880 over K5 step 1's runs; 1,164 at step 2's head) | 388 to 422 µs, two runs; the store's own part about 200 µs by the commit line |
| `apps/pages`'s thousand one-page commits, the flushes among them | no such app at the base: a whole revision a commit | 1,541 to 1,603 µs each |
| `apps/kvtbench`: 1,000 transactions of one put into the tree | 113 µs each (K2 step 4 had 62) | 95 µs each: in the cell's memory, which K5 does not touch |
| the tree store's `cell_commit` with `SYNC`, 2 blocks | 13 ms (K2: 16) | 12 ms: 546 pages in 1,663 µs by the line, the rest the flush |
| `REVISION` after a commit, `apps/revision` with `apps/revreader`, over nine | 4,536 and 5,459 µs (K4 step 5) | 818 µs |
| a commit on one Garden to the program's notice on the other, linked, `apps/kvrbench` loaded into each while linked | 29,004 µs (K4 step 5) | 30,035 µs for a commit on the leader's side; 53,430 µs on the follower's, whose hint waits for the leader's round; the pulls through the runtime 39,533 and 45,906 µs from OPEN to the last ACK (K4: 33,419 and 40,924) |
| `apps/bench`: `COMMIT` of 32 blocks without `SYNC` | 49,038 µs | 50,356 and 51,177 µs |
| `COMMIT` of 32 blocks with `SYNC` | 68,056 µs | 69,060 and 73,601 µs |
| fill 64 MiB, a space: 32 first stores, each with the shadow's copy | 27,085 µs | 43,849 to 68,336 µs: the copies onto units the host faults in |
| first store to each of 32 blocks after a commit | 8,974 µs | 10,479 to 11,234 µs: the shadow's copy about 60 µs a block |
| `COMMIT` of 256 blocks with `SYNC`, every page changed | 405,442 µs | 443,038 to 513,586 µs: 222 shadows copied and compared before the hashing such blocks need, 34 blocks hashed without one, the pool being 512 units |
| `SPACE_MAP` of 32 blocks, read and hashed | 73,564 µs | 41,105 to 50,760 µs |
| `SPACE_MAP` of 256 blocks, read and hashed | 448,561 µs | 410,729 to 560,193 µs |
| a block read back after 1,000 one-page commits: `apps/pages`'s snapshot of block 0 | 1,033 µs for a whole revision, one read of 2 MiB and its hash (K4 step 5, a snapshot of 1 block) | 739 µs: the head, the hashes and six runs of pages, eight reads of 72 KiB for the 13 pages the block holds, and the 512 hashes of the verify |
| the shadow's cost per dirty block | | about 60 µs on a pool unit used before; several hundred µs on one the host has not faulted in yet, which is the host's page faults, not the copy |

What to take from it: a commit of one page writes a page and a manifest
where it wrote 2 MiB, in a quarter of the time, and a `REVISION` reaches
a reader in under a millisecond where it took four; a block changed
everywhere costs what it did plus the shadow's copy and compare, about
100 µs; a block read back from a revision spread over six extents costs
its verify, the 512 hashes, not its eight reads. The shadow's copy on a
unit the host has not touched is the host's faulting, which a warm pool
does not pay; the pool holds as many mappings as it did, since a mapping
takes a shadow's unit when it must. Across two Gardens the path is the
round trips, and the number is K4's.
## 2026-11-09, main's K5 merged into the M6 step 5 branch

Main's 7dfa4db (K5: page revisions, store format version 2) merged into
the branch; only docs/measurements.md overlapped. The worktree's
`_build/store.img` and the named instances' stores were format version
1, which `sv` now refuses at open as docs/store.md says, naming the way
out; deleted, and `build.sh` made a fresh image. Found on the way: the
line that says a named instance's store was made, carried from main's
`garden boot` into port.swift's `boot`, wrote to stdout, which is the
server's channel, and a `garden_boot` of a new named instance through
the server broke the client's stream; the path is in the boot's result
now and the subcommand says it. Same machine as above.

| Measure | Result |
|---|---|
| the version 1 image under the merged `sv` | `sv: store: /dev/vda is a format version 1 image; this sv writes version 2`, then the run's end; `run.sh` exits 0 either way, since vzrun does not read the console |
| headless runs on the fresh store | `apps/hello` 30,609 ns per sync round trip, 33 ns per batched op; `apps/clicker` `dc8f576116b3719d`; `apps/rects` `a595d1d4f6dd2afa`; `apps/typer`'s "Hello Garden"; `apps/fault`; `garden test`'s refusals and a pong in 83 µs |
| `garden_boot` of a new named instance through the server | `created _build/pick.store.img, the instance's own store, sparse` as the result's first line, up in 313 ms; the load's first frame 8.7 ms after; the halt; the server's exit halting it in 111 ms |
| two `apps/kvsync` on fresh named stores, `garden link a b` | one root hash on both, 485 and 754 bytes, 30 ms |

## 2026-11-09, 16 KiB pages: the host page, the storage page and the block

An exploration of what "16 KiB blocks and pages" can mean and what each
meaning costs, on the branch `claude/block-page-size-optimization-1958c8`
(its write-up, docs/pages.md, is in that branch's history at 53e9c85 and
not on main; the prototype is its commit 3e41fc7). Apple M5 Max, macOS
27.2, `_build/vzrun` with nested virtualization, 4 vCPUs, 2 GiB; Linux
7.3.3 from linux/garden.config, `thp_anon=2M:always`; a fresh sparse
store image per column, the suite run in this order on it: `apps/hello`,
`apps/bench` twice, `apps/counter` twice, `apps/kvbench`, `apps/board`
twice, `apps/grow.g`, `apps/stack`, `apps/space` twice, `apps/race` with
`apps/writer` then alone, `snapshot=0 apps/counter` twice, `apps/kvt`,
`apps/memory`. Two values are the two runs. The columns:

- **4 KiB, today**: commit 6520185, unchanged.
- **4 KiB, format**: store format version 2 (docs/store.md: a revision is
  a map of 128 pages of 16 KiB) with every page of a dirty block still
  written, the first change on the branch.
- **4 KiB, prototype**: the branch: format version 2, dirt per 16 KiB
  page from the host's dirty log on open windows, the log read after the
  window's memslot is moved to `SYS_SPACE_PARK_IPA`.
- **16 KiB, today** and **16 KiB, prototype**: the same two binaries on
  the kernel with `CONFIG_ARM64_16K_PAGES=y` in place of
  `CONFIG_ARM64_4K_PAGES=y`, nothing else changed.

| measurement | 4 KiB, today | 4 KiB, format | 4 KiB, prototype | 16 KiB, today | 16 KiB, prototype |
|---|---|---|---|---|---|
| `apps/hello`, sync ns per round trip; batched ns per op | 30,307; 33 | 30,779; 33 | 30,080; 34 | 30,481; 33 | 29,648; 32 |
| `apps/bench`, a flush alone, the table changed, µs | 11,194 / 11,608 | 10,863 / 12,178 | 11,691 / 12,263 | 9,370 / 10,138 | 8,070 / 9,876 |
| fill 64 MiB, a Memory object, µs | 38,450 / 38,283 | 38,331 / 38,303 | 39,255 / 38,655 | 145,637 / 143,394 | 138,803 / 137,196 |
| `SPACE_MAP` of 32 blocks without revisions, µs | 32,857 / 36,690 | 38,139 / 36,741 | 37,667 / 33,404 | 37,647 / 20,787 | 20,561 / 37,518 |
| fill 64 MiB, a space, windows closed, µs | 28,060 / 27,735 | 25,296 / 28,115 | 460,981 / 454,919 | 134,650 / 133,708 | 131,653 / 128,728 |
| `COMMIT` of 32 blocks without `SYNC`, µs | 49,144 / 49,564 | 46,650 / 50,807 | 126,972 / 127,330 | 72,144 / 71,532 | 68,783 / 80,318 |
| its event, the flush, µs | 17,509 / 18,308 | 20,726 / 19,531 | 23,496 / 19,406 | 18,042 / 22,369 | 23,643 / 21,648 |
| first store to each of 32 blocks after a commit, µs | 8,831 / 8,927 | 6,392 / 9,069 | 10,357 / 10,299 | 6,377 / 6,251 | 8,177 / 7,790 |
| `COMMIT` of 32 blocks with `SYNC`, µs | 64,891 / 68,273 | 70,086 / 70,680 | 150,199 / 149,763 | 92,751 / 91,955 | 95,500 / 90,861 |
| `COMMIT` of 1 block without `SYNC`, µs | 1,622 / 1,602 | 1,744 / 1,800 | 581 / 534 | 1,626 / 1,643 | 550 / 483 |
| `COMMIT` of 1 block with `SYNC`, µs | 10,361 / 10,502 | 10,404 / 10,511 | 8,295 / 8,519 | 10,456 / 10,483 | 8,536 / 8,785 |
| fill 512 MiB, a space, µs | 228,483 / 207,951 | 241,878 / 246,691 | 3,701,009 / 3,665,902 | 1,058,290 / 1,068,673 | 1,053,982 / 1,037,304 |
| `COMMIT` of 256 blocks with `SYNC`, µs | 443,722 / 439,059 | 423,529 / 459,275 | 1,077,933 / 1,077,351 | 583,039 / 611,779 | 602,201 / 559,717 |
| `SPACE_MAP` of 32 blocks, read and hashed, µs | 51,761 / 53,425 | 57,481 / 57,209 | 79,236 / 41,320 | 55,807 / 67,595 | 40,367 / 40,703 |
| `SPACE_MAP` of 256 blocks, read and hashed, µs | 539,783 / 561,627 | 552,036 / 559,315 | 495,973 / 490,676 | 505,847 / 486,066 | 602,068 / 589,645 |
| the pages the two 1-block commits wrote | a revision of 2 MiB each | 128 and a map, each | 1 and a map, each | a revision of 2 MiB each | 1 and a map, each |
| `apps/bench`, wall, ms | 1,822 / 1,863 | 1,855 / 1,915 | 6,985 / 6,914 | 3,188 / 3,211 | 3,216 / 3,122 |
| `apps/counter`, a boot, wall, ms | 17 / 19 | 15 / 19 | 13 / 17 | 19 / 23 | 16 / 18 |
| `apps/kvbench`, 10,000 small entries put and `kv_commit`, µs | 1,784 | 1,912 | 9,494 | 3,646 | 3,728 |
| one small put and `kv_commit`, ns | 401,875 | 391,333 | 736,208 | 482,041 | 615,416 |
| `cell_commit` after one small transaction, without `SYNC`, µs | 1,624 | 1,654 | 878 | 1,692 | 607 |
| the same with `SYNC`, ms | 10 | 11 | 9 | 10 | 8 |
| 1,000 small transactions, each one put and `kv_commit`, µs | 10,241 | 10,021 | 99,778 | 42,101 | 46,722 |
| `cell_commit` after the 1,000, with `SYNC`, ms | 20 | 21 | 39 | 29 | 26 |
| `kv_get` of a present key, ns | 166 | 166 | 166 | 166 | 166 |
| a scan of 11,002 entries, µs | 461 | 445 | 506 | 865 | 861 |
| 100 MiB of 4,080-byte values put and `kv_commit`, ms | 85 | 86 | 971 | 279 | 316 |
| the big load's `cell_commit` with `SYNC`, ms | 108 | 105 | 271 | 142 | 137 |
| half of them deleted and `kv_commit`, ms | 15 | 15 | 22 | 24 | 24 |
| `kv_compact`, ms | 62 | 62 | 423 | 318 | 496 |
| the compaction's `cell_commit` with `SYNC`, ms | 57 | 59 | 146 | 82 | 78 |
| `cell_space_open` and `cell_kv_open` of the store, ms | 149 | 127 | 185 | 122 | 127 |
| `kv_verify`, ms | 16 | 17 | 17 | 102 | 105 |
| `apps/board`, one boot, wall, ms | 132 / 138 | 131 / 147 | 639 / 652 | 255 / 263 | 297 / 279 |
| `apps/grow.g`, 1 MiB of pushes on fresh RAM, ns each | 1.38 | 1.40 | 1.33 | 2.89 | 3.23 |
| `apps/stack`, fresh RAM, the host's faults too, ns per 4 KiB page | 2,317 | 2,406 | 2,329 | 8,637 | 9,850 |
| `apps/stack`, the page-in alone, ns per page | 133 | 363 | 153 | 150 | 173 |
| `apps/space`, `COMMIT` with `SYNC`, 3 blocks and the flush, µs | 15,701 | 17,039 | 20,094 | 16,025 | 18,309 |
| `apps/space`, `COMMIT` of 2 blocks without `SYNC`, µs | 2,921 / 3,202 | 3,298 / 3,372 | 781 / 938 | 3,019 / 3,231 | 547 / 756 |
| `apps/race`, 20 commits with `SYNC` under the writer, ms | 8 to 75 | 20 to 77 | 13 to 19 | 9 to 34 | 12 to 51 |
| the writer's rounds per second meanwhile | 54 | 51 | 69 | 79 | 79 |
| `apps/race` alone, the check | 32 verify, 32 hold one round | 32, 32 | 32, 31 | 32, 32 | 32, 32 |
| the snapshot of 32 RAM blocks at exit, ms | 57 / 58 | 58 / 61 | 88 / 64 | 58 / 58 | 61 / 59 |
| `apps/kvt`, wall, ms | 30 | 31 | 33 | 37 | 34 |

Two runs of `apps/bench` with transparent huge pages off
(`thp_anon=2M:never`), today's `sv`, one per kernel, so that a page is
measured against a page: fill 64 MiB through a Memory object 472,314 µs
on the 4 KiB kernel and 146,470 on the 16 KiB; through a space 522,285
and 135,948; 512 MiB through a space 3,694,644 and 1,110,230; the first
store to each of 32 blocks 7,476 and 6,559; `COMMIT` of 1 block without
`SYNC` 1,673 and 1,680. The 4 KiB column above is the 2 MiB huge page,
not the 4 KiB page.

Two more runs on the 16 KiB kernel with today's `sv` changed in one
line, `vm_alloc_host` aligning every host allocation to 32 MiB, and
`thp_anon=32M:always`: fill 64 MiB through a Memory object 42,456 µs
(145,637 above), through a space 141,358 µs (unchanged); `apps/grow.g`
1.35 ns a push on fresh RAM; `apps/stack` 1,183 ns per fresh page;
`apps/kvbench` unchanged (its pages are in a space). The 16 KiB host
backs RAM and Memory objects with 32 MiB stage-2 blocks then, and never
a 2 MiB window.

The kernel at 16 KiB pages with huge pages off and nothing else changed,
against main in parentheses: fill 64 MiB through a space 134 to 139 ms
(28 to 30); `COMMIT` of 1 block without `SYNC` 1.5 to 2.2 ms (1.6), of
32 blocks 72 to 75 ms (49 to 50); `apps/board`, one boot, 269 to 275 ms
(136 to 174); the compositor's first composite into a buffer 9.3 ms
(about 3); `apps/hello`'s sync round trip 30.5 µs (30.9).

What the numbers say: the small commit is three times cheaper (1.6 ms
to 0.5 ms), the format alone costs 0.15 ms on a whole-block commit and
nothing on reads, and the host's dirty log costs a stage-2 fault per
host page of every open window, which on the 4 KiB host makes a fill
sixteen times slower and on the 16 KiB host nothing more than that host
already costs. What the mechanisms allow, read from Linux 7.3.3 and the
cell's ID registers: a VM has 32,767 memslots, so a memslot per block
cannot be 16 KiB; KVM maps a stage-2 huge page only at the host's PMD
size, 2 MiB on a 4 KiB kernel and 32 MiB on a 16 KiB one, so a 16 KiB
host page-maps every 2 MiB window; the dirty log forces page mappings,
and `KVM_GET_DIRTY_LOG` re-protects the pages it reports, so a log read
before a memslot delete loses pages another core writes in between (the
prototype moves the memslot first); a stage-2 fault costs about 30 µs
under the nested host whatever its size, the cell's own page-in 130 to
150 ns; a cell sees `ID_AA64MMFR1_EL1.HAFDBS` = 0 and `TGran16` = 1. The
`apps/stack` page-in of 363 ns in the format column is one slow run of
a path the store does not touch; the 32-block `SPACE_MAP` of 79 ms in
the prototype column was not repeated. The `apps/race` verifier's 31 is
the block the last commit caught mid-fill, as docs/m3.md 6 describes.

## 2026-11-09, lang B2, mailbox Channels and SPAWN

docs/mailbox.md 10, the numbers the note asks for before and after the
ABI change. Apple M5 Max, macOS 27.2, the Garden image (Linux 7.3.3)
under Virtualization.framework with nested virtualization, 4 KiB host
pages, the memory display; each app alone in its boot, three boots where
the table says so. Before: `main` at fbb040a, the note merged, the code
not yet. After: this change, rebased onto K4 steps 3 to 5 (#24). Between
them an interleaved A/B on one machine state, `main`'s build and this
one booted turn and turn about from two checkouts, since the before
boots ran on a quieter machine than the after ones.

| Measure | Before | After |
|---|---|---|
| `apps/ping` with `apps/pong`, standing, ns per round trip | 109,183 / 102,274 / 100,951 | 107,103 / 106,259 / 107,168 |
| the same, counted: a `MSG_RECV` of one credit pushed before each WAIT in both cells | not possible | 109,068 / 108,879 / 109,475 |
| ping and pong, exits per cell | 2,016 and 2,008 for 1,000 round trips: two a round trip each | 4,029 and 4,009 for 2,000 round trips: two a round trip each, standing or counted; the pull costs no exit |
| `apps/hello`, sync, ns per round trip | 28,882 / 28,813 / 28,837 | 29,499 / 30,158 / 31,503 |
| `apps/hello`, batched, ns per op | 31 / 31 / 31 | 32 / 36 / 35 |
| `apps/hello`, exits | 1,001,035 | 1,001,035 |
| `apps/hello` on the head after the review's fifth round (the port's life by its endpoint's count; `serve` with its one compare a slot since round 4), three boots | | 29,474 / 29,378 / 29,496 sync, 33 / 32 / 33 batched, 1,001,035 exits, on the afternoon's machine; round 5's reviewer saw 28,875 and 31 on a boot of its own |
| the A/B, hello sync, `main` then this change, three turns | 31,206 then 30,134; 30,032 then 30,701; 30,748 then 31,210 | the same spread either way: the doorbell path is what it was, one scan of the table per doorbell |
| the A/B, hello batched, ns per op, `main` then this change | 33 then 32; 32 then 35; 33 then 35 | and against the PR's base after the review's fixes, three more turns: 32 then 33; 32 then 33; 33 then 33. Both builds sit at 32 to 35 where the morning's quiet boots gave 31; the differences are at the measure's resolution, a nanosecond an op from integer milliseconds over a million ops, and `serve`'s op loop is what it was but for one compare a slot since the review's fourth round, a refused pull remembered for the doorbell (the final head's boots below) |
| the A/B, ping and pong, `main` then this change | 108,841 then 105,801 standing and 107,967 counted; 105,289 then 101,547 and 102,553 | |
| `apps/clicker.g` beside the compositor, `input=apps/clicker.input frames=250` | 16 message lines, frame 200 `dc8f576116b3719d`, the font `45c95ab2b1a3d2f4` | the same lines word for word but for the `t` times, which shift by the boot's start of `sv` as they always have; the same nine states in the same order; frame 200 `dc8f576116b3719d`; the font `45c95ab2b1a3d2f4`; two of 242 frames differ from the C clicker's boot by a state beginning a frame earlier or later, as between any two boots |
| the clicker, exits | C 532 and `.g` 530 (A6e) | C 532 and once 677, `.g` 532 three times and once 677: the WAITs a boot needs, one per frame whose FRAME was not there already, vary between boots, in C as in the language |
| `apps/rects` alone, frames 1 to 3 | `a595d1d4f6dd2afa` | `a595d1d4f6dd2afa`, on `main`'s build and this one in the A/B |
| `apps/slide`, frames 121 and 122 | `73e2fa96e5793556` | `73e2fa96e5793556` |
| `apps/spawn`: from the parent's `SPAWN` to the child's first instruction, `CLOCK` on both sides | | 3,538 to 3,892 µs over six, booted; 4,248 and 5,504 µs loaded through the gateway |
| `apps/channel`, exits | 29 | 242: the test is eight times the test it was, 129 of the doorbells the pending bound's drain |
| `apps/spawn` after the review's fixes: the drop into a child asleep in WAIT, then an exit holding another's handle | | a `stopped` line for the child after the drop and another after the parent's exit line, then `all cells exited`, three boots the same (the slot's index in the line is the first free one, 1 on every boot so far, not a property of the test); before the fix of `sv_cell_stop` the same run ended as a false deadlock |

The pull costs no exit: a `MSG_RECV` pushed with `hcall_push` goes out
with the `WAIT`'s doorbell, so a counted round trip is the same two
doorbells per cell as a standing one, which the exit counts show to the
one. Hello's numbers after sit where `main`'s do in the A/B, and both sit
above the morning's before boots by the machine's state, not the ring:
the first cut of this change emitted a credited receiver's `CLOSED` from
a second scan of the capability table at every doorbell, and hello showed
it; folded into the one scan that finds the oldest message, the cost is
gone. The clicker's transcript and frames are the C clicker's, through a
READ-only ring whose tail the compositor now tells in each `FRAME`.

## 2026-11-09, S1, init holds the roles

docs/source_plan.md S1: `sv`'s role options became an init cell that
holds every root capability and wires the compositor, the gateway, the
replicator and their clients with ordinary ops (docs/source.md 8). The
ring, the doorbell and the exit path are untouched; what changed on the
cell-to-`sv` path is `CELL_START`, which reads a struct, and that a load
through the gateway is now a request to init and its reply. Apple M5
Max, macOS 27.2, the Garden image (Linux 7.3.3) under
Virtualization.framework with nested virtualization, 4 KiB host pages,
the memory display, every boot on a clone of the store (`incognito=1`).
Before: `main` at 5213f67, one boot of each recipe. After: this change,
three boots where three numbers stand. The before and after boots were
not interleaved.

| Measure | Before | After |
|---|---|---|
| `apps/hello` alone (the bare form), sync, ns per round trip | 31,219 | 29,440 / 30,054 / 30,473 |
| the same, batched, ns per op | 35 | 31 / 33 / 33 |
| the same, exits | 1,001,035 | 1,001,035 |
| `apps/hello` started by init (`first=1`, no role), sync | not possible | 28,220 / 28,419 / 30,271 |
| the same, batched | | 30 / 32 / 32 |
| the same, exits: hello's, and init's for the whole run | | 1,001,035, and 13 |
| `garden load` of `apps/clicker` as a client, to its DONE | 3,583 µs | 3,825 and 4,118 µs |
| its first frame after the load | 9,784 µs | 10,840 and 13,184 µs |
| `garden load` of `apps/list` as a client into a slot a cell left, to its DONE and to its first frame | 9,193 and 20,260 µs | 5,265 and 11,802; 9,374 and 14,992 µs |
| an `INPUT` record to its DONE, 14 records | min 451, mean 620, max 741 µs | min 359, mean 421, max 477 µs |
| the 17 `run.sh` recipes with and without a role (rects, two rects, the clickers in C and in the language, typer, list, slide, board, badring, inputbench, scenebench, framebuffer with input, hello, wait, ping and pong, spawn) | | every cell's own lines the same word for word but for times; every frame hash the same (`apps/rects` frames 1 to 3 `a595d1d4f6dd2afa`); every run's exit the same |
| the desktop through `garden`: three loads, a stop, a refused stop of the compositor, the tree, halt | cells 0, 1 and 2 | the same indices: init is cell 7, a load takes slot 2 |
| after the review's fixes (the Display's buffers unmapped when the capability leaves, the incarnation in `EXITED` and out of `CELL_START`, reserved slots): `apps/hello` alone, two boots | | 29,474 and 29,537 sync, 31 and 33 batched, 1,001,035 exits; a load of `apps/clicker` 4,441 µs to its DONE and 9,643 µs to its first frame; the 17 recipes the same lines and hashes again |
| the review's stress of the gateway's requests: about 1,490 starts of a cell that exits at once, one request at a time | 121 of 1,491 starts took a slot whose `EXITED` init had not read, and init then never ended | 0 of 1,484, and init exits; with the compositor 70 `CLIENT` lines against 70 gone, where 5 clients were dropped |

Hello's numbers sit inside the spread of the mailbox entry above, 28.8
to 31.5 µs a round trip: a cell that is not init runs the path it ran,
and init beside it waits and costs 13 exits in thirty seconds. A load
through init costs one more message each way; the two boots give 0.2 to
0.5 ms on the 3.6 ms before, which one boot before does not make a
measurement of. Not measured: `display=1` with the Mac's devices, where
the Display's holder changes thread priority as the capability moves
from init to the compositor.

## 2026-11-09, lang A7, actors across cells

docs/lang_plan.md A7: the language's channels through `sv`, `spawn` and
the `cell` handle, with nothing under `cell/` or `sv/` changed. Apple M5
Max, macOS 27.2, the Garden image (Linux 7.3.3) under
Virtualization.framework with nested virtualization, 4 KiB host pages,
the memory display; each app alone in its boot, on a clone of the store
(`incognito=1`), three boots where there are three numbers. Before:
`main` at ebbc98f. After: this change. The pairs were booted turn and
turn about.

| Measure | Before | After |
|---|---|---|
| `apps/ping` with `apps/pong` (C), standing, ns per round trip | | 117,955 / 110,001 / 108,576 |
| the same, counted | | 102,731 / 103,301 / 103,363 |
| `apps/ping.g`, ping and pong in the language across two cells, two unbuffered channels, ns per round trip | not possible | 103,810 / 106,624 / 104,366 |
| exits per cell for the round trips | C: 4,027 to 4,029 and 4,007 to 4,009 for 2,000 | `.g`: 2,021 and 2,011 for 1,001: two a round trip in each cell, as in C; the pull is pushed and goes with the WAIT |
| `apps/pingpong.g`, a round trip between two coroutines in one cell, ns | 17.62 / 17.08 / 17.24 | 17.98 / 16.68 / 16.89 |
| the same on the first cut, the cross-cell runtime inlined where the compiler chose and its checks in every park, four boots | 17.50 / 17.41 / 17.37 / 17.68 | 20.34 / 20.09 / 19.84 / 20.13 |
| `apps/ping.g` after the review's fixes, against the first cut's image on the same boots, turn and turn about | 102,210 / 100,137 / 100,303 | 101,508 / 101,548 / 99,614 |
| the same with a vector load in the dispatch's prologue, which clang chose once the function's body had changed | 100,463 / 102,822 / 105,301 | 112,271 / 114,061 / 113,652 |
| in the cell, from `WAIT`'s return to the next `MSG_SEND`'s doorbell, counter ticks at 24 MHz, mean of 1,000 | 5 | 140 with the vector load: 5.8 µs |
| `apps/hello` (C) and `apps/hello.g`, sync and batched, one boot | | 29,369 and 33; 32,017 and 34; 1,001,035 and 1,001,011 exits: the ring path is untouched |
| `apps/clicker.g` beside the compositor, `input=apps/clicker.input frames=250` | | the C clicker's 17 lines on the same build but for the `t` times, which shift with the boot; frames 100 and 200 `43f04d93e5f80ec1` and `dc8f576116b3719d` in both; 549 exits, the C clicker 678 on its boot |
| `apps/actors.g`: three cells spawned, three jobs, exits | 9 in one cell (A6e) | 30 in main, 7 or 8 in a worker |
| `apps/ask.g` with `apps/answer.g`: three requests, each with a new channel | | 23 and 15 exits |
| `lang/test/build_cells.g` as an app: ten cells spawned over its cases | | 89 exits in main, 4 to 9 in each spawned cell |

A message between two cells costs what it costs in C: the language's
round trip is within three percent of the C twins' counted one, with the
same two exits per cell, since a `recv` that parks pushes its `MSG_RECV`
and the scheduler's `WAIT` carries it. A message between two coroutines
in one cell costs six thousand times less, so the in-cell path stays
(docs/lang_plan.md A7, "Measured"). What crossing adds to that path is
one load and branch in `send` and `recv`. The first cut cost 2.6 ns of
the 17.5 for other reasons: its park checked every case for a channel
that crosses, worth 1.5 ns, and clang inlined the cross-cell send into
`g_send` and the dispatch into the scheduler, which grew their prologues
on the path that never crosses, worth the rest. With the park of a send
or recv between coroutines compiled as it was (the crossing checks
behind a constant argument) and the cross-cell functions kept out of
line, as the byte queue's are, the round trip is the before's within
the boots' spread. A promoted
channel costs two exits once, `CHANNEL_CREATE` and the `MSG_RECV` that
makes the cell counted on it, and a handle that leaves costs none when
it is the side's last in the cell, one `CAP_CLONE` otherwise.

The first FP or SIMD instruction after a VM entry is not free. The
fixes after the review changed the body of the runtime's dispatch, and
clang then initialized a local of it with a vector register, `ldr q0`
in the prologue: the round trip between two cells went from 101,000 to
113,000 ns with the same two exits per cell, and no single function
swapped back to its earlier body restored it. Timing the cell's own
path, from `WAIT`'s return to the next send's doorbell, found 140 ticks
where the earlier image took 5: the load traps for the lazy restore of
the FP and SIMD state, which KVM leaves for the first use after an
entry, and under nested virtualization that trap is 5.8 µs, more than
the rest of the cell's turn fifty times over. Reads and writes of extra
pages on that path cost nothing measurable, and neither did a scan of
the whole channel table. The generated runtime is compiled without
those registers now (`target("+nofp")` around it, as `cell/` is built
with `-mgeneral-regs-only`), and the round trip is the first cut's. A
program's own code may still use them, and a C app's too: a coroutine
that copies a record with a vector register right after its cell was
woken pays the same 5.8 µs.

## 2026-11-09, K6, snapshots in the pool and the root in the meta page

docs/snapshots.md 7, acceptance 4. Apple M5 Max, macOS 27.2, the Garden
image nested under Virtualization.framework, a 4 KiB host page, four
CPUs, fresh sparse store images on APFS. "Before" is K4 step 5's and K5's
rows above, where the same measurement exists, else the base of K6
(`2f704d5`); "after" is the head of K6, one or two runs. A snapshot's
cost is as the cell sees it with `CNTVCT_EL0`; the `REVISION`'s and the
cross-Garden times are the host's clock on the consoles.

| Measurement | Before | After |
|---|---|---|
| a snapshot mapping of 1 block, the writer holding the block (the copy) | 734 to 1,033 µs: a 2 MiB read and 512 hashes into a unit of its own | 110 to 133 µs: a memslot and a 2 MiB copy, which the first store would pay |
| the same, the writer's handle closed (shared) | the same | 71 to 84 µs: the memslot |
| the same, nothing mapping the block (from the drive) | the same | 767 to 1,127 µs: the read, once, into a unit that then serves live mappings |
| a snapshot mapping of 32 blocks, the three paths | 54,000 to 79,178 µs | 2,414 to 2,598 µs; 1,249 to 1,445 µs; 26,304 to 28,149 µs |
| `apps/pages`'s snapshot of block 0 after 1,000 one-page commits | 739 µs | 109 to 118 µs |
| `REVISION` after a commit, `apps/revision` with `apps/revreader`, over nine | 818 µs (K5) | 740 to 3,201 µs, the runs with two 10 ms outliers at the top |
| a direct pull, 1,000 entries apart | 36,452 and 32,234 µs (K4) | 45,109 and 43,581 µs from OPEN to the commit |
| a direct pull, 10 apart | 7,843 and 19,257 µs (K4) | 13,915 and 6,367 µs |
| a pull through the owner's runtime, 1,000 apart | 33,419 and 40,924 µs (K4) | 47,324 and 57,032 µs from OPEN to the last ACK |
| a pull through the owner's runtime, 10 apart | 19,418 µs (K4) | 25,523 and 23,990 µs |
| an idle pull through the owner's runtime (the roots equal) | about 13 ms (K4), four snapshot mappings of it | 11,348 to 15,297 µs: one frame of 88 bytes each way, and the snapshots about 0.2 ms of it |
| a commit on one Garden to the program's notice on the other, `apps/kvrbench` loaded while linked | 30,035 µs (leader's side) and 53,430 µs (follower's) (K5) | 11,820 and 33,955 µs |
| what the replicator opens at a `REVISION` | a snapshot of the whole store, a `kv_open` and the tree's meta entry | nothing: the root entry of the meta page its watch maps |
| the pool's units with the replicator watching every space, no owner running: 6 spaces (1 tree store), 26 spaces (10 of them tree stores) | by K4's rule a unit per watch beside the cells' own: 10 and 30 | 6 and 26 units hold blocks: one per watched space, the two system cells' own heaps and stores among them, shared with their watches; 2 shadows, the heaps' headers written at boot |
| the same, a tree store's owner running beside (`apps/journal` staying) | a unit more per block the owner maps | no unit more, two shadows more: the owner maps its store WRITE, so the watch maps a copy of block 0, retaken at every `REVISION` remap, and its heap's header write takes the other; once the owner exits, the copy takes over as the block's unit and the watch shares it |

What to take from it: a snapshot of a loaded block costs its memslot,
about 40 µs, and the copy of 2 MiB only when the owner is writing, where
it cost a read and 512 hashes per block whatever the owner did; the
reads are gone from the replicator's watches and `REVISION`s, so a
change reaches the other Garden's program in 12 to 34 ms where it took 30
to 53. The pulls themselves cost what they did, since their time is the
link's round trips through two console ports and the owner's ACKs, not
the snapshots: an idle pull's 12 ms is one frame each way, which K4
laid at the snapshots' door and K6 shows is the transport. Acceptance
1's millisecond for 32 quiet blocks is missed at 1.3 ms, 32 memslots,
and stands as missed.

## 2026-11-09, a decoded access to a space window, completed as one

docs/m3.md 4: `sv` completes a decoded load or store to a space window
with one load or one store of its width when it is naturally aligned,
where it copied a byte at a time under other cells' accesses (`sv/space.c`,
`space_load` and `space_store`). The doorbell and the ring are untouched;
what changed on the exit path is the copy at the end of a decoded
access. Apple M5 Max, macOS 27.2, the Garden image (Linux 7.3.3) under
Virtualization.framework with nested virtualization, a 4 KiB host page,
four CPUs, every boot on a clone of the store (`incognito=1`). Before:
`main` at cac0bed; after: this change. Hello's boots alternate between
the two initramfs images, before first in turns 1 to 3, after first in
turns 4 and 5.

| Measure | Before | After |
|---|---|---|
| `apps/hello`, sync, ns per round trip, five turns | 33,142 / 31,059 / 30,081 / 30,157 / 31,926 | 37,746 / 30,692 / 30,265 / 31,092 / 31,831 |
| the same, batched, ns per op | 35 / 33 / 33 / 33 / 33 | 36 / 34 / 34 / 32 / 33 |
| the same, exits | 1,001,035 | 1,001,035 |
| `apps/race` with `apps/writer`, one boot: the writer's rounds of 64 MiB per second, its exits | 53, and 563 | 53, and 589 |

The torn word, with a scratch pair of cells that was not committed (their
source is in the pull request): a committer that swaps one word of a
shared block between `0x00000000FFFFFFFF` and `0xFFFFFFFF00000000` and a
reader on another core that loads it as fast as it can and counts what is
neither. On the store path every store of the word is the first to a
closed window, 2,000 of them with a commit before each, and the reader
loads natively; on the load path the committer opens its window by a
store to another word, swaps natively for half a millisecond and
commits, 2,000 times, while the reader keeps its own window open so that
the commit remaps it under its loads. The pauses are spins put into `sv`
for the test and removed after: one in the middle of a completed access
(20,000 turns of an empty loop, between the fourth and the fifth byte
before, and before the one access after), one before a cell's thread
takes the lock after a decoded load (2,000,000 turns, a thread slow to
be scheduled, so that the committer has its window open again first).

| `sv` | Store path: torn of the reader's loads | Load path: torn, of the loads `sv` completed |
|---|---|---|
| before, no pause, two boots | 0 of 2.6e9 and 0 of 2.4e9 | 0 and 0 (not counted) |
| before, the pause in the access | 56,796,247 of 6.0e9, the first `0xffffffffffffffff` | 0 of 1,676: the reader holds the lock, the committer waits for it |
| before, both pauses, two boots | 30,246,218 and 37,576,604 | 55 of 1,417 and 35 of 1,131, the first `0xffffffffffffffff` |
| after, both pauses, four boots | 0, of 3.7e9 to 8.6e9 | 0 of 1,189, 1,284, 1,446 and 1,298 |
| after, no pause, two boots | 0 of 2.4e9 and 0 of 2.4e9 | 0 and 0 (not counted) |

In the last of the four boots the reader also loaded two constant words
at every width and at unaligned addresses, and `sv` counted what it
completed: 133, 83, 325 and 652 loads of 1, 2, 4 and 8 bytes as one
load, 55 and 50 loads of 4 and 8 bytes a byte at a time, none of them a
wrong value. A third scratch cell made a first store to a closed window
at every width, aligned, unaligned and across a window boundary (26
stores as one, 7 a byte at a time), and read each back as stored with
its neighbours untouched; its stores across the boundary had both
windows closed and neighbours in IPA, a state in which `sv` completes
such a store at the right bytes, and it does not in every state, before
this change or after it (docs/m3.md 4, the open case, which the review
of this change found: its three scratch cells print the same wrong
bytes on `main`).
With the reader's loads made atomic ones (`ldar`) and the committer's
store of the word an atomic one (`stlr`), a boot gave 1,410 decoded
loads and 5,998 decoded stores, where the boots with plain ones gave
1,131 to 1,676 and 5,427 to 6,002, and nothing torn: the host decodes both, so the cell runtime's load of a heap header
word is among what `sv` completes.

What to take from it: hello is where it was, inside the spread of the
entries above (the first turn's 37.7 µs has a 33.1 µs before beside it,
both above every later turn), since the doorbell path does not reach
this code; the writer's first store to a block after a commit costs what
it did, an exit and a memslot made again, beside which one store against
eight is not visible. Without a pause the tear was not seen in 7e9
loads over two boots: it needs the committer to take the lock before the waiting reader
does, and then a store inside eight byte loads. Not measured: the Pi.

## 2026-11-10, S2, the image cache and start by hash

docs/source_plan.md S2: an image is pushed once into a cache in init's
default store, named by the SHA-256 of its bytes, and a cell is started
from a hash; `garden load` is the two together (docs/source.md 9).
Nothing in `sv` or on the ring changed; the path that changed is the
load, which before was one record to the gateway, one request to init
and a `CELL_START`. Apple M5 Max, macOS 27.2, the Garden image (Linux
7.3.3) under Virtualization.framework with nested virtualization, 4 KiB
host pages, the memory display, every boot on a clone of the store. Main
at 15a8059 and this change were built in two checkouts and booted turn
and turn about, four turns: a boot of the compositor and the gateway,
then four loads of a client through `garden load`, each to its DONE.

| Load | Main | This change |
|---|---|---|
| the first of a boot, `apps/clicker` | 5,871 to 6,215 µs | 9,536 to 9,923 µs |
| the second, `apps/list`, into a slot never used | 5,852 to 6,312 µs | 6,119 to 6,387 µs |
| `apps/typer` into the slot the clicker left | 27,001 to 31,875 µs | 29,618 to 40,091 µs |
| `apps/typer` again, an image loaded before | 12,769 to 15,351 µs | 8,385 to 11,904 µs |
| the boot to the gateway's first pong | 317 to 345 ms | 303 to 320 ms |

By pieces on this change, one boot each: a push of a 107 KiB image the
cache does not hold 3.6 to 4.1 ms, the first push of a boot 5.9 to
7.4 ms, a push of an image it holds 2.6 to 4.9 ms; a start by hash on a
hit 3.8 to 4.2 ms. A collection that deletes 96 of 100 images of 107 KiB
and compacts took 11.9, 24.7 and 25.5 ms; one that deletes 2, 5.2 ms.

The first load of a boot pays about 3.5 ms once: init opens its store
and maps the gateway's transfer object, the gateway makes that object,
and both touch their megabyte buffers for the first time. After that a
load of a new image is within noise of main's, and a load of an image
loaded before is faster, since init keeps one Memory object per hash for
the run where each load made a new one. The first cut of this change
committed the store after every push and every pin; `sv` flushes a
commit at its tick under its one lock, and a start that followed met
it: the first load of a boot took 24.5 to 27.3 ms and the others spread
to 25 ms. The cache now commits at a collection and at a halt only,
which is what the table measures. A load into a slot a cell just left
costs 27 to 40 ms on both, which is the slot's VM torn down and made
again and no part of this change.

After the review's fixes (the entry's bytes hashed when an image object
is filled from them, image objects of one megabyte in a pool of 16 that
is reused, the pin written before the start), three more turns, with
another build running on the machine: the first load of a boot 10,837 to
11,326 µs against main's 6,322 to 14,172; the second 7,362 to 11,331
against 7,591 to 15,247; an image loaded before 7,066 to 12,278 against
9,111 to 14,257. The first load's one-time cost is about a millisecond
more than above, the megabyte object in place of one of the image's
size; the rest is inside what the machine's state moved main by.

After the second review round (a start pins nothing; a collection at the
cap runs only when something may have become garbage), three boots: the
first load of a boot 10,193 to 11,730 µs, a start by hash on a hit
2,730 µs where it took 3.8 to 4.2 ms with the pin's write. A collection
at the cap, with 31 images of a megabyte in a 64 MiB store, takes 83 to
87 ms to delete one and compact.

## 2026-11-10, K1, a page left empty by a delete goes from its parent

docs/kv.md 2: a delete that empties a page now takes it out of its
parent, up the path, and the root collapses until it is a leaf or has two
children. Before, a branch left with one child beside a neighbor too full
to take it stayed (as designed), and the leaf under it then stayed too
when its last entry went: an empty leaf in the tree, which the next
`kv_seek` failed on. Only a delete that empties a page runs new code; one
that does not runs what it ran, with its parent's header read before the
page's fill is looked at rather than after. Apple M5
Max, macOS 27.2, the Garden image (Linux 7.3.3) nested under
Virtualization.framework, 4 KiB host pages, every boot on a clone of the
store (`incognito=1`). `apps/kvbench`, seven boots of `main` at 9bf9e37
and seven of this change, four of each interleaved; each cell the low,
the median and the high.

| Measure | Before | After |
|---|---|---|
| 10,000 small entries put and `kv_commit`, µs | 2,005 / 2,133 / 2,386 | 2,029 / 2,112 / 2,238 |
| one small put and `kv_commit`, ns | 338,791 / 433,916 / 490,500 | 401,000 / 476,750 / 1,002,875 |
| 1,000 small transactions, each one put and `kv_commit`, µs | 13,958 / 14,815 / 15,841 | 13,990 / 14,321 / 15,076 |
| 100 MiB of 4,080-byte values put and `kv_commit`, ms | 111 / 120 / 162 | 136 / 167 / 178 |
| half of them deleted and `kv_commit`, ms | 15 / 15 / 20 | 16 / 21 / 23 |
| `kv_compact`, ms | 46 / 50 / 53 | 50 / 55 / 58 |
| the same 12,800 deletes of every other of 25,600 keys and the commit on the Mac, `-O2`, the best of seven, twice | 4.585 and 4.581 ms | 4.617 and 4.626 ms |

The first seven boots of each were taken while another build and its
runs loaded the machine, and showed the 100 MiB load, the deletes and the
compaction slower after by a tenth to a third, on paths this change does
not touch. Taken again with the machine quiet, four turns of `main`'s
library and this one turn and turn about:

| Measure | Before | After |
|---|---|---|
| 100 MiB of 4,080-byte values put and `kv_commit`, ms | 143 / 150 / 164 / 127 | 159 / 114 / 116 / 121 |
| half of them deleted and `kv_commit`, ms | 15 / 15 / 16 / 16 | 15 / 15 / 16 / 15 |
| `kv_compact`, ms | 48 / 48 / 46 / 62 | 48 / 63 / 49 / 49 |
| 10,000 small entries put and `kv_commit`, µs | 2,182 / 2,017 / 2,118 / 2,097 | 2,057 / 2,074 / 2,035 / 2,125 |

So the table above is the machine's state, not the change: the cell's
numbers are what they were, as the Mac's line says of the deletes.

## 2026-11-10, a decoded access to a space window, run again

docs/m3.md 4: `sv` completes no load or store itself. It gives the
window that faulted its memory and the instruction runs again in the
cell, also when the host decoded the access (`KVM_EXIT_MMIO`), for which
`vm_access_again` (`sv/vm_kvm.c`) has the host complete the access by a
`KVM_RUN` with `immediate_exit` set and writes the registers back. The
doorbell and the ring are untouched; what changed on the exit path is
what follows a decoded access to a space window. Apple M5 Max, macOS
27.2, the Garden image (Linux 7.3.3) under Virtualization.framework with
nested virtualization, a 4 KiB host page, four CPUs, every boot on a
clone of the store (`incognito=1`). Before: `main` at e819168; after:
this change. The boots alternate between the two initramfs images,
before first in hello's turns 1 to 3, after first in turns 4 and 5.

| Measure | Before | After |
|---|---|---|
| `apps/hello`, sync, ns per round trip, five turns | 32,482 / 31,878 / 29,986 / 28,723 / 28,840 | 31,248 / 31,980 / 29,617 / 29,273 / 28,673 |
| the same, batched, ns per op | 38 / 33 / 31 / 31 / 31 | 33 / 32 / 33 / 31 / 31 |
| the same, exits | 1,001,035 | 1,001,035 |
| `apps/race` with `apps/writer`, three boots: the writer's rounds of 64 MiB per second, its exits | 55 / 57 / 55, and 620 / 559 / 624 | 54 / 56 / 55, and 625 / 596 / 633 |
| the first store to each of 32 blocks after a commit, one register's store (decoded), µs, the mean of 20 rounds, six boots | 5,999 / 6,029 / 6,087 / 6,304 / 6,194 / 6,284 | 8,649 / 8,739 / 8,772 / 8,436 / 8,775 / 8,741 |
| the same by a pair's store (not decoded: it ran again before too) | 8,249 / 8,247 / 8,381 / 8,427 / 8,461 / 8,486 | 8,276 / 8,429 / 8,230 / 8,040 / 8,421 / 8,452 |
| the same by one register's store and a second store to the block, three boots | 8,491 / 8,445 / 8,428 | 8,350 / 9,564 / 8,768 |
| inside `vm_access_again`, by the counter, one boot | | 13.3 µs a store, the mean of 6,000; 21.6 µs a load, of 1,779 |

The three first-store rows are a scratch cell's, not committed, that
times what `apps/bench` times, 20 times over: `apps/bench` itself stops
at "a Memory object of the whole pool" on `main` and on this change (it
asks for the whole 512 MiB pool where the pool was 64 MiB when it was
written), so its line is not here.

The bytes, with scratch cells that were not committed (the review's three
of PR 44, one of them extended, and a pair for loads): a single
register's store of 8 bytes at four bytes below the boundary of two
windows, with both windows closed, only the first and only the second;
of 8 bytes at one below it and of 4 at two below it, with only the
second closed; the first three again with the two windows apart in IPA
(another space mapped between them); the cell runtime's `memcpy` of 64
bytes to 32, 33, 34 and 35 bytes below the boundary right after a
commit; and a reader on another core that keeps both of its windows
open, or one of them, and loads constants around the boundary while the
other cell commits 6,000 times, by loads whose register is also their
base or their index, with a sign extension, of 1, 4 and 8 bytes.

| `sv` | Stores across the boundary | `memcpy` across it | Loads across it under a commit's remap |
|---|---|---|---|
| before | right with both windows closed and with only the first closed, neighbours in IPA; with only the second closed, all three: the register at the second window's first byte, the first window's tail unwritten; apart in IPA, all three: the store's tail in the other space's block, or the register at the second window's first byte | 4 bytes differ at 33, 34 and 35 below | 17 wrong in one boot and 14 in another, each the bytes at the second window's start |
| after | as stored, the neighbours and the other space untouched, in all eight | 0 bytes differ | 0 wrong in six boots; 2,979 to 4,102 decoded loads run again a boot, up to 100 of them 8 bytes at the second window's first byte |

`apps/boundary` is the stores and the copies of that table as a test
that checks itself: ok on this change; on `main`'s `sv` 11 of its 14
cases are wrong and the space mapped between the two blocks is written.

The torn word of the entry "completed as one" above, on this change, its
writer and reader
unchanged: nothing torn in five boots, 0 of 2.5e9 to 2.6e9 loads on the
store path and 0 of 0.7e9 to 1.4e9 on the load path, two of the boots
with the pause before a cell's thread takes the lock after a decoded
load (2,000,000 turns), with 1,401 to 1,780 decoded loads and 5,559 to
6,002 decoded stores run again a boot, and no constant wrong at any
width. There is no access left in `sv` to pause in.

What to take from it: hello is where it was, since the doorbell is
completed by the host as before. A first store to a closed window by one
register costs 264 to 274 µs a block where it cost 188 to 197. Of the
difference 70 µs is not new work: it is the host's stage-2 fault that
maps the block again, which a store completed by `sv` left to the cell's
next access to the block (before, a second store brought the pair of
them to 263 to 265 µs, and a store the host did not decode, which always
ran again, cost 258 to 265). What is new is the entry that completes the
access, 13 µs, which under nested virtualization is the price of loading
and putting the vCPU once more; a cell that stores to a block once per
commit and never touches it again pays the 70 as well. A load that runs
again costs 22 µs, 62 register ioctls of 134 ns among it, once per
commit that remaps a window under a reader. `apps/writer` beside
`apps/race` is where it was. Not measured: the Pi, where the entry is
not nested.

A store that runs again can lose its window to the next commit before it
lands (docs/m3.md 4), which the review of this change found. A scratch
pair, not committed: one cell commits a space of one block 3,000 times
as fast as it can, with no store of its own, while another stores to a
word of it and times every store that left the cell; then the same with
a pair's store. Three boots each, the reviewer's two and one more.

| A store beside a cell that commits the space in a loop | Before | After |
|---|---|---|
| one register (decoded): stores that left the cell and landed, of 3,000 commits | 1,501 / 1,500 / 1,527 | 152 / 64 / 104 |
| the same, the mean time of such a store | 201 / 205 / 235 µs | 25,705 / 63,419 / 36,582 µs |
| the same, the longest | 14.3 / 16.6 / 8.9 ms | 189 / 494 / 211 ms |
| a pair (not decoded): the mean | 83,052 / 60,148 / 66,869 µs | 24,789 / 147,373 / 51,561 µs |
| the same, the longest | 349 / 276 / 490 ms | 402 / 567 / 557 ms |
| commits that found the block dirty, and pages they wrote | 4,460 and 1,550 / 4,476 and 1,565 (two boots) | 5,326 and 315 / 5,854 and 81 / 5,336 and 150 |
| `apps/share`, two cells, the last cell's wall, ms, three boots | 785 / 694 / 603 | 455 / 361 / 640 |
| `apps/share`, eight cells, the same | 1,657 / 1,374 / 2,425 | 1,672 / 1,433 / 2,970 |

A decoded store now waits as a store the host does not decode always
did: 17 to 72 commits found the block dirty for each that had a page to
write, where 3 did before, the rest empty revisions after an opening
that came to nothing. `apps/share` does not show it, with two cells or
eight (the third boot of each was slow on both).

## 2026-11-10, apps/bench runs again, and what a Memory object costs to fill

`apps/bench` (docs/m2.md 7) stopped at "a Memory object of the whole
pool" since lang B2 (`9e51515`), where `cell_image_load` began to take
every cell's image from the pool: a cell's own image is in the pool
before the cell runs, so `MEM_CREATE` of `SYS_MEMORY_POOL_SIZE` is
`SYS_E_FULL` for every cell (`object_create_memory`, `sv/cap.c`), whatever
the pool's size. The app now asks for the 64 MiB it fills. Nothing in
`sv` or the runtime changed. Apple M5 Max, macOS 27.2, the Garden image
(Linux 7.3.3) under Virtualization.framework with nested virtualization,
a 4 KiB host page, `thp_anon=2M:always`, four CPUs, every boot on a clone
of the store (`incognito=1`). Six runs on `main` at `ff60cee` with the
app's change; the column beside them is the last whole run of the app,
K5 steps 2 to 4 above ("After"), and K5 step 1 where that has no row.

| `apps/bench`, µs | K5, the last rows | six runs, lowest to highest |
|---|---|---|
| a flush alone, the table changed | 12,285 | 11,073 to 12,703 |
| fill 64 MiB, a Memory object | 38,283 to 39,255 (the 16 KiB table above, 4 KiB columns) | 433,946 to 438,137 |
| `SPACE_MAP` of 32 blocks without revisions | 22,472 | 20,259 to 48,768 |
| fill 64 MiB, a space | 43,849 to 68,336 | 42,905 to 67,321 |
| `COMMIT` of 32 blocks without `SYNC` | 50,356 and 51,177 | 46,191 to 53,863 |
| first store to each of 32 blocks after a commit | 10,479 to 11,234 | 9,477 to 12,928, and 32,255 in the first run |
| `COMMIT` of 32 blocks with `SYNC` | 69,060 and 73,601 | 62,076 to 72,681 |
| `COMMIT` of 1 block without `SYNC` | 388 to 422 | 417 to 502 |
| `COMMIT` of 1 block with `SYNC` | 10,815 (step 1) | 9,244 to 9,830 |
| fill 512 MiB, a space | 246,223 (step 1, before the shadows) | 341,048 to 358,209 |
| `COMMIT` of 256 blocks with `SYNC` | 443,038 to 513,586 | 490,513 to 506,360 |
| `SPACE_MAP` of 32 blocks, read and hashed | 41,105 to 50,760 | 28,241 to 70,192 |
| `SPACE_MAP` of 256 blocks, read and hashed | 410,729 to 560,193 | 491,758 to 553,962 |
| the cell's wall, ms | | 2,373 to 2,412 |

One number moved, and not by the app's change: the fill of 64 MiB through
a Memory object takes 434 to 438 ms where it took 38, which is the
number from before huge pages (438 to 459 ms, M2 step 8 above): one
stage-2 fault per 4 KiB page, 16,384 of them at about 27 µs. KVM maps a 2 MiB stage-2
block only where the memslot's host address and its IPA agree modulo
2 MiB. The object's IPA is the window's start, `0x80000000`, and its
host address was the pool's start, which `vm_alloc_host` aligns to
2 MiB, while the app had the whole pool. Now the image is in front of
it: `apps/bench`'s 108,080 bytes take two units of 64 KiB, and the
object is at the pool's start plus 128 KiB. The check, a scratch build
not committed: the same app with a Memory object of 2 MiB less 128 KiB
created first and never mapped, so that the 64 MiB object starts 2 MiB
into the pool: 38,785 and 37,157 µs, two runs.

What to take from it: since lang B2 no Memory object a cell maps is
backed by stage-2 blocks unless its place in the pool and its place in
the window happen to agree modulo 2 MiB. Before it the first object of
a run did, which is what `apps/bench` measured, and a later one only by
the same chance. A cell's first touch of such an object costs a
nested fault per 4 KiB page, 6.8 ms a MiB here: a compositor's client
image, a scene ring, an image loaded through the gateway. `sv` choosing
an object's place in the pool and in the window so that the two agree
is a change of its own, not made here. The space's rows are where K5
left them; the fill of 512 MiB has no row after the shadows to compare
with, and is in proportion to the fill of 64 MiB. `apps/hello` on the
same build: 33,534 ns per synchronous round trip, 37 ns per batched op,
one run; the doorbell path is untouched by this change.

## 2026-11-10, Memory objects on stage-2 blocks again

The entry above found that a cell's first touch of a Memory object costs
a nested fault per 4 KiB page since lang B2. The change: an object of a
block (2 MiB) or more starts on a block of the pool
(`object_create_memory`, `sv/cap.c`), and a mapping of a block or more,
a Memory object's or a frame buffer's, gets the next IPA in the cell's
window region that agrees with its host address modulo the block
(`window_place`, `sv/cell.c`), which is the condition under which KVM
maps a 2 MiB page of the host's as one stage-2 block. Smaller objects
and mappings are placed as before. The doorbell and the ring are
untouched; `MEM_MAP` and `DISPLAY_MAP` return other IPAs than they did.
Apple M5 Max, macOS 27.2, the Garden image (Linux 7.3.3) under
Virtualization.framework with nested virtualization, a 4 KiB host page,
`thp_anon=2M:always`, four CPUs, every boot on a clone of the store
(`incognito=1`). Before: `main` at `e42ef4c`; after: the change on it.
Two boots a side unless it says otherwise, the same hour; the machine
ran other work meanwhile, and the afternoon's "before" is slower than
the morning's in the entry above.

| Measurement | Before | After |
|---|---|---|
| `apps/bench`: fill 64 MiB, a Memory object, the cell's first | 434 to 438 ms, six boots that morning; 488 ms, one boot | 42.1, 39.0, 39.9 and 40.0 ms, four boots |
| a scratch cell, not committed, that maps an object of 64 KiB first: the IPA of its 64 MiB object | `0x80010000` | `0x80200000` |
| the same: fill 64 MiB | 506.7 and 504.4 ms | 42.1 and 42.3 ms |
| a READ clone of that object mapped beside it, a second memslot on the same memory: every word read | 488.2 and 481.6 ms | 28.8 and 27.8 ms |
| an object of 2 MiB, created and mapped after one of 1 MiB: fill | 15.7 and 15.6 ms | 1.4 and 1.5 ms |
| an object of 6 MiB less 64 KiB: fill | 47.6 and 46.7 ms | 18.4 and 19.6 ms: two blocks, and 496 pages of a tail that is no whole block |
| an object of 1 MiB: fill | 7.6 and 7.3 ms | 8.4 and 8.1 ms: pages, as it holds no block |
| `apps/scenebench` beside the compositor: `RESOURCE` of 4,000 KiB sent, the client's first touch of the image's object | 38,082 µs, one boot | 19,582 and 19,902 µs: one block and 488 pages |
| the compositor's hash of that image, its own first touch of the mapping | 33,038 µs | 14,675 and 14,918 µs |
| `apps/rects` beside the compositor, `frames=3` | `a595d1d4f6dd2afa` | the same |
| two `apps/rects` beside it | `2b81c474e20559c1` | the same |
| `apps/clicker` beside it, `input=apps/clicker.input frames=250`, frame 200 | `dc8f576116b3719d` (lang B2 above) | the same |
| `apps/hello`, ns per synchronous round trip; per batched op | 32,754; 35, one boot | 30,699; 33, one boot |

What it costs: the bytes of the pool between the end of the last object
and the next block, and the IPAs of the window region likewise, in front
of each object or mapping of a block or more, less than a block each
time and never handed out. In `apps/bench` that is 1,920 KiB of the
pool, behind the image's 128 KiB, and none of the window, where the
object is the first mapping; in the scratch cell 1,856 and 1,088 KiB of
the pool and 1,984 and 1,088 KiB of the window for five objects of
73 MiB. The pool and each cell's window
region are 512 MiB and neither is given back, so the worst case, objects
of exactly one block each behind an object of one unit, holds half as
many of them as before. An object whose size is not whole blocks keeps a
tail of pages: `sv` does not round the object up to cover it, which
would cost the pool as much again.

What to take from it: a store's first touch of a Memory object of whole
blocks is 0.6 to 0.75 ms a MiB where it was 6.8 to 7.9, whatever was
created or mapped before it, which is where it stood before lang B2 for
the one object `apps/bench` measured; a load's through a second mapping
of the same memory is 0.43 to 0.45 where it was 7.5 to 7.6. An object
of a block or more that is not whole blocks pays for its tail by the
page as before: 3.1 to 3.3 ms a MiB for the one of 6 MiB less 64 KiB.
`apps/memory` now ends the run if an object of two blocks is not mapped
on a block boundary, so the placement cannot be lost without a test
saying so; the time is `apps/bench`'s to show. Not
measured: a 16 KiB host, whose stage-2 block is 32 MiB and which this
change neither helps nor hurts, and the Pi.

## 2026-11-10, K1, the frontier's block never marked free

docs/kv.md 4: `kv_compact` no longer marks the block the frontier is in
free (with every root empty it did, and the next pages went into a block
marked free); a put that could add a level past `KV_DEPTH_MAX` fails
first; `root_collapse` takes one step. The compaction gains one bit test,
a put at fewer than `KV_DEPTH_MAX` levels one comparison. Apple M5 Max,
macOS 27.2, the Garden image (Linux 7.3.3) nested under
Virtualization.framework, 4 KiB host pages, every boot on a clone of the
store (`incognito=1`). `apps/kvbench`, `main` at f5553e1 and this change
turn and turn about, three turns; no other `vzrun` or `gmake` ran, but the
load average was 7 to 10 from a stress test that had just ended.

| Measure | Before | After |
|---|---|---|
| 10,000 small entries put and `kv_commit`, µs | 2,019 / 2,063 / 2,051 | 2,060 / 2,009 / 2,037 |
| 1,000 small transactions, each one put and `kv_commit`, µs | 13,883 / 14,883 / 14,600 | 13,863 / 14,752 / 16,751 |
| 100 MiB of 4,080-byte values put and `kv_commit`, ms | 113 / 112 / 133 | 133 / 117 / 118 |
| half of them deleted and `kv_commit`, ms | 15 / 15 / 15 | 15 / 15 / 15 |
| `kv_compact`, ms | 47 / 47 / 44 | 56 / 48 / 48 |
| the compaction's `cell_commit` with `SYNC`, ms | 60 / 56 / 60 | 60 / 57 / 71 |

Each pair of turns overlaps but for one high number on either side, which
a bit test and a comparison do not make: the change costs nothing
measurable here.

After the review of this change (a put and a delete now walk to the leaf
before they ask the allocator for room, so that a refused one grows
nothing), `apps/kvbench` again, `main`'s library and this one turn and
turn about, three turns, the machine quiet: 10,000 small puts 2,206 /
2,092 / 2,017 µs against 2,286 / 2,194 / 2,100; 1,000 small transactions
15,135 / 14,453 / 28,583 µs against 15,548 / 31,401 / 15,227, one
outlier a side; the 100 MiB put 134 / 110 / 110 ms against 127 / 111 /
127; the deletes 15 / 15 / 14 ms against 14 / 14 / 14; `kv_compact` 47 /
47 / 47 ms against 47 / 47 / 43. The order of two calls costs nothing
that shows.

## 2026-11-10, a send and its WAIT in one doorbell

docs/mailbox.md 3 and its decision 19: `cell_msg_send_wait`, a `MSG_SEND`
and a `WAIT` as two slots of one doorbell, and a `WAIT` that does not
park after a refused send of its doorbell; `op_wait` and `serve` are on
the cell-to-`sv` path. Apple M5 Max (Mac17,7), macOS 27.2, the Garden
image (Linux 7.3.3) nested under Virtualization.framework, 4 KiB host
pages, 4 CPUs, every boot on a clone of the store (`incognito=1`), three
boots each. Before: `main` at 4b46383. After: this change.

| Measure | Before | After |
|---|---|---|
| `apps/ping` with `apps/pong`, standing, ns per round trip | 105,943 / 106,179 / 104,136 | 103,671 / 103,535 / 104,589 |
| the same, batched: the send and the `WAIT` in one doorbell in both cells | no call for it | 99,220 / 98,308 / 99,250 |
| the same, counted | 104,635 / 102,926 / 107,231 | 104,217 / 103,874 / 104,047 |
| ping and pong, exits per cell | 4,029 and 4,009 for 2,000 round trips: two a round trip each | 5,038 and 5,011 for 3,001: two a round trip each standing and counted, one each batched |
| `apps/hello`, sync, ns per round trip | 29,419 / 29,191 / 29,320 | 29,389 / 29,480 / 30,737 |
| `apps/hello`, batched, ns per op | 31 / 32 / 31 | 32 / 31 / 34 |
| `apps/hello`, exits | 1,001,035 | 1,001,035 |
| `apps/channel` beside `apps/wait`, exits | 242 | 257: the new checks' doorbells |

The exits of a round trip halve, four to two, and two is the floor: every
transfer between cells leaves through `sv`. The time falls by 5 µs, not
by the 58 µs two exits cost, because the two saved were not on the path:
the cells run on two CPUs, and each side's `WAIT` ran while the other
side worked. What is on the path, before and after, is two exits and two
wakes of a thread asleep on another CPU. Hello is where it was: one
compare a slot in `serve` and one in a `WAIT` that finds its CQ empty.
The after column is the head after the review's first round (the rule by
the doorbell's latest send, `cell_wait` returning the 0); the head before
it gave 96,700 / 97,826 / 96,396 batched against 105,143 / 103,816 /
107,334 standing, and hello 29,602 / 28,976 / 28,990 and 31 / 31 / 32.

The spike that led here measured the parts, on the same machine with a
prototype that is not in the tree (three boots, three passes of 1,000
round trips a boot, medians): an exit, 29.2 µs; the batched round trip,
98.2 µs; the same with both cells' threads pinned to one CPU, 63.1 µs,
and today's two-doorbell round trip pinned so, 121.3 µs, its four exits
in a row; the batched round trip with `sv` running the receiver's vCPU
on the sender's thread in place of the wake, 58.8 µs on any placement.
So a wake across CPUs is about 20 µs here, (98.2 - 58.8) / 2, an IPI
through the Mac's hypervisor, and a switch on one CPU about 2.4. A call
op, the caller parked until the callee's reply, was 102.1 µs with the
callee woken on its own thread and 62.6 with the caller's thread running
the callee's vCPU: nothing the batched form does not reach without the
op. On a Raspberry Pi an exit is single-digit microseconds and a wake a
native IPI; neither is measured.

## 2026-11-10, the ring drained at the doorbell and at a parked WAIT's resume only

docs/mailbox.md 3 and 4, decisions 19 and 17: `cell_thread` served
whatever was pending after every exit of a cell, so a slot pushed ahead
of its `WAIT` was served at a store to a closed space window, a load
from the doorbell page or a stop's kick, and the `WAIT` no longer found
its refusal in its own doorbell. Now `sv` drains at the doorbell's store
and when a `WAIT` that parked resumes; after every exit the loop tests a
flag of `sv`'s own where it compared the ring's head, in the cell's
memory, with its tail, and reads the head only at such a resume. Apple
M5 Max (Mac17,7), macOS 27.2, the Garden image (Linux 7.3.3)
nested under Virtualization.framework, 4 KiB host pages, 4 CPUs, every
boot on a clone of the store (`incognito=1`), three boots each, before
and after by turns on one kernel and one set of app images, only `sv` in
the initramfs differing. Before: `main` at 512580a, measured at PR 60's
head (41e9459), the same code. After: this change. The Mac was not idle: other sessions
booted Garden images and built beside these, its load average between 5
and 6 throughout.

| Measure | Before | After |
|---|---|---|
| `apps/ping` with `apps/pong`, standing, ns per round trip | 107,794 / 102,800 / 117,744 | 101,711 / 101,889 / 101,786 |
| the same, batched | 91,221 / 90,624 / 91,109 | 91,403 / 91,895 / 90,808 |
| the same, counted | 102,315 / 102,354 / 103,176 | 102,021 / 102,310 / 101,543 |
| ping and pong, exits per cell | 5,031 to 5,037 and 5,005 to 5,011 | 5,036 to 5,037 and 5,009 to 5,011 |
| `apps/hello`, sync, ns per round trip | 30,236 / 30,260 / 30,000 | 31,324 / 30,207 / 30,080 |
| `apps/hello`, batched, ns per op | 32 / 32 / 32 | 34 / 33 / 32 |
| `apps/hello`, exits | 1,001,035 | 1,001,035 |
| `apps/channel` beside `apps/wait`, exits | the new check fails | 261: two loads from the doorbell page and two doorbells more than PR 60's 257 |

Nothing moved: the exits are the same and the times are within what
three boots on a busy Mac spread. The 117,744 standing is one boot's
first pass, and a first set of hello boots, taken while another
session's work raised the load average to 18, is not in the table:
30,883 / 30,783 / 30,887 before and 36,989 / 31,525 / 30,942 after, the
36,989 the boot under that load; the table's set was taken after it, the
changed `sv` first in each pair. What a program can see of the change
is when a slot it pushed is served: at its doorbell, and never before.

## 2026-11-10, the hand-off: a waiting cell's thread runs the cell it woke

docs/m3.md 2, "The hand-off": when a doorbell ends with its cell parked in
`WAIT` and made exactly one other cell runnable, the thread that served
it runs that cell's vCPU in place of waking its thread. No change in
`cell/sys.h` or the cell runtime. Mac17,7, Apple M5 Max, macOS 27.2
(26B123); the Garden image, Linux 7.3.3, 4 KiB host pages, 4 CPUs and
2,048 MiB, nested under Virtualization.framework; every boot with
`incognito=1`. Before: `main` at 512580a, the send and its `WAIT` in one
doorbell merged. After: this change on it. One checkout and one set of
app images, booted turn and turn about on the initramfs of either `sv`,
so the two columns of a row differ by `sv` alone. Three boots a side;
`apps/handoff` makes three passes of 1,000 in a boot, so its rows are the
median of nine with the lowest and highest. The load average was 4 to 5.

| Measure | Before | After |
|---|---|---|
| `apps/hello`, sync, ns per round trip | 32,246 / 30,749 / 31,214 | 31,689 / 30,746 / 31,283 |
| `apps/hello`, batched, ns per op | 35 / 33 / 33 | 36 / 33 / 33 |
| `apps/hello`, exits | 1,001,035 | 1,001,035 |
| `apps/ping` with `apps/pong`, standing, ns per round trip | 102,618 / 101,811 / 102,707 | 115,201 / 101,539 / 101,537 |
| the same, batched: the send and the `WAIT` in one doorbell in both cells | 92,627 / 94,106 / 93,522 | 63,216 / 62,674 / 62,082 |
| the same, counted | 101,785 / 101,353 / 102,486 | 103,771 / 101,352 / 100,926 |
| ping and pong, 30 more boots a side: standing, median (lowest to highest) | 100,752 (99,737 to 126,717) | 100,889 (99,561 to 115,666) |
| the same, batched | 93,102 (66,476 to 94,377) | 61,397 (60,785 to 68,547) |
| the same, counted | 100,497 (99,391 to 127,187) | 100,766 (99,953 to 111,561) |
| ping and pong, exits, over those 30 | 5,032 to 5,038 and 5,008 to 5,011 | 5,032 to 5,038 and 5,010 to 5,011 |
| ping and pong, `sv`'s line | none | 1002 taken on all 33 boots: the greeting, the pair behind a refused send and the 1,000 round trips of the batched pass; nothing recalled, ended by a stop or refused |
| `apps/handoff`, an exit (a NOP), ns | 30,928 (30,438 to 32,890) | 31,558 (30,911 to 33,252) |
| `apps/handoff`, a round trip, a `MSG_SEND` and a `WAIT` in two doorbells a side, ns | 101,921 (100,358 to 107,027) | 103,484 (102,077 to 116,910) |
| `apps/handoff`, a round trip, both in one doorbell a side, ns | 93,211 (92,713 to 95,166) | 63,211 (61,676 to 67,002) |
| `apps/handoff`, a third cell's message to a lender and the lender's answer back, while the borrowed cell computes, µs | 113 / 120 / 115: the lender's thread is asleep and is woken | 131 / 127 / 133: the lender's thread is in the borrowed vCPU and is kicked out of it |
| `apps/handoff`, the lender's `COMMITTED` after a commit without `SYNC`, into the borrowed cell's 100 ms of computing, ms | 21 / 20 / 21 | 21 / 20 / 20 |
| `apps/handoff`, `sv`'s line | none | 3006 taken, 2 recalled for an event, 1 ended by the lender's stop, 1 by the borrowed cell's, on each of these boots and on 40 in a row before the rebase |
| `apps/handoff` with `compositor=0`, `sv`'s line | none | 1 taken, 1 ended by the Display's holder, 200 refused for the holder, on 21 boots in a row before the rebase and one after |

What to take from it. A round trip with the send and the `WAIT` in one
doorbell a side is two exits and nothing else: 61.4 µs over 30 boots of
ping and pong where it was 93.1, and 63.2 in `apps/handoff` beside an
exit of 31.6 where it was 93.2 beside 30.9. The two wakes of a thread
asleep on another CPU are gone, 16 µs each on these boots (the spike of
the same morning saw 19.7, on boots whose batched round trip was 98 µs).
The round trip in two doorbells a side is what it was, 100.8 against
100.9 over the 30 boots: a doorbell that does not end in a `WAIT` slot is
served as before, wake for wake, and a doorbell that is only a `WAIT`
wakes nobody. `apps/hello`'s exit and its batched op are what they were:
what a doorbell costs more is a look at its last slot. The first boot of
the three in the after column fell on a slow stretch of the machine,
which its exits show, 31.5 to 33.3 µs, and with them its two-doorbell
rows, 109 to 117 in `apps/handoff` and 115 in ping; the 30 boots are the
better measure of that path. One boot of the 30 on `main`'s `sv` made the
batched pass in 66.5 µs: the kernel had both cells' threads on one CPU,
where a wake is a switch, which the spike measured by pinning them, 63.1.

What the hand-off costs is on the other side of it: an event for a cell
whose thread is lent takes about 15 µs longer to be answered than one
for a cell asleep (127 to 133 µs against 113 to 120 here, 125 to 133
against 112 before the rebase), since the thread has to leave a nested
guest by a signal before it can serve its own cell, where a wake is an
IPI to an idle CPU.
That is paid once a lend, by a cell that sent and waited for one cell and
then heard from another first.

Before the rebase onto the batched form, against `main` at 48230ba with
`apps/handoff` pushing its two slots by hand, the same three boots a side
gave the same picture: hello 30,867 / 29,571 / 30,893 before and 30,971 /
29,281 / 30,958 after; one doorbell a side 93,531 (93,129 to 95,619)
before and 61,541 (61,093 to 61,850) after, beside an exit of 30,935 and
30,756; two doorbells a side 102,020 and 102,019.

The spike's unexplained run. One boot of `apps/ping` with `apps/pong`
under the spike's `handoff=1` took 186 µs a round trip with 3,975 exits,
where 110 and 4,029 were usual, and did not recur in its 18 boots. It did
not recur here: 90 boots a side of ping and pong before the rebase, when
ping had no batched pass, 60 of them on the build before the kick's
barrier and the assertions on who ends a lend, and the 33 a side of the
table; the highest standing or counted pass of all 246 boots was 127.2
µs, on `main`'s `sv`. Two things bound it. First, the standing and the
counted pass take no hand-off and no wake of theirs moves: before the
rebase `sv`'s line was absent on all 90 boots of this change, and since
it the count is the batched pass's and the two pairs before it, 1002 on
every boot. None of the other doorbells both wakes a cell and ends in a
`WAIT`. The spike put off every doorbell's first wake to the doorbell's
end; this change does not. Second, the run's signature, a slow round trip
with fewer exits, is what contention for the VM's CPUs looks like on
`main`'s `sv` as much as on this one: a vCPU that was not running when
its peer's answer arrived finds the event on its queue and never rings
its `WAIT`. Ping and pong beside four `apps/hello` in one VM, six busy
threads on four CPUs, three boots a side, before the rebase: 383,969
standing with 4,028 exits, 174,325 with 4,020 and 3,984, and 175,023 with
4,009 and 4,001 on `main`'s `sv`; 192,775 with 4,013 and 4,003, 198,374
with 4,019 and 4,006, and 368,321 with 4,029 on this one. With all 18
cores of the Mac busy: 124,646 to 145,645 on `main`'s, exits down to
4,023 and 4,002, and 97,533 to 153,034 on this one, eight boots a side.
The spike's machine ran other sessions' builds beside its boots. The run
is taken to be that; it was not reproduced to the number.

After the review's first round: a kick no longer has `sv` drain the
kicked cell's ring (a recall that fell between a slot's head and its
doorbell ended the run at the doorbell, which `apps/handoff`'s borrowed
cell now provokes on every boot by ringing 100 ms after its push), and a
cell that ends on a borrowed thread frees its slot in the same hold of
the lock. The first is the rule that the change above this one put on
`main` the same day, drains at the doorbell's store and at a parked
`WAIT`'s resume only, which this change is rebased onto and takes as it
is; the numbers of this paragraph are from before that rebase, when the
turn also drained after an access. That
head against `main` at 512580a again, turn and turn about, the machine
quieter (load average 3.5): hello 30,448 / 28,718 / 28,595 before and
28,725 / 28,842 / 28,744 after, 33 / 31 / 31 and 31 / 31 / 31 batched;
ping and pong over 15 boots a side, standing 103,480 (102,000 to
115,273) and 103,783 (101,778 to 117,741), batched 96,285 (95,980 to
96,843) and 57,463 (57,072 to 58,707), counted 102,434 (101,486 to
104,065) and 102,410 (101,421 to 103,506); `apps/handoff`, an exit
30,523 and 28,715, two doorbells a side 101,618 (97,229 to 123,608) and
103,547 (101,927 to 109,863), one doorbell a side 96,104 (88,898 to
102,366) and 57,510 (57,218 to 60,302), the third cell's message
answered in 112 / 111 / 152 µs and 126 / 129 / 130. `apps/handoff`'s
lines as in the table on 40 boots and 20 in a row. Ping and pong's line
said 1002 on 16 of these 18 boots and 1001 on two, both of them boots
with a slow standing pass and fewer exits: pong was not yet waiting
again when one of ping's two pairs before the passes came, which no
boot of the first 33 showed and nothing rules out.

After the review's second round a borrowed cell that is stopped and
parks in one hold of the lock is ended (its own thread was not woken),
and `apps/handoff` has a seventh pair for it, so that its line reads
3007 taken, 2 recalled for an event, 1 ended by the lender's stop, 2 by
the borrowed cell's, on 40 boots in a row, the holder's line on 20. The
change is two compares where a lend ends and one where it begins. Ping
and pong on that head against `main` at 512580a, 40 boots a side:
standing 103,542 before and 103,743 after, batched 96,363 (95,800 to
100,167) and 57,507 (57,174 to 58,029), counted 102,292 and 102,273;
hello 28,635 and 31. A standing or counted pass slower than 112 µs, the
two threads on one CPU for it, on 3 boots of the 40 on `main`'s `sv` and
on 3 of the 40 on this one: the hand-off does not make that placement
more frequent. 1001 in place of 1002 on 3 of the 40.

Rebased onto `main` at f73f42c, the ring drained at the doorbell and at
a parked `WAIT`'s resume only: that rule replaces this change's own
first fix, so a turn no longer drains after an access either. Against
that `main`, turn and turn about, the load average 4 to 7 from other
sessions: hello 30,182 / 30,932 / 29,700 before and 31,248 / 30,793 /
29,812 after, 31 / 34 / 33 and 34 / 34 / 32 batched; ping and pong over
20 boots a side, standing 103,087 (100,105 to 115,334) and 103,339
(99,060 to 128,411), batched 91,927 (89,095 to 103,941) and 61,361
(58,710 to 62,344), counted 103,128 (99,436 to 110,793) and 104,161
(99,419 to 117,095); `apps/handoff`, an exit 30,506 and 30,954, two
doorbells a side 103,430 and 103,763, one doorbell a side 98,385 (95,602
to 99,192) and 61,757 (58,434 to 62,708), the third cell's message
answered in 119 / 112 / 112 µs and 131 / 128 / 134. `apps/handoff`'s
line on 30 boots in a row and the holder's on 15; the 28 sets of other
apps end as on that `main`'s `sv`.

Not measured: the Pi, where an exit is single-digit microseconds and a
wake a native IPI, so that the wakes are a larger share of a round trip;
more than two cells in a chain, where only the first hop is handed off.

## 2026-11-10, M7 A1: the GPU ring

docs/m7.md 3 and cell/gpu.h: the memory through which the cell that
holds the GPU and `vzrun` pass frames, a Memory object of three 2 MiB
pieces that `vzrun` maps from the Mac by guest-physical address, with a
console port for the knock that wakes a sleeping side. Three sets of
numbers: what this change's `apps/gpuring` prints, and the two spikes'
that the design rests on (branches `m7-s1-ring-spike` and
`m7-a1-ring-cell-check`, not merged, the full write-ups in their commit
messages). Apple M5 Max (Mac17,7), macOS 27.2, the Garden image
(Linux 7.3.3) under Virtualization.framework, 4 KiB host pages, 4
CPUs, 2048 MiB, every boot on a clone of the store (`incognito=1`). A
cell is a nested VM; `sv` is not. The Mac was not idle: other sessions
built and booted Garden images beside these.

**This change**, `./run.sh incognito=1 gpu=0 _build/apps/gpuring.bin`,
three boots. A round trip is `GPU_OPEN` out and `GPU_GONE` back, 16
bytes each way through the two queues, since this `vzrun` serves no GPU.

| Measure | Boot 1 | Boot 2 | Boot 3 |
|---|---|---|---|
| both sides awake, ns per round trip, 20,000 | 314 | 305 | 307 |
| `vzrun` asleep, the cell spinning for the answer, 500 | 37,495 | 37,686 | 71,528 |
| both asleep, a knock each way, 500 | 37,774 | 38,103 | 72,008 |
| back to back with the holder's receive (spin `GPU_SPIN_NS`, then sleep), 20,000 | 324 | 318 | 322 |
| the cell's exits for the run, 41,001 round trips | 1,055 | 1,054 | 1,054 |
| the GPU port, bytes in and out | 501 and 1,039 | 501 and 1,038 | 501 and 1,038 |

- A round trip with both sides awake costs a third of a microsecond and
  no exit: nothing of the ring's traffic leaves the cell.
- A sleeper makes it a hundred times dearer. The cell's knock is a
  message on the GPU Channel, one nested exit of about 29 us
  (`apps/hello`'s number), and the rest is `vzrun`'s wake-up.
- Both asleep costs the same as `vzrun` asleep alone, because the cell
  knocks and waits in one doorbell (`cell_msg_send_wait`): its wait runs
  beside `vzrun`'s work. With the wait a doorbell of its own, as the
  first form of the test had it, the same round trip was 83 us when 139
  of 500 found the cell asleep, against 39 us when 2 did.
- Boot 3's two sleeping numbers are twice the others', on every one of
  its 1,000 sleeping round trips and on none of its 40,000 waking ones:
  where the host put the threads for that boot, as the call spike saw
  for one pass (the entry of the batched send and WAIT above).
- `GPU_SPIN_NS` is 50 us from these: about one sleeping round trip, so
  that a reader that spins and then sleeps anyway has lost at most what
  the sleep costs.
- After the review's fixes (the pause when `vzrun` waits for room, the
  flag taken back after a wake, the piece proved one huge page in
  `/proc/kpageflags`) and with the test's flow-control step, three more
  boots: 305 / 309 / 305 ns awake, 37,554 / 37,506 / 37,714 with `vzrun`
  asleep, 38,060 / 37,832 / 37,750 with both asleep, 310 / 311 / 315
  back to back, and 1,057 or 1,058 exits for 181,001 round trips. The
  step opens 140,000 streams, takes no answer until the queue toward
  the cell is full, 131,072 of them, and for 30 ms after, and then
  finds every answer in order. A second review showed that the step's
  first form, which only sent before it took, never filled the queue:
  `vzrun` answers more slowly than the cell sends, and found no room
  0 times in three runs. With the step as it is now, three boots: 342 /
  309 / 298 ns awake, 37,878 / 37,714 / 37,869 with `vzrun` asleep,
  48,778 / 37,764 / 62,690 with both asleep, 1,058 exits each.
- A third review showed that the test's receive never looked at
  `closed`, so that a ring closed while the queue toward the cell was
  full left the cell asleep on an empty queue for ever. The last step
  is now that case: 131,072 streams answered and none taken, then the
  bad index. Three boots: 317 / 313 / 321 ns awake, 37,803 / 38,018 /
  72,079 with `vzrun` asleep, 66,324 / 38,415 / 72,552 with both
  asleep, 1,058 to 1,060 exits for 312,073 round trips. The sleeping
  numbers went between 38 and 72 us from boot to boot all day, the
  waking ones stayed within a tenth.
- On `main` with the hand-off of the entry above merged in, three
  boots: 313 / 312 / 316 ns awake, 71,166 / 37,924 / 37,759 with
  `vzrun` asleep, 90,852 / 38,112 / 38,155 with both asleep, 1,058 or
  1,059 exits. The ring's one cell wakes nobody, so the hand-off has
  nothing to do here.
- A boot without `thp_anon=2M:always` ends with `sv: gpu: the ring is
  not on huge pages`, in the reviewer's three boots and in one of ours.
- `apps/hello` after the change: 29,036 ns per sync round trip, 31 ns
  batched. `apps/compositor` with `apps/rects`, `frames=2`: the frames'
  hash as before, a595d1d4f6dd2afa.

**The spike before it (S1)**: `sv` itself on the guest's side, no cell.
Two 2 MiB pieces of `sv`'s own memory, a 1 MiB queue each way, 256 MiB
through the ring with a copy on each side, 16 MiB through a console port
alone; three boots.

| Measure | The ring | A console port alone |
|---|---|---|
| guest to host, bulk | 14.9 to 16.2 GiB/s | 3.2 to 4.2 GiB/s |
| host to guest, bulk | 14.6 to 15.1 GiB/s | 3.7 to 3.8 GiB/s |
| round trip, both sides spinning, ns | 364 to 367 | |
| round trip, each side asleep, us | 38.0 to 38.7 | 37.4 to 38.2 |

What keeps the ring where it is: after a write to
`/proc/sys/vm/compact_memory` with a gigabyte of small pages of which
every other one had been given back, of 4,096 small pages each, three
boots:

| Memory | Small pages moved |
|---|---|
| small pages, not locked | 3,936 / 1,093 / 3,936 |
| small pages, locked with `mlock` | 4,096 / 0 / 4,096 |
| huge pages, not locked | 0 / 0 / 0 |
| the ring, huge and locked | 0 / 0 / 0, and `vzrun` still read what `sv` wrote |

A huge page stays and `mlock` pins nothing, which is the kernel's rule
(mm/compaction.c, `skip_isolation_on_order`). `sv/gpu.c` therefore asks
for no memory of a special kind and checks each piece in the pagemap.

**The check between them**: the ring as an ordinary Memory object from
`sv`'s pool, not locked, in a cell's hands (`apps/ringcell` on the
spike's branch), three boots.

| Measure | |
|---|---|
| round trip, cell and `vzrun` both spinning, ns | 251 to 252 |
| cell to host, 256 MiB | 13.3 to 15.4 GiB/s |
| host to cell, 256 MiB, the cell checking every byte | 3.0 to 3.2 GiB/s, none wrong |
| the cell's exits for the run | 29 |

## 2026-11-10, M7 A1: Dawn in vzrun

docs/m7.md 2: `vzrun` links Dawn, a package of static libraries that
`deps/dawn/build.sh` builds apart and `make` fetches. The numbers are
the spike's (S2, branch `m7-s2-dawn-vzrun`, its commit message the full
write-up) and this change's, which agree. Apple M5 Max (Mac17,7), macOS
27.2, Apple clang 21.0.0, cmake 4.3.1, ninja 1.13.2; Dawn at
chromium/7895. Nothing here is on the cell-to-`sv` path.

| Measure | |
|---|---|
| the package built from nothing: clone, Dawn's fetch of its dependencies, compile | 135 s, 1.3 GB of sources |
| the same with the build tree there | 6 s |
| `libwebgpu_dawn.a`, `libdawn_wire.a` | 20.1 MB, 1.4 MB |
| the package, packed | 2,875,596 bytes |
| `vzrun` without Dawn, with it | 243,312 bytes, 10,184,032 |
| `make _build/vzrun` with the package present | 2.8 s |
| the same with the package fetched from blob.playbit.app first | 3.8 s |

`dawntest=metal`, before the VM starts: Dawn's wire server over a native
instance, driven through bytes by Dawn's own client. Three warm runs of
the spike and one of this change:

| Measure | The spike, three runs | This change |
|---|---|---|
| native instance and adapter, ms | 4.9 to 5.4 | 6.8 |
| adapter and device over the wire | 0.6 to 0.8 | 0.9 |
| WGSL compiled, compute pipeline made | 1.1 to 2.1 | 3.7 |
| two buffers made, 4 MiB written | 2.1 to 2.4 | 2.6 |
| compute pass, copy, 4 MiB mapped and read | 4.4 to 4.7 | 5.0 |
| the whole self-test | 14.1 to 16.1 | 20.5 |

- Every one of the million numbers came back squared. The job is
  4,196,200 bytes in 39 pieces, each a wire command or a chunk of one:
  the 4 MiB write is one command that Dawn cuts into five chunks, since
  it is larger than the 1 MiB the test's buffer allows. Without the
  data a command is 16 to 320 bytes.
- The first run ever took 107 ms, 96 of them in the last three rows:
  the system caches compiled Metal shaders, and a new shader pays that
  once.
- `dawntest=null`: every command taken and every answer back, 4.2 ms.
  The Null backend keeps no buffer contents, so no value is checked;
  what fails the test there is an error the device reports.
- After the review's fixes, with the server making no spontaneous
  callbacks so that everything runs on one thread: 16.9 ms on Metal and
  3.7 ms on the Null backend. Thirty runs of the two files under
  ThreadSanitizer: no report, where the reviewer had one in twenty
  before. A shader that does not compile: `self-test FAILED` on both
  backends, six device errors each.
- `apps/gpuring` with the hello's new field: `version 2, Dawn 7895`,
  ok. `apps/hello`: 31,559 ns per sync round trip, 34 ns batched, on a
  Mac busy with other sessions; `sv` and the cell runtime are untouched
  but for that field. `apps/compositor` with `apps/rects`: the frame's
  hash as before, a595d1d4f6dd2afa.

## 2026-11-10, S3, the boot space, restart and the way back

docs/source_plan.md S3: an instance with no image on its line boots a
root out of the boot space, `HALT` with `SYS_HALT_RESTART` has `sv`
execute itself instead of powering off, and a root that does not come up
is left for good (docs/source.md 9, docs/store.md "The boot space").
Nothing on the ring, the doorbell or the exit path changed; `HALT` reads
one more register, and a boot gains the choice of a slot. Apple M5 Max,
macOS 27.2, the Garden image (Linux 7.3.3) nested under
Virtualization.framework, 4 KiB host pages, the memory display.

`apps/hello`, `main` and this change built in two checkouts and run turn
and turn about on a clone of the store (`incognito=1`), in three sets.
Every run made 1,001,035 exits and 32 to 36 ns per batched op.

| Set | `main`, ns per round trip | This change |
|---|---|---|
| `main` at 48230ba, `main` first in each pair | 31,693 / 31,757 / 30,648 | 32,986 / 33,565 / 31,120 |
| `main` at 512580a, this change first | 30,629 / 30,408 / 30,367 | 31,107 / 31,470 / 29,999 |
| the same, six rounds, the order rotated | 31,015 / 30,368 / 31,982 / 30,861 / 30,869 / 29,636 | 31,401 / 30,424 / 31,737 / 30,645 / 31,402 / 29,965 |

The first two sets read this change higher in five pairs of six, by 0.5
to 1.8 µs. The one thing it adds to a test run's `sv` is 2 MiB of static
buffer for a slot, which moves `sv_cells` by that much in the binary and
is never touched, so the third set ran a third build beside the two,
this change with the buffer at 16 bytes: 30,858 / 30,573 / 30,447 /
31,418 / 30,849 / 29,157. Its means are 30,788 for `main`, 30,929 for
this change and 30,550 without the buffer, inside a spread of about
2 µs that each of the three has by itself: none that the buffer
explains. An independent review was reading files on the machine during
the second and third sets.

Six more pairs after the three rebases that followed, the order `main`,
this, this, `main` in each: on `main` at f73f42c 30,645 and 31,501
against 30,767 and 31,019; at e2fa9a4 31,155 and 30,706 against 32,602
and 33,116; at a006ce9 29,366 and 29,366 against 29,281 and 29,479.
Over all eighteen pairs this change reads 0.51 µs (1.7%) higher in the
mean, from 0.5 lower to 2.4 higher. Other sessions built and measured on
the machine through the day, which was not watched for; the last two
pairs, the lowest readings of the day on both sides, are level. Nothing
of the change runs on a round trip and the exits are the same to the
last one. What these runs leave open is a cost under half a microsecond
from where `sv`'s tables now lie, which neither the third set nor the
last pairs show.

A boot, from `garden boot` to the gateway's first pong, each on a fresh
VM:

| Boot | ms |
|---|---|
| a line of images, the compositor and the gateway | 279 / 295 / 297 / 301 / 314 |
| the boot space, the same two from the image cache | 281 / 288 / 289 / 298 / 299 / 299 / 302 / 303 |
| `garden try`: a clone of the store and the trial slot by `system=` | 259 / 267 / 286 / 329 |

A boot of the boot space reads and checks two slots, good to see whether
current is on trial and then current: 4 MiB read and 560 KiB hashed,
which the table does not show against a boot from a line.

An activation, timed from the Mac by a script that sends `ACTIVATE` and
then a ping every 5 ms, four in a row on one VM, the root's `sv` the one
running: init's `DONE`, after it wrote current and committed with
`SYNC`, at 21, 28 and 45 ms (one was lost with the restart); the
restarted gateway's first pong at 65, 68, 84 and 90 ms. Pings sent in
the first 25 to 47 ms got no answer; every later one did. `garden
activate` itself reports 626 to 648 ms, of which 500 is its wait for the
answer to a first ping that falls in that window. `garden stage`, the
pushes of images the cache holds included, 14 to 24 ms.

The trial before the step, a patch not in the tree that made `sv`
execute `/init` where it would power off, measured the parts: from the
decision to the next life's first line 28 to 39 ms, to the compositor's
first frame 72 to 84 ms. Not measured in the built step: the `execve`
by itself, an activation into a root that names another `sv` (two
executions; `garden activate` reports 631 to 634 ms for it, under the
same 500), `display=1`, and the Pi.

## 2026-11-10, L1, namespaces and files: the one-app build of an app in the language

docs/source_plan.md L1: the language's source is a tree, `src/`, a
directory a namespace and a file one definition, and `lang build src
apps.hello.main` compiles the program a function reaches where `lang
build apps/hello.g` compiled a file and the prelude (docs/lang.md 2,
"Namespaces and files"). The compiler now reads the whole tree on every
run, 124 files in 18 directories and 41,233 bytes today, and `make` runs
it for every app in the language when any file of the tree changed,
replacing an app's C only when it came out different. Nothing in `sv`
or the cell runtime changed. Apple M5 Max, macOS 27.2, the Mac shared
with other sessions; `_build/lang` is the build's own, with ASan and
UBSan. Timed around the process by a Python loop, five runs each
(seven of the compiler alone), sorted; `main` is df31075 in a worktree
of its own beside this one, measured in the same minutes.

| Measure | main | L1 |
|---|---|---|
| `make _build/apps/hello.g.bin` after its source was touched: `lang`, the C compiler, the link, `objcopy` | 224 / 230 / 234 / 243 / 248 ms (208 to 255 ms on 2026-11-09, above) | the same four steps after a definition was edited: 243 / 245 / 246 / 249 / 250 / 253 ms |
| the same, a file of the tree touched and the C the same: `lang` alone | does not exist: a touch is the row above | 103 / 104 / 107 / 107 / 107 ms |
| the same, nothing changed | | 12 to 14 ms: `make` and its three `find`s |
| `make _build/apps/clicker.g.bin`, 63 definitions | 356 / 359 / 363 / 374 / 380 ms | edited: 373 / 375 / 383 / 384 / 387 / 394 ms; touched: 111 / 113 / 114 / 116 / 123 ms |
| `lang build` alone, hello | 73 to 79 ms | 75 to 81 ms |
| `lang build` alone, clicker | 75 to 81 ms | 83 to 84 ms |
| `lang fmt src`, every file parsed, resolved and rendered | | 80 to 83 ms |
| `lang fmt` of one text, which reads no tree: what a start of the compiler costs | 70 to 77 ms | 76 to 77 ms |

A start of the compiler under the sanitizers is seventy of its eighty
milliseconds, so reading and parsing the tree is the three to eight on
top; the one-app build gained ten to twenty, the tree's read and the
stamp's `cmp`, `mv` and `touch`. An edit under `src/` runs `lang` for
all sixteen apps, since a file added anywhere between a name and the
root can change what the name means: that is sixteen of the 75 to 84 ms,
side by side under `make -j`.

The images against main's, from the whole build on each: fifteen of the
sixteen `.g.bin` are the same byte for byte, `clicker.g.bin` among them;
`fetch.g.bin` has the same size and differs in the numbers of its two
message types, which follow the order the program reaches them in.
Every app's transcript on the Garden image, one incognito boot each
(AGENTS.md 4's recipes), has main's lines but for the times: `hello.g`
31,421 ns per sync round trip and 34 ns per batched op (29,665 and 35 on
main the same hour; the image is the same file), and `clicker.g` beside
the compositor with `input=apps/clicker.input frames=250` its seventeen
lines word for word and frame 200 `dc8f576116b3719d`, the hash of
2026-11-09. The frame a scripted event lands in moves by one to three
from boot to boot of one image, on main as here (frame 100 was
`25ebcb11efb9e0ca` in three of main's four boots and `43f04d93e5f80ec1`
in the fourth, and two and two here), and `actors.g`'s three `sv` lines
about its workers' ends change order the same way; neither is the
change's.

A definition moved to another namespace and referred to by its new name
builds the same image: `ns` moved from `apps.hello` to a new
`apps.timing` and called as `timing.ns`, and `KIND_PRESENT` and `Frame`
moved from `apps.clicker` to a new root namespace `proto` and written
`proto.KIND_PRESENT` and `proto.Frame`; `hello.g.bin` and
`clicker.g.bin` came out the same byte for byte, and so did their C,
which names a definition by its bare name. The moves were undone.

`lang/test.sh`: 217 pass, the 169 of main and 48 in eight trees and three
texts for the rule, the two refusals, the two renderings and the files'
names.

## 2026-11-10, the wall clock from the host

docs/time.md: the wall clock is the kernel's `CLOCK_REALTIME`, which `sv`
steps to `vzrun`'s answers on the time port, where it was `time=<ms>` on
the kernel's line plus the monotonic clock since `sv` read it.
`SYS_OP_TIME` reads one argument more and its handler one other clock;
nothing on the ring, the doorbell or the exit path changed. Apple M5 Max,
macOS 27.2, the Garden image (Linux 7.3.3) nested under
Virtualization.framework, 4 KiB host pages, the memory display.

How a cell's clock was compared with the Mac's: `apps/time`, which prints
`SYS_OP_TIME` once a second, twelve times, with each console line
stamped by the Mac's clock as a script on `vzrun`'s output read it; before
the change an app not in the tree that printed the op's result twenty
times the same way. The difference includes the console's own delay,
about a millisecond, before and after.

| The Mac's clock minus the cell's | Before | After |
|---|---|---|
| from the first read, every line of a run | 243.3 to 243.4 ms; 254.6 to 254.8 ms in a second boot | 0.9 to 1.7 ms |
| after the VM was paused for 5.25 s | 5,505.0 to 5,505.1 ms, and so on for good | 0.9 to 1.4 ms: `sv` stepped +5,249.989 ms within the second |
| the same beside four `apps/hello` | not run | 1.2 to 1.9 ms: stepped +5,249.197 ms |

Before, the clock was behind by the VM's boot, which `time=` did not
cover, and by every stop of the VM since. The pause is `vzrun`'s
`pause=5`, `vm.pause()` three seconds in, and before the change a patch
that did the same. A sleep of the Mac was tried once, after the change
(below). The machine had slept 33,608 s in the 327 hours awake since its
boot.

| The time port | |
|---|---|
| an ask to its answer, at boot, twelve boots | 204 to 369 µs |
| the same in an idle instance, each minute, from an `sv` patched to print every answer | 142 to 501 µs |
| the same beside four `apps/hello`, after the pause | 285 µs |
| the clock's error after a step | at most half of that |
| the step each minute, that instance, five minutes | +0.529, +0.531, +0.417, +0.565, +0.463 ms: the guest's counter 7 to 9 parts in a million slow against the Mac's clock |
| the Mac's own correction of its clock against that counter (`ntp_adjtime`) | +6.64 parts in a million, 0.57 s a day |

What the port costs a boot. The console device that carries it is a
virtio device more for a run that had none of the other ports (a plain
`./run.sh <image>`); a run with a window, the agent, the peer or the GPU
port had the device already. The kernel's `Run /init` line, eight boots
each, turn and turn about, the same kernel and `vzrun` with the device
left out by an environment variable for the comparison:

| Boot to `Run /init` | ms |
|---|---|
| without the console device | 47.5 / 51.5 / 52.9 / 55.2 / 55.4 / 58.9 / 59.7 / 63.3, mean 55.5 |
| with it | 56.9 / 61.0 / 63.0 / 64.2 / 68.1 / 68.4 / 76.9 / 80.2, mean 67.3 |

About 12 ms, more than the 8.5 ms of M2 step 1 for a device. `sv`'s wait
for the first answer is the round trip above on top. One console device
for the terminal and the ports together would take it back and a
device's worth from every boot with a window; not tried.

The alternative, a real-time clock driver. Virtualization.framework
gives the guest a PL031 at 0x20050000. `CONFIG_ARM_AMBA`,
`CONFIG_RTC_CLASS`, `CONFIG_RTC_HCTOSYS` and `CONFIG_RTC_DRV_PL031` on
top of linux/garden.config: the driver's three lines span 0.09 ms of the
kernel's log, the clock is set 46.7 ms into the boot, the `Image` is the
same 4,782,088 bytes. It reads whole seconds: the cell's clock was 498
ms ahead of the Mac's in the one boot measured. Not kept (docs/time.md
8, decision 2).

`apps/hello`, one cell, on a clone of the store:

| | sync, ns per round trip | batched, ns per op | exits |
|---|---|---|---|
| before | 34,320 | 35 | 1,001,035 |
| after | 32,207 / 33,451 | 36 / 40 | 1,001,035 |

The same exits to the last one; the difference is the machine's, on
which other sessions ran through the hour.

A restart of `sv` (`garden activate` of a root with this `sv`): the next
life asked again and printed its line, round trip 317 µs; the kernel's
clock went through the `execve`, where the old `time=` was written
again for the next life. With a window (`garden boot background=1`):
round trip 209 µs. `vzrun` without a window, which now runs the main run
loop: 0.0% of a core after four idle minutes.

A sleep of the Mac, once, by its owner: an idle instance (`garden boot
incognito=1 offscreen=1`, the compositor and the gateway) booted at
13:57:10, the lid closed at 13:59:53. The Mac's power log (`pmset -g
log`) has it asleep in pieces, 13:59:53 to :56, 14:00:05 to :13, :22 to
:29 and :42 to :46, in dark wake between them, and fully awake at
14:00:40 and from 14:00:46 on.

| | |
|---|---|
| `sv`'s lines, read at 14:00:58 | `stepped +6080.716 ms, round trip 852 us`, then `stepped +3782.757 ms, round trip 221 us` |
| what the guest's counter lost in all | 9.86 s of the 53 s the lid was closed |
| a cell's clock at 14:01:12 (`garden load` of `apps/time`) | between two readings of the Mac's clock taken 53 ms apart, before and after the load |
| a step of 10 ms or more in the minute after | none |
| the port found closed, or an ask not taken | never |
| a ping to the gateway after the wake | 179 µs |

The minute's timer counts time awake and can have fired once between
the lid's closing and the read, so at least one of the two steps was
asked for by a notification. Which of the wake's and the clock's it was,
and when each step came, the console does not say: `sv`'s lines carry
no time.

Not measured: a sleep of hours, a change of the Mac's clock or zone
under a running instance (`TZ=Asia/Kolkata` and `TZ=Europe/Stockholm`
in `vzrun`'s environment gave `+05:30` and `+01:00`), and the Pi.

## 2026-11-10, M7 A1: the gpu cell and the streams

docs/m7.md 4 and 6: `apps/gpu` relays between its clients and the GPU
ring, and `vzrun` gives each stream a wire server of Dawn's. Nothing in
`sv` changed and nothing here is on the cell-to-`sv` path; the numbers
are what the relay costs a client. Apple M5 Max (Mac17,7), macOS 27.2,
the Garden image (Linux 7.3.3) under Virtualization.framework, 4 KiB
host pages, 4 CPUs, 2048 MiB, Dawn at chromium/7895 on Metal, every
boot on a clone of the store. The Mac was not idle.

`./run.sh incognito=1 gpu=0 _build/apps/gpu.bin _build/apps/gpuclient.bin
_build/apps/gpuclient.bin _build/apps/gpuclient.bin`. The client of
stream 3 asks Dawn for an adapter, a `GPU_WIRE` frame of 72 bytes, and
takes the answer, one of 648, in three ways: 200 times one after the
other, sleeping until each answer; 6,000 times before it takes an
answer; and 60,000 times as fast as it can write them, a request a
frame, which is more than its queue holds.

| Measure | |
|---|---|
| a request and its answer, one at a time, three runs in a row | 138 / 133 / 131 µs |
| the same over sixteen runs of the day, with one to three clients | 107 to 173 µs |
| a knock on the GPU port and a note to the client, per request one at a time | 1 and 1 |
| 6,000 answers, 3,888,000 bytes, through the queue of 2 MiB | every one, in order; 1 frame waited in the `gpu` cell for the client's room |
| 60,000 requests, 4.8 MB, through the client's queue of 2 MiB, six runs | 1,594 to 2,079 ms, 27 to 35 µs each; 17,983 to 32,328 of them waited for room |
| the same from two clients at once, two runs | 7,941 and 7,941 ms; 7,271 and 7,280 ms |
| exits for the whole run, the client and the `gpu` cell | 42,268 to 54,866 and 44,623 to 55,788 |

One at a time, every hop sleeps and is woken: the client's note wakes
the `gpu` cell, its knock wakes `vzrun`, which has spun its 50 µs out
since the last frame, and the `gpu` cell's note wakes the client;
only the `gpu` cell is still spinning when the answer comes. That is a
knock and a note per request, as counted, and the time is the sum of
those wake-ups, each of the size the ring's sleeping round trip has (85
to 100 µs for two on these boots) and a message round trip between
cells has (63 µs batched, `apps/ping` the same day). What Dawn takes for
the request itself was not measured apart.

The 6,000 pipelined requests, written into a queue with room, cost the
client 5 notes. The 60,000 do not fit: once the client's queue is full
it waits for room, every answer that arrives is a note that wakes it,
and it finds room for about one request more. So most of that part's
exits are a note and a wake-up per request, on both sides, and 27 to
35 µs is their price. One run of seven went another way: the whole
test in 978 ms with 2,215 notes from the `gpu` cell where the others
have 43,684 to 55,008, the two cells having found a rhythm in which the
client slept less often; nothing in the design asks for it. The test
sends a request a frame; a client that batches sends a frame's worth of
commands in one. The independent
review's own client sent 7,281 requests a frame and got 2.2 million
through in under five seconds, about 2 µs a request.

`apps/gpuring`, the transport alone, after this change: 303 to 331 ns
a round trip with both sides awake, 85 to 100 µs with both asleep, 1,061
exits for 312,073 round trips, as before it.

Not measured: a frame near `GPU_FRAME_MAX` through the relay by this
change's own test, which is copied twice in the `gpu` cell; throughput
in bytes; and anything with a device, which no client of this step can
ask for.
## 2026-11-10, the flush off the lock

A flush's writes and its two syncs are the flush thread's, outside `sv`'s
lock; only its begin, which copies the table, and its end hold it
(docs/m3.md 3). Before, the whole flush ran under the lock: on the
committing cell's thread for a `COMMIT` with `SYNC`, on the main thread
at the tick. The doorbell's path is as it was but for `COMMIT`. Apple M5
Max, macOS 27.2, the Garden image (Linux 7.3.3) nested under
Virtualization.framework, 4 KiB host pages, 4 CPUs, the memory display,
the disk in the `.full` synchronization mode, every run on a clone of
the store (`incognito=1`). The Mac was shared with other sessions, whose
load shows in the spread; "before" is main at 0349375 with `apps/stall`
added.

`apps/stall`: two seconds of NOP round trips, each timed, beside a cell
that commits one page in a loop. Five boots each, lowest to highest:

| `apps/stall`, a cell's round trips in 2 s | before | after |
|---|---|---|
| beside commits with `SYNC`: round trips | 1,289 to 1,576 | 27,323 to 49,167 |
| their mean | 1,274 to 1,557 µs | 41 to 73 µs |
| of 5 ms or more | 180 to 199 | 0 to 1 |
| of 1 ms or more | 182 to 200 | 16 to 165 |
| the longest | 12.4 to 22.3 ms | 2.4 to 17.3 ms |
| beside commits without `SYNC`, each waiting for its event: round trips | 15,540 to 21,349 | 29,288 to 53,352 |
| their mean | 94 to 129 µs | 37 to 68 µs |
| of 5 ms or more | 91 to 100 | 0 to 1 |
| of 1 ms or more | 118 to 181 | 3 to 90 |
| the longest | 9.6 to 15.3 ms | 1.1 to 10.6 ms |
| alone: round trips | 31,293 to 40,286 | 32,028 to 57,999 |
| their mean | 50 to 64 µs | 34 to 62 µs |
| of 1 ms or more, and the longest | 0 to 1, 0.3 to 1.3 ms | 0, 0.4 to 0.9 ms |

Before, one round trip in each flush waited for it: as many of 5 ms or
more as there were flushes. Three more boots after, on the change
rebased onto main at a0e0be0 and a quieter Mac: beside commits with
`SYNC` 47,190 to 50,894 round trips, 0 to 1 of 5 ms or more and 1 to 5
of 1 ms or more; beside commits without, 0 and 0 to 1. What is left
after is not the flush. With
the lock's holds timed per thread (a patch not in the tree, four boots)
the flush thread's longest hold was 93 to 276 µs, the begin with its
copy of 540,672 bytes or the end with its events. The committing cell's
thread holds the lock for more than 1 ms about once a commit, which is
the round trips of 1 ms or more: the commit's own work, of which the
window's close was up to 1.2 ms, the revision's write up to 0.45 ms and
the commit's line on the console up to 1.9 ms, and after it the window's
next open, up to 1.5 ms. That is docs/m3.md 4's refinement, not made
here. And about once a boot the same thread held the lock for 10 to
17 ms in a window's open or its close, where a memslot of the cell's VM
is deleted and made again: the round trips of 5 ms or more that are
left. The same holds, 12 to 17 ms, were in three of four boots of the
build before with the same timing in it, so they are not this change's;
what makes a memslot change take that long once in a few hundred is not
found.

The main thread, by the compositor beside `apps/slide` and `apps/stall`
(`compositor=0`), whose two seconds of motion fall into the commits with
`SYNC`. Three boots each:

| 124 frames beside commits with `SYNC` | before | after |
|---|---|---|
| `sv`: frame events read after their vblank, mean | 4,350 to 4,629 µs | 561 to 716 µs |
| the latest | 11.5 to 13.0 ms | 2.5 to 14.3 ms |
| the compositor's turns that began 4 ms or more after the vblank | 69 to 72 | 0 to 3 |
| `apps/slide`: frames of its 120 off the period by more than 2 ms | 9 to 26 | 0 |

The cost to the cell that commits, `main` and this change turn and turn
about, four boots each of `apps/bench` and `apps/space`, three of
`apps/race` with `apps/writer`:

| | before | after |
|---|---|---|
| `apps/bench`: `COMMIT` of 1 block with `SYNC` | 9.3 to 11.1 ms | 9.3 to 10.6 ms |
| of 1 block without, to its event, the cell waiting | 8.7 to 10.8 ms | 8.6 to 9.8 ms |
| `COMMIT` of 32 blocks with `SYNC` | 110 to 150 ms | 102 to 144 ms |
| a flush alone, the table changed, the boot's first | 22.6 to 38.9 ms | 27.9 to 47.5 ms |
| `apps/space`: the event of a commit without `SYNC`, at the wait | 9.3 to 13.9 ms | 9.2 to 11.9 ms |
| the same with the cell busy, at the tick | 18.4 to 19.1 ms | 18.1 to 19.4 ms |
| `apps/handoff`: the lender's `COMMITTED` into the borrowed cell's 100 ms | 30 to 35 ms | 32 to 42 ms |
| `apps/writer` beside `apps/race`, 100 rounds: rounds of 64 MiB per second | 42 / 52 / 51 | 165 / 196 / 186 |
| `apps/hello`, two boots: a round trip, a batched op | 33.4 and 35.8 µs, 37 and 35 ns | 31.8 and 32.5 µs, 34 and 36 ns |
| `apps/ping` with `apps/pong`: standing, batched, counted | 117 / 68 / 116 µs | 115 / 65 / 120 µs |

A commit with `SYNC` now wakes the flush thread and is woken by it, two
changes of thread more than before; they do not show in its time. The
writer beside the committer is the stall seen from a cell that works:
its first store to a block after a commit used to wait for the commit
and the flush behind it, and waits for the commit alone. It then
finished its 100 rounds when race had made 6 to 10 of its 20 commits,
the later ones finding nothing to write, so `apps/writer` fills 1,000
rounds now:
361 to 374 rounds per second over three boots, each of race's 20 commits
finding all 32 blocks written, 81 to 103 ms a commit at the median.

A cell that commits without `SYNC` back to back, never waiting, hears
of every flush: `apps/space` makes 227 to 240 such commits of one page
in a fifth of a second and takes 16 to 17 `COMMITTED` events meanwhile,
three boots. The change's first form kept one generation per cell and
told a cell only once its latest transaction was durable, which for
such a cell was never while it committed: the independent review's
probe counted 0 events in 2,274 commits in two seconds, against 82 in
949 on main.

A first run of the store's programs with this change fell into a busy
spell of the Mac, in which every flush took 25 to 32 ms and the run
three times its usual time: `apps/space`'s commit at the tick then had
its event after the 30 ms it allows, and `apps/handoff`'s lender its
`COMMITTED` after the borrowed cell's 100 ms. Both passed in every one
of the four boots each above and in the suite run again; the build
before was not run in that spell, so whether it would have failed there
too is not known.

Not measured: a drive whose `fsync` is a cache flush (the Pi), where the
flush is longer and the lock held no longer; the window (`display=1`);
several cells committing with `SYNC` at once, which share a flush by
construction and whose count of flushes was not taken; the store close
to full, where the extents of two flushes are pending instead of one.

## 2026-11-10, M7 B1: the surface

docs/m7.md 6: with a window and `gpu=1`, a stream of the GPU ring is
given the window's WebGPU surface, a `CAMetalLayer` that Dawn owns, and
is told the screen's ticks when it asks. `apps/gpugradient` is a client
of the `gpu` cell that draws a frame at every tick, 1,200 of them, from
bytes recorded from Dawn's own wire client: 616 bytes a frame in one
`GPU_WIRE`, then a `GPU_VSYNC`, then the wait for the tick's answer.
Nothing in `sv` changed and nothing here is on the cell-to-`sv` path.
Apple M5 Max (Mac17,7), macOS 27.2, a screen at 120 Hz, the Garden
image (Linux 7.3.3) under Virtualization.framework, 4 KiB host pages, 4
CPUs, 2048 MiB, Dawn at chromium/7895 on Metal, the surface 1280x800,
`PresentMode::Fifo`, every boot on a clone of the store. A missed tick
is a tick the client was told of two or more after the one before. In
the first two sets a tick was a call of the display link, which skips
some; since the third it is a refresh of the screen by the link's own
times. Two runs with each count, one after the other, read the same
(183 and 196 against 192 and 209), so the sets compare.

`./run.sh incognito=1 display=1 gpu=0 _build/apps/gpu.bin
_build/apps/gpugradient.bin`, the window in front or behind
(`background=1`), which made no difference that the runs show:

| Runs | Frames a second | Ticks without a frame, of about 1,250 |
|---|---|---|
| five, early in the afternoon | 115 to 118 | 11 / 14 / 27 / 27 / 43 |
| seven, later, the Mac's load average 6 to 7 | 106 to 112 | 84 / 92 / 95 / 101 / 124 / 144 / 148 |
| twelve, later still, the load average 4 to 5, of about 1,400 | 97 to 106 | 159 to 284 |
| the independent review's, between the second and third sets | 119 | 5 of 1,205 |

No gap was longer than one tick in any run but one, which had one of
two. The Mac was shared with other sessions through all of it, so the
sets differ by what else ran and by nothing in the code: the bytes
drawn were the same, and in the third set the first commit's `vzrun`
and the last's, run in turn, read alike (159 and 184 against 191 and
284). The load average does not order the sets; what does was not
found.

What the time goes to, from two runs of the first set with `vzrun`
timing itself (the timing is not in the tree):

| | |
|---|---|
| a tick to the `GPU_VSYNC` put on the ring for it | 12 to 13 µs |
| a tick to the client's next `GPU_VSYNC` request, the frame's commands before it | 0.93 to 0.99 ms, the mean |
| frames whose commands took `vzrun` over 3 ms | 54 and 84 of 1,200, the longest 8.6 and 8.9 ms |
| the longest time between two ticks delivered to `vzrun` | 13 and 21 ms |

So a frame normally leaves 7 ms of its 8.3 to spare, and what misses a
tick is a frame whose commands take most of a period in Dawn, after
which the request for the next tick, queued behind them, is a tick
late. The timing was of a whole `GPU_WIRE` frame, so where in it Dawn
waits, taking the layer's drawable or presenting it, is not told apart. Two variations, two runs each, in the first set's conditions:

| Variation | Ticks without a frame |
|---|---|
| the tick asked for before the frame's commands | 22 / 36 |
| `PresentMode::Immediate`, which does not wait for the screen | 8 / 10 |

Asking first does not help: `vzrun` is still inside the commands when
the tick comes. Without the wait for the screen about a third of the
misses remain, which are the path from a tick to the client and back:
`vzrun`, the `gpu` cell and the client each sleep and are woken, four
wake-ups through the VM. The display link also skips: 13 and 21 ms
between two ticks is a tick or two not delivered, which the count does
not see.

Acceptance 7 of docs/m7.md asks for one tick in 300. This is one in 240
in the best run and one in 5 in the worst.

The wait is on the one thread that serves every stream. The review
measured what that costs another client, with a throwaway cell that
presents 600 frames as fast as it can beside `apps/gpuclient`: its
frames took 9.6 ms each, and `gpuclient`'s request and answer 28.5 ms
where they take 0.14 ms alone and 0.28 beside the gradient that waits
for ticks.

The self-test's job, `dawntest=surface`, without a VM: shader, render
pipeline and the configured surface in 3 ms with the system's shader
cache warm and 57 ms the first time; four frames drawn and presented in
26 to 27 ms; a row of a fifth read back, every pixel within 2 of 255 of
the shader's arithmetic, and a wrong expectation put in its place
failed the test.

The picture in the window was seen by a person, once: the gradient,
moving. No capture was taken, which the session that built it could
not do, and the self-test's readback is of a layer in no window.

Not measured: the time from a tick to the frame on the glass; a screen
at 60 Hz; an idle Mac.

## 2026-11-10, the virtio devices probed side by side

`driver_async_probe=virtio-pci` on the kernel's line, which `run.sh` and
`garden boot` now write: the kernel probes the virtio devices at once
where it probed them one after another. Nothing on the ring, the doorbell
or the exit path changed. Apple M5 Max, macOS 27.2, the Garden image
(Linux 7.3.3) nested under Virtualization.framework, 4 KiB host pages,
every boot on a clone of the store, other sessions at work on the
machine.

Where the boot went. The kernel's log of one boot with four devices (the
store, the share, the entropy device, one console device), from each
`virtio-pci ...: enabling device` line to the next:

| Device | ms |
|---|---|
| the store (virtio-blk) | 4.7 |
| the share (virtio-fs) | 12.2 |
| the entropy device | 11.7 |
| a console device | 13.8 |

42 of the 55 ms before init, each device waiting for the one before.

The kernel's `Run /init` line, `_build/apps/wait.bin` on the memory
display, turn and turn about, one build, the word left out of the line
by hand for the comparison:

| Boot to `Run /init` | eight boots, ms | twenty boots |
|---|---|---|
| one after another | 56.6 / 60.3 / 63.9 / 64.3 / 64.5 / 68.4 / 68.5 / 68.6, mean 64.4 | 56.6 to 73.0, mean 66.1 |
| side by side | 23.0 / 23.3 / 23.5 / 27.5 / 27.6 / 27.6 / 27.6 / 27.9, mean 26.0 | 22.5 to 27.9, mean 25.2 |

Through `./run.sh incognito=1 _build/apps/wait.bin`, twenty boots after:
23.6 to 28.7 ms, mean 25.7. Eight boots of main before the change, an
hour earlier: 63.4 to 78.0, mean 71.4.

With a window, the agent port and the desktop (`garden boot background=1
incognito=1 compositor=0 gateway=1 _build/apps/compositor.bin
_build/apps/gateway.bin`), main and then the change, not interleaved:

| | before, eight boots | after, twenty boots |
|---|---|---|
| boot to `Run /init`, ms | 66.3 to 82.6, mean 77.2 | 23.9 to 31.3, mean 27.0 |
| `garden boot` to the gateway's pong, ms | 348 to 475, mean 408 | 313 to 391, mean 353 |

When the cells are made, on `sv`'s monotonic clock, from an `sv` patched
to print it, `wait.bin`, turn and turn about:

| ms | one after another, twenty boots | side by side, eight boots |
|---|---|---|
| `sv`'s first instruction | 53.5 to 70.0, mean 62.5 | 19.9 to 28.2, mean 23.0 |
| every cell made | 62.5 to 81.4, mean 72.3 | 30.7 to 40.5, mean 35.1 |

The console. The kernel opens `/dev/console` for init before it waits
for the asynchronous probes, so init starts without one though hvc0 is
up by then: an `sv` that does not open its own printed nothing and the
kernel panicked on 20 of 20 boots with the word. With `console_open`
(sv/main.c), every line of `sv` and the cell arrived on 20 of 20 boots
without the word, 40 of 40 with it and 20 of 20 with a window, where
the input, agent and time ports were found on every one. The terminal
has less of the kernel than it had: `Freeing unused kernel memory` and
`Run /init` on 57 of the 60, a line or eight more on the other three,
where it was the last six lines without a window and twelve with one.

One console device for the terminal and the ports, which the section on
the wall clock left untried: the terminal as a port with `isConsole` of
the ports' device, and the serial device gone. The port then exists only
after two control messages from the host, about a millisecond after the
probe, and the console device is probed last: no line of `sv` on 0 of 20
boots, the kernel's failed open 139 µs before `hvc0` was enabled in the
one boot whose log printed. With an `sv` that waited for the console
(14 to 161 µs) it ran on 20 of 20, `sv`'s first instruction at a mean of
51.5 ms against 62.5 and the cells made at 61.3 against 72.3, with no
line of the kernel on 18 of the 20. Under the side-by-side probe it adds
nothing, cells made at a mean of 35.4 ms against 35.1 over eight boots
each, and `sv` waited up to 675 µs. Not kept.

`apps/hello`, one cell, on a clone of the store, this `sv`:

| | sync, ns per round trip | batched, ns per op | exits |
|---|---|---|---|
| one after another | 32,926 | 34 | 1,001,035 |
| side by side | 34,584 | 41 | 1,001,035 |

The same exits; the difference is the machine's. A first run one after
another took 51,976 ns per round trip with the same exits: the VM stood
still for ten seconds in it, which `sv` saw as a step of +9,862.694 ms
at its next ask of the time port. What stopped it is not known; it did
not happen again in the two runs above or in any other boot here.

Not measured: the Pi, whose devices are not virtio; a boot with the GPU
port's two devices timed (`gpu=0` with `apps/gpuring` ran); which device
is the slowest now, and whether the boot is shorter without it.
