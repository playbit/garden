# 2026-12-17, A9, physical sharing between Garden executables

[Milestone 14](../project.md#6-milestones-after-m0) ·
[A9, share physical pages where it pays](../lang_plan.md#share-physical-pages-where-it-pays) ·
Garden `16558fe1` (#387). The test is whether independently built, simultaneously
live programs have enough **byte-identical, resident, immutable pages** to
justify finding and retaining common backing. No change to a production build.

**Keep the current model.** Across 16 different live programs, zero of
2,255 resident RX pages had a duplicate. The meaningful exception was
running several versions of the same app. Three Sketch revisions could
save at most 200 KiB together. A second start of the *same* Sketch already
reuses 432 KiB. The largest size reduction here came from optimizing
ordinary generated code for size, independently of physical sharing.

## What already shares

The unit is a frozen Memory object. [Init](../../apps/init.c) looks up a cached
binary by hash in `object_for`. On a miss in the resident pool, `frozen_copy`
fills a new object, keeps READ and drops the writer. This supersedes the
cache exception in the [December 5 measurement](shared-binary-text.md).
A same-binary spawn uses its parent's object. Separate objects with equal
bytes do not automatically share.

[Bedrock](../../bedrock/cell.c) checks the binary and reads the little-endian
64-bit word at byte 56. [The link](../../cell/cell.ld) puts the end of
`.rodata` there. With no writer and a PIPT instruction cache, the length
in `cell_binary_shared` is the word rounded **down** to a Linux page.
Otherwise it is zero. `ram_share` installs a read-only supervisor view and
synchronizes the instruction cache. `slot_vm` maps the same file offsets
RX from 0x40000000 in the task. The remaining bytes are copied to writable
RAM, even immutable bytes stranded on the last partial page.

```mermaid
flowchart LR
  I["Init cache, Sketch hash"] -->|READ| M["Frozen Memory object"]
  M -->|"108 pages"| F["432 KiB of guest frames"]
  F -->|RX| A["Sketch A"]
  F -->|RX| B["Sketch B"]
  M -->|"476 bytes copied per start"| T["Two private tails"]
  R["Selected runtime"] -->|"RX at 0x3ffe0000"| A
  R -->|"same frame"| B
```

One mapping is one contiguous range of offsets in the sparse shmem file
([task memory](../../bedrock/task_mem.c), [Linux hook](../../linux/task-map.inc)).
The guest maps in 4 KiB units, independent of the 64 KiB allocation
alignment, 2 MiB pool blocks and 16 KiB macOS pages. [Memory accounting](../../bedrock/cap.c)
rounds reservations to 64 KiB and large allocations to whole blocks.
Reducing physical residency need not reduce a cell's charge.

## Population and counting

M5 Max Mac17,7, macOS 27.2, Homebrew Clang and LLD 23.1.5.
Garden Linux 7.3.3 under Virtualization.framework, four vCPUs, 2 GiB,
EL0 without nesting, 4 KiB guest pages. Host-built Mac target with the
normal G to C backend, function and data sections and section GC.
Each offscreen boot uses a disposable store, the real desktop roles and
the existing [offline network fixture](../../tests/network/hold-link.c).
Vault and the selected-store replicator coexist through the AP configuration.
There is no sign-in, live peer traffic or compiler workload.

At halt the measurement image reads guest Linux pagemap for each task
and for the corresponding binary object in Bedrock. A present task PTE
counts a mapping, not an instruction executed. Fault-around can populate
neighbors. An absent task PTE says nothing about residency of the backing.
Count unique guest physical frame numbers (PFNs) before the timing scans.
These are neither Mac physical frames nor an estimate from summed RSS.
Exclude initramfs, store and build caches, page tables, launcher, writable
tails, BSS, stacks, GPU buffers and mapped blob payloads from the RX totals.

Check each live object's SHA-256 against its host binary, its size, writer
count and actual mapped length. Compare complete final bytes anywhere in
the RX prefix. Count a group of N identical pages once plus N−1 possible
savings, with no credit for repeats within one binary. Count multiple
starts of one object once. Require corresponding task and object PFNs
to agree wherever present. Different virtual addresses are fine only if
the linked bytes already agree. The hash narrows candidates, never proves
equality. A match is a ceiling on additional savings, not RAM freed.

### Live samples

Three fresh boots per row. Each client submitted scene nodes or a frame,
then the runner waited one second and requested the cell listing and
scene tree before halt. Some clients were behind Home. UI Demo exercised
its 2,000-element workload. This samples startup and a settled desktop,
not extended interactive use. The stop row repeats the two-start case
and stops the second client before sampling. It is a separate boot,
so PFN identity is compared only *within* each snapshot.

| Population | Cells | Objects | Resident backing PFNs | Present task PTEs / distinct PFNs | Additional equal pages, backing / task-present |
|---|---:|---:|---:|---:|---:|
| Two starts of Sketch | 14 | 13 | 1,860 | 1,635 / 1,539 | 0 / 0 |
| One stopped | 13 | 13 | 1,860 | 1,539 / 1,539 | 0 / 0 |
| Mixed apps | 16 | 16 | 2,255 | 1,899 / 1,899 | 0 / 0 |
| Three revisions | 15 | 15 | 2,075 | 1,731 / 1,731 | 50 / 38 |
| Aligned tables, mixed apps | 16 | 16 | 2,257 | 1,932 / 1,932 | 40 / 40 |
| Aligned tables, three revisions | 15 | 15 | 2,077 | 1,773 / 1,773 | 116 / 116 |

The counts were identical on all three boots in each row. All 18 retained
boots halted normally. An initial two-boot pilot stopped on a stale
socket during the second launch. The runner now uses a fresh name each
time. One aligned revision boot was repeated because host output
interrupted a guest timing record. The runner now records them separately.

All eligible object pages were present. The two Sketch starts shared the
same object ID. All 96 pages present in each task used the same PFN at
the same offset. The other 12 pages were resident at the object. Thus
108 pages are already backed once and we directly observed 96 shared
task translations. Stopping one lost 96 task translations and freed
none of the survivor's RX backing. Each start copied 476 bytes, including
212 immutable tail bytes. The fixed runtime is counted separately.

| Mixed desktop | Resident RX backing pages | Present task pages |
|---|---:|---:|
| Home | 343 | 263 |
| Compositor | 239 | 239 |
| Filesystem | 292 | 260 |
| Vault | 59 | 59 |
| Replicator | 72 | 56 |
| Init | 38 | 38 |
| Source | 229 | 144 |
| Gateway | 126 | 126 |
| GPU | 25 | 25 |
| Clipboard | 47 | 47 |
| QUIC | 72 | 56 |
| AP client | 210 | 130 |
| Sketch | 108 | 96 |
| Color Atlas | 95 | 80 |
| UI Demo | 116 | 112 |
| UI Gallery | 184 | 168 |

### Stock builds, one copy per binary

| Desktop apps | Instruction pages | Data pages | Mixed | All zero | Padding only | Additional identical pages |
|---|---:|---:|---:|---:|---:|---:|
| Two Sketch starts | 1,613 | 221 | 26 | 0 | 0 | 0 |
| Sketch, Color Atlas, UI Demo, UI Gallery | 1,894 | 329 | 32 | 0 | 0 | 0 |
| Sketch and two revisions | 1,757 | 288 | 30 | 0 | 0 | 50 |

The mixed desktop's 9,275,624 flat bytes include 7,852,616 instruction
bytes, 1,383,478 data bytes and 386 linker gap bytes in the eligible
prefixes. The other 39,144 bytes are copied. The binaries contain zero
arrays such as `open_view.zero`, often crossing a page boundary. Even
the 61,440 bytes in large zero-filled sections wholly within these
prefixes yield no all-zero page. There are no duplicate pages within a
single binary in these stock populations either.

## Why the final pages differ

The sidecar link retains relocations and a linker map. Its flat output must
compare byte for byte with the ordinary binary. No load-time relocation
or GOT is involved. The AArch64 mapping symbols in `.text` distinguish the
two inline header ranges (56 bytes altogether) from instructions. Count
`.rodata` and those fields as data, uncovered linker gaps as padding.
Merged strings and constants include their internal fill. Count all-zero
pages separately, regardless of section. A mixed page contains instructions
and data. A page with only instructions and some alignment fill stays in
the instruction column.

The branch to a fixed address still encodes a displacement from the call
site. Reachability, inlining and section GC move both callers and callees.
`BL`/branch offsets, `ADRP` page deltas, low address bits in loads and
adds, and absolute pointers are already in the final bytes. An identical
function can start at a different offset in its page or have different
neighbors. Even a common runtime object file does not imply common pages.

For a diagnostic only, zero **whole** 4-byte relocation sites (8 for 64-bit
words) in a copy, including any opcode. This overstates what fixing address
differences could recover at the same layout. It can erase semantically
different targets and does not undo all relaxation or compiler decisions.
Never map or count those bytes as savings. In the mixed desktop, 330,658
relocation records touch the prefix. Ignoring placement, exact duplicate
input text sections amount to 54,424 bytes across the binaries. Erasing
relocation sites raises that proxy to 1,142,576 bytes but leaves just
eight matching **pages** (three instruction and five mixed). The real
count is zero. Section totals include the entry header and omit the
writable tail.

Two source changes in separate copies of `src/sketch/client.g` illustrate
the range. Changing initial ink from 1 to 2 also changes the program
trailer. It leaves pages 0–14 and 74–107 identical (196 KiB). Removing
the circle test for a square brush leaves just page 10 (4 KiB). Masking
relocations increases that pair to 38 matching pages. No names, pins,
source hashes or relocation-normalized hashes can substitute for comparing
the final bytes.

### Layout experiments

* **Sort** adds LLD `--sort-section=name`. The explicit entry stays first.
* **Tables** takes unmerged, nonzero read-only input sections of at least
  4 KiB, orders them by descending size and puts the group on one 4 KiB
  boundary before other read-only data. Each link uses only its own inputs.
* **Small** recompiles just each generated G translation unit with `-Oz`
  instead of `-O2`, leaving init, Source and common native objects alone.
  This is a size experiment. No claim about speed or correctness of that
  alternative build.

The [ordinary G text code](../../src/std/text/cjk.g) reaches three Unicode
tables of 16,648, 13,800 and 11,532 bytes. In Home, Sketch, Color Atlas,
UI Demo and UI Gallery their first addresses end in 0x5d8, 0x42e,
0x72c, 0xf80 and 0xc45. The same 41,980 bytes yield zero whole equal
pages there. Group alignment exposes ten complete pages at five different
virtual addresses, or 40 redundant pages. All 40 disappear if equality
also requires the same virtual address. The aligned group moves other
addresses too. For Sketch versus the square brush, 57 pages now match,
including 34 data pages. The per-binary experiment adds padding and
does nothing to share the resulting pages by itself.

| Link | Mixed RX pages | Mixed surplus | Revision RX pages | Revision surplus, instructions / data / mixed |
|---|---:|---:|---:|---:|
| Stock | 2,255 | 0 | 2,075 | 15 / 34 / 1 |
| Sort | 2,255 | 0 | 2,075 | 0 / 34 / 0 |
| Tables | 2,257 | 40 data | 2,077 | 36 / 78 / 2 |
| Small | 1,844 | 0 | 1,721 | 2 / 0 / 0 |

Surplus counts the copies beyond one that could in principle go away.
For mixed, Tables grows the flat files by 15,032 bytes and the rounded
file total by one page. RX grows by two pages. The ceiling after RX
growth is 38 pages (152 KiB) before any bookkeeping. Simply building for
size removes 411 RX pages (1,644 KiB) with zero sharing. At a hypothetical
16 KiB Linux mapping granule, stock mixed still has no matches, Tables
mixed has four and the stock revision set has eleven. This regroups the
same linked bytes, without retargeting or running a different kernel.

## Costs and limits

The probe times the existing RX task mappings around the real
`GARDEN_TASK_MAP` ioctl. It times establishing and restoring a single
supervisor view and punching one written page out of scratch shmem
separately. No live mapping is redirected. The discovery pass clears an
8,192-slot scratch table, skips repeated object IDs, hashes each page
with Garden's SHA-256, probes linearly on 64 digest bits and calls
Bedrock's full `memcmp` on a key match. The host analysis independently
compares byte strings. The scans are warm, in-guest measurements
with the scheduler lock held, after verification. They exclude startup I/O
and any contention a production implementation would introduce. Mapping
samples are taken during real starts. Reap is timed outside the lock.

Medians with full ranges. Six discovery passes per boot, 18 per row.
Each pass includes the table clear, fingerprinting, lookup and full
comparison for every hit. The guest count agreed with the host on every
pass. The rows were run in groups on a shared Mac. Use these as component
costs, not as evidence of differences in launch latency.

| Census | Index pass, ms |
|---|---:|
| Two Sketch starts | 3.58 (2.86–4.49) |
| One stopped | 3.05 (2.84–97.94) |
| Mixed | 4.28 (3.47–6.07) |
| Three revisions | 4.62 (3.20–18.45) |
| Aligned mixed | 4.37 (3.50–10.85) |
| Aligned revisions | 4.20 (3.31–13.37) |

| Operation | Samples | µs, median (min–max) |
|---|---:|---:|
| SHA-256 per 4 KiB, pass mean | 108 | 1.88 (1.46–10.68) |
| Equal-page compare via two aliases, pass mean | 108 | 1.85 (1.69–11.00) |
| Map runtime page in task | 270 | 6.21 (2.38–1,385.71) |
| Map entire RX prefix in task | 270 | 6.50 (1.79–304.75) |
| Supervisor scratch view | 576 | 1.38 (0.83–18.13) |
| Restore scratch view | 576 | 0.75 (0.50–1,568.92) |
| Discard single written scratch page | 576 | 1.42 (0.83–25.33) |
| Reap stopped Sketch task | 3 | 167.08 (155.79–187.17) |

The separate hash and comparison passes walk every cell, including both
aliases of a repeated binary. The comparison can fault in Bedrock's view.
Reap includes ending and waiting for the whole task, excluding any later
no-op reap in `vm_destroy`. It is not a per-page teardown cost.

One static estimate chooses the first copy in role then app order and
coalesces consecutive backing offsets. Relative to one range per binary
this requires zero extra ranges for stock mixed, four for the stock
revision set, eight for aligned mixed and fourteen for aligned revisions.
Each split would need a task mapping and a corresponding Bedrock view,
plus VMA metadata. At these medians, eight extra splits cost roughly
63 µs to install (8 × (6.50 + 1.38)), before faults and bookkeeping.
Discarding 40 individual pages at the scratch rate would be another
57 µs if done one at a time. Contiguous runs could amortize that cost.
The current `vm_make` accepts at most three initial regions including
stack and writable RAM. A fragmented prefix does not fit. The same virtual addresses still need page table entries in each task.

Most importantly, redirecting only the task saves **zero backing bytes**
while the original contiguous binary object remains populated for its
other readers. Even a supervisor alias does not release those pages.
The 16-byte scratch entries alone cost 128 KiB. A persistent index
would also need safe references, lifetime bookkeeping and a way to
release individual duplicate pages. A compact per-page alternative at
just 16 bytes per input would already cost about 35 KiB at 2,255 pages,
before slack or mappings.

On exit, `cell_finish` reaps the task before dropping its capabilities.
`cell_ended` restores the supervisor view. The cache may still hold the
object. A shared frame cannot be reclaimed while any referencing object
needs its contents. Small Memory spans are cleared on return to the pool,
whose trim releases whole unused 2 MiB blocks. Large objects have separate
extents. Neither path can simply clear or punch out a page another object
uses. The scratch discard is a cost proxy for a possible last release,
not an operation that today's exit performs per matched page. Any scheme
would have to retain charge isolation, admission and failure behavior,
instruction-cache synchronization and independent revocation. No new
access to the other program, dependency on it remaining installed, or
substitution of code selected from a different source revision is acceptable.

## Recommendation

Keep linking the reachable ordinary G implementation into each program.
Keep the existing three memory primitives on their small, separately
selected runtime page. The [runtime link](../../cell/runtime/runtime.ld.S)
fits 636 bytes in one 4 KiB page here. Its fixed address, three known
entries and digest give Bedrock a single extent to map. The mixed desktop
shows one runtime PFN across 16 tasks. This avoids 15 additional frames
compared with giving every task a private **page**, not necessarily 60 KiB
compared with letting those functions pack into each program's existing
pages. The [original paired measurement](shared-cell-runtime.md) found
no clear whole-instance RAM saving. [Alternate versions](per-cell-runtime.md)
have separate lifetimes.

For unrelated programs today's gross saving is zero in this sample.
Even after arranging constants, a general index and backing changes are
hard to justify for the measured opportunity. Prefer measuring smaller
code generation on real workloads before pursuing generic page sharing.
If many UI clients or long-lived overlapping revisions become typical,
repeat this census. For consistently large duplicate immutable tables,
compare existing content-addressed blobs and their mapping costs with
leaving them linked. Preserve independent source selection, executable
identity and authority either way. Nothing here warrants a dynamic linker,
a permanent shared-library ABI or a broader fixed runtime.

## Reproduce

From the checkout root on an Apple silicon Mac with the normal build
dependencies, run the following after applying only this study to
`16558fe1`. Use Python 3 with assertions enabled.

```sh
gmake -j10
./run.sh incognito=1 _build/tests/hello.bin
gmake -f Makefile -f tools/executable-pages/study.mk pages
python3 tools/executable-pages/link.py
python3 tools/executable-pages/run.py
python3 tools/executable-pages/report.py
```

[The extra makefile](../../tools/executable-pages/study.mk) links the
[probe](../../tools/executable-pages/probe.c) into a separate initramfs.
[The relinker](../../tools/executable-pages/link.py) uses the build's
objects, tools and flags, plus temporary source copies for edits.
[The runner](../../tools/executable-pages/run.py) starts the system
binaries together, then pushes and starts clients by hash under independent
labels. [The report](../../tools/executable-pages/report.py) checks the
census and prints per-image bytes, classifications, sensitivity runs and
timings. Use `--static` to omit the VM results. Intermediates, logs, trees
and listings stay under `_build/pages/`. Do not run the diagnostic image
on personal stores.
