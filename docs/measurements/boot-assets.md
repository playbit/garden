# 2026-12-17, changing programs and public assets on one installation

**Keep the foundation independent of the program.** On this Mac the kernel
and ordinary boot archive together needed 5,321,224 bytes, or 5,274,120 with Bedrock
stripped. The ordinary boot ran two cells. A separate recovery boot worked
even when the confirmed program could no longer start. The expensive part
of a machine that can prepare new software locally is the preparation
environment.

This extends [the two-root test](reusable-boot.md) for the
[single-purpose machine](../machines_plan.md#single-purpose-hardware)
and [G4 boot contract](../system.md#reusable-boot-media). Garden
`124cd49d` after #392, Mac17,7 M5 Max, macOS 27.2, 16 KiB host pages,
Virtualization.framework without nesting, Linux 7.3.3, 4 KiB guest
pages, EL0 cells. All variants used disposable local builds and stores.
The original script also passed through visit eight on this revision.

## What has to be on the machine?

Uncompressed bytes. Each row includes its predecessors. The two supplements
were independent Linux cpio archives concatenated at launch. The ordinary
program came from the boot Space, never from the list of files in the archive.

| Use | Added archive bytes | Total initramfs | With 4,913,160-byte kernel | Cells before any activation |
|---|---:|---:|---:|---|
| Ordinary | 408,064 | 408,064 | 5,321,224 | G first cell and selected root |
| Recovery | 558,080 | 966,144 | 5,879,304 | C init and gateway |
| Prepare from local source | 36,518,912 | 37,485,056 | 42,398,216 | C init, gateway and Source |

The ordinary list has `/dev`, `/dev/console`, `/proc`, `/cell` (2,824)
and `/init` (404,312). Recovery adds the directories and just init
(157,856) and gateway (399,436) under their usual paths. Preparation
adds Source (939,288), build grants and the files in `_build/cc-files`
(35,570,575 payload bytes). The compiler service and its compiler and
linker are Linux processes. Count cells from actual starts, including
the slot's G first cell logged under the init path. Activation restarts
into the two ordinary cells. No host directory share, network, agent
service, window, GPU, Vault or filesystem cell was required. Management
uses the Mac agent port and CLI. The CLI supplies the exact first-cell
and Bedrock binaries when staging. The table excludes host tools,
source, store, profile, board firmware and per-program resources.

For comparison the packaged loader is 46,626,816 bytes and the development
initramfs 143,057,408. Stripping a copy of Bedrock with LLVM and appending
its original 16-byte store-version trailer produced a 357,328-byte binary.
That changes its digest. We prepared compatible roots and build grants
for that variant from the start. It passed the same switch and recovery.
Its archives were 360,960, 919,040 and 37,437,952 bytes respectively.
Count **5,832,200 bytes with local recovery** or **42,351,112 with local
compilation** for this smaller variant. The 5,274,120-byte ordinary
path alone cannot initialize a blank device.

## A new resource after installation

A committed and printed a counter before signaling readiness. Only after
A had booted did we create B and its 65,536-byte panel, bytes 0 through
255 repeated 256 times. Its public Blob ID
`2fHsRVsUpt49bYjxD2erJS2ZwJNF3aHfADEtHWsA8DK2` was absent from
the shipped catalog. B checked the length and every byte before writing
its marker and sending 1. Its binary was 66,740 bytes, A's 94,900.

1. The guest compiled B. [C init](../../apps/init.c) rejected staging in
   `stage_program_image` because the public catalog lacked the resource.
   A successful compile left a cached binary. Giving the preparation
   boot a single-entry `/system-assets` made the next stage succeed with
   zero compiler jobs. The ordinary filesystem resolver runs too late.
2. The trial still failed with the small archive and with the entire old
   loader. [The first cell](../../src/sys/bootstrap.g) calls
   [cell_cached_assets](../../cell/binary_cache.c) again before publication.
   Missing assets led to a failed `try` and a fault in cell 11 before
   starting B. The next automatic boot still ran A. With the unmodified
   first cell, appending **66,048 bytes** containing just the 65,592-byte
   catalog worked. This keeps the core unchanged but B needs the supplement
   on every boot, including activation.
3. In a separate experiment only the trusted first cell changed from
   88,038 to 89,020 bytes. Through recovery we pushed the same catalog
   as opaque bytes and pinned its SHA-256 under `assets-<binary SHA-256>`.
   When the public catalog was absent and the executable needed assets,
   the first cell looked up that existing pin in init's committed KV index,
   read the immutable bytes with the existing binary cache reader and
   repeated the public catalog and manifest checks. It read the catalog
   again for the root start. Publishing retains a reference and
   [frozen_asset](../../bedrock/cell.c) requires a sole holder for
   non-system Memory. The test used one root with one public resource.
4. A valid pin to a catalog with one payload byte flipped failed before
   B ran. With the correct pin, trial, activation, collection and cold
   boot all passed with no asset file on the ordinary path. Removing the
   pin then broke even confirmed current. The explicit recovery line
   started independently, restored the pin without compiling, and B ran
   again. After restaging A by its original source hash the counter
   reached five. Kernel, core archive, Bedrock, launcher and store
   identity remained unchanged within each run.

The pin is a disposable proof. It is mutable independently of selection,
can outlive the program, and consumes binary-cache space. The reader
limits an entry to 2 MiB. The extra lookup and copy assume a stable
snapshot without another writer. Staging still needs the catalog.
This does not establish a safe way to expose private blobs, provision
range pagers or bind arbitrary children. A pin alone cannot certify
offline completeness.

## What stayed on disk?

One initially empty sparse 256 MiB disk per run, the minimum version 7
volume. After power-off, verify the two front [superblocks](../store.md#the-superblock)
and use the newest valid generation. Occupied bytes are
`(pages - free_pages) * 4096`, including reserved metadata, source,
cache, slot copies and persistent state. The dying list was empty at
these checkpoints. Host allocation and logical artifact lengths answer
different questions.

| Checkpoint | Stock, external asset | Disk catalog experiment | Disk catalog, stripped |
|---|---:|---:|---:|
| After source import and abrupt VM stop | 139,264 | 139,264 | 139,264 |
| A staged, also after warm restage | 1,368,064 | 1,368,064 | 1,277,952 |
| A confirmed and cold booted | 2,473,984 | 2,473,984 | 2,293,760 |
| B confirmed | 2,596,864 | 2,777,088 | 2,592,768 |
| After collection | — | 2,600,960 | 2,416,640 |
| A back, after cold boot | 2,605,056 | 2,732,032 | 2,547,712 |

The disk experiments deliberately held the damaged and correct catalog at
confirmation. Collection removed two binaries including the displaced A.
The stock run skipped collection. Returning to A used normal staging in
all cases. It rebuilt A after collection. No previous-build retention
change or offline rollback guarantee is assumed. Stock B also needs its
separate 66,048 bytes. The small variant's sparse file occupied 3,198,976
host bytes on return.

## Empty and populated caches

A blank ordinary boot formatted the volume and powered off for lack of
current. On the separate preparation line `garden binaries` showed zero
entries and pins. We killed only the disposable VM after import and hash
lookup, before staging. Ordinary boot again refused the incomplete store.
Reopening Source yielded the same hash. This tests interruption between
committed operations. Torn writes remain untested.

Milliseconds for individual CLI calls in already-running preparation VMs
(2 GiB, four vCPUs), including any pushes and checks. Job counts came
from the guest compiler console.

| Stage | Stock | Disk catalog | Jobs each |
|---|---:|---:|---:|
| A from empty executable cache | 560.2 | 557.9 | 1 |
| A again after reboot | 27.9 | 33.2 | 0 |
| B, missing catalog, refused | 411.4 | 392.2 | 1 |
| B with catalog, cached | 31.9 | 38.7 | 0 |
| A on return | 32.7 | 579.1 | 0 / 1 |

For the disk experiment, boot to first successful CLI ping took a median
263.54 ms for preparation (six starts) and 201.61 ms for recovery (nine
starts at 256 MiB, one vCPU). Pushing the correct catalog and pinning
took 8.1 and 6.1 ms. Even with warm entries, recovery could neither
stage source nor collect without the trusted compiler grant. It could
list, push, pin and activate. Keep a way to select it outside the running
root. This experiment still relies on the development host to select
media, approve the image and supply input.

## Cold starts and memory

Fresh one-vCPU, 256 MiB VMs, same disk, no share, compiler port or agent
on ordinary boots. Time from spawning vzrun to the serial marker after
A's synchronous commit, then to the first cell's readiness line. Six
rotations of six variants, each first once. Host file caches were
uncontrolled. Each row changes what Linux unpacks. All ran the same
two cells. Small time differences overlap.

| Ordinary A archive | Bytes | Output median ms (range) | Ready median ms | Guest nonfree KiB | PSS KiB | Owed KiB | Room KiB |
|---|---:|---:|---:|---:|---:|---:|---:|
| Core | 408,064 | 148.02 (142.58–153.57) | 148.05 | 23,964 | 13,863 | 32,940 | 160,264 |
| Core + panel | 474,112 | 149.44 (141.29–152.58) | 149.47 | 22,940 | 13,943 | 32,864 | 161,372 |
| Core + eight packaged binaries | 4,179,456 | 144.20 (138.93–146.91) | 144.25 | 28,124 | 13,879 | 32,924 | 156,404 |
| Core + stock public catalog | 7,276,032 | 152.65 (146.31–162.80) | 152.68 | 36,336 | 20,587 | 34,412 | 146,472 |
| Core + compiler files and grants | 35,987,456 | 158.47 (156.77–167.65) | 158.51 | 70,800 | 13,875 | 32,928 | 113,896 |
| Loader | 46,626,816 | 159.46 (155.64–165.45) | 159.50 | 78,248 | 20,599 | 34,400 | 104,940 |

For B, six alternating pairs with the experimental first cell reached
output in 136.86 ms (134.14–140.52) from disk and 136.18 ms
(132.71–138.33) with the supplement. Median readiness was 136.89
and 136.21 ms. These runs checked bytes instead of committing A's counter.

Memory came from separate diagnostic builds, one snapshot per case.
In a disposable copy of Bedrock, sample in `cell_out` under the lock
at the marker before sending readiness, or at the gateway halt line
after a management operation. Read `room_now()`, Linux `/proc/meminfo`
and `smaps_rollup` for Bedrock and each live cell task. Guest nonfree
is MemTotal minus MemFree and includes kernel allocations and page
cache. PSS adds proportional resident pages across those tasks, counting
shared mappings proportionally. These are overlapping views. A's core
RSS split was 13,868 KiB Bedrock, 228 root and 308 first cell. Linux
reported 252,056 KiB total. The 64 MiB root budget is a ceiling.
[Bedrock](../../bedrock/room.c) keeps 32,768 KiB free in addition to
promised but unbacked pages. Infer owed from MemAvailable minus that
reserve and room, subject to sampling skew. The snapshots exclude Mac host overhead and can miss peaks. Unmapped files occupy guest memory outside
process PSS. The stock catalog also gets a Bedrock Memory object.

| Other snapshot | Guest nonfree KiB | PSS KiB | Owed KiB | Room KiB |
|---|---:|---:|---:|---:|
| B with disk catalog | 23,136 | 13,859 | 30,832 | 163,156 |
| B with supplement, same first cell | 23,788 | 13,795 | 30,896 | 162,444 |
| Recovery after restoring pin | 23,488 | 12,931 | 77,116 | 115,760 |
| Preparation after first A build, 2 GiB | 155,908 | 32,665 | 265,148 | 1,587,372 |

### Small-machine limits

With one vCPU, A ran at 96 MiB but the probe had only 1,304 KiB
of room left. At 80 MiB Bedrock refused a 9,216 KiB start. Both
stripped-variant roots ran at 96 MiB. Recovery passed at 192 MiB and
failed to spawn its gateway at 128. Full preparation and recovery
passed at 768 and 1,024 MiB. At 128 and 192 MiB preparation failed
to spawn a boot cell. At 256, 384 and 512 MiB the gateway answered
but [Source](../../apps/source.c) exited in `store_open` for lack of
graph workspace. A ping is insufficient to declare the installer
ready. These points apply only to the two tiny VM workloads.

## Reproduction and recommendation

After `gmake`, follow the [original recipe](reusable-boot.md) with a new
profile per disk. Keep the profile outside all shares. For each private
development runner use the normal Makefile build-grant digests, kernel
and archive digest pair and ad hoc signing procedure. Keep compiler
verification enabled for setup. Use the following existing launch lines
after `console=hvc0 driver_async_probe=virtio-pci`, with the local agent
socket on management boots only.

```text
gateway=0 source=1 first=2 -- /garden/_build/apps/gateway.g.bin /garden/_build/apps/source.bin /garden/_build/apps/init.bin
gateway=0 first=1 -- /garden/_build/apps/gateway.g.bin /garden/_build/apps/init.bin
```

Use `tools/system-assets.py` with an empty ranges file and only the
panel. Use `linux/gen_init_cpio` from the build for each list. Use
`system=<hash>` for trial, then `garden activate` through recovery,
then no selector for current. Check the root hash, marker, readiness
and both exits. A VM powering off with status zero also happens on
failure. For each catalog read the pin experiment first read the
32-byte value under ASCII `passets-` plus the lowercase binary SHA-256
in root zero using `cell_kv_get_inline_snapshot`. It fed
`cell_cached_program` in the experimental first cell.

**Next step.** Keep the current boot slots and ordinary executable
ownership. For a deployment today use the small core plus the selected
public catalog where needed. Keep preparation and recovery independently
selectable and test the complete offline trial before activation.
A smaller device can run prepared software while needing a larger
preparation host. Before adopting disk-only assets, make availability
of checked public payloads part of the same preparation, selection
and collection guarantees as the program. Avoid a second permanent
pin convention. The measured benefit of removing the compiler and
unused catalog is much larger than stripping Bedrock. There is no
evidence here for a new image format or a second Garden edition.

This tests headless roots with the existing readiness grant. It does
not cover factory provisioning, credential identity, seeding editable
files, interruption during a commit, a damaged volume, display, touch,
Pi startup or power. A store identity and a committed counter prove
only continuity of this installation's store and worker state.
