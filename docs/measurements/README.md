# Measurements

Every measurement is an entry, a file of its own in this directory,
named by the step or the change it measured: `m2-step-8-huge-pages.md`,
`lang-a7-actors.md`, `hand-off.md`.
This file says how an entry is written, which machine "the usual machine"
is, and what the system costs now. Read the entry a citation names, not
the directory.

## Adding an entry

- A change's numbers go in a new file, `docs/measurements/<name>.md`,
  whose first line is `# <date>, <step or change>, <what was measured>`.
  Nothing is appended to another entry and there is no list of entries
  to add to: the directory is the list, and
  `grep -h '^# 20' docs/measurements/*.md | sort` prints it by date.
- An entry stands alone. It names the machine, the kernel, the host page
  size and whether the host was nested (AGENTS.md 2.5), or says "the
  usual machine", and it names another entry by its file, never as
  "above".
- An entry holds numbers and what they mean: the method, the table, what
  to take from it, what was not measured. What a run printed that is not
  a number, the transcript of a behaviour or the suite run again, goes
  in the PR description (AGENTS.md 3, item 8).
- The Mac is shared and its load moves a number by more than most
  changes do. A before and an after are measured in one sitting, the two
  builds booted turn and turn about; a number from another entry is not
  a "before".
- An entry is not edited once it is merged. A later measurement of the
  same thing is a new entry, and when it changes a row of "Current
  numbers" below, that row is replaced in the same change.
- An entry keeps the words of its day. The entries from before
  rsms/garden#219 call an app's binary an image: they say `SYS_IMAGE_RAM`
  for `SYS_BINARY_RAM`, `cell_image_load` for `cell_binary_load` and the
  image cache for the binary cache.
- Code and documents cite an entry by its path,
  `docs/measurements/hand-off.md`.

## The usual machine

Apple M5 Max (Mac17,7), macOS 27.2. The Garden image, Linux 7.3.3 with
`linux/garden.config`, 4 KiB host pages, booted by `_build/vzrun` under
Virtualization.framework, four CPUs and 2,048 MiB unless an entry gives
another size. Entries before the EL0 change used nested KVM. EL0 runs
inside the Linux guest with nesting disabled. The Raspberry Pi 5 remains
unmeasured.

`tests/hello` measures one slot per doorbell and 1,000 NOPs per doorbell,
using the cell counter and two supervisor CLOCK calls.

## Current numbers

The latest measurement of each quantity, on the usual machine. A range
is over boots. The entry has the method and the spread. Earlier dated rows
remain measurements of the backend named in their entry.

| Quantity | Value | Measured | Entry |
|---|---|---|---|
| **The ring** | | | |
| a synchronous round trip, `tests/hello` | 85.756 µs, median of three completed boots on the shared Mac (50.567–110.894). Two further boots timed out before reporting | 2026-11-30 | [B1 start grants](sv-b1-start-grants.md) · [Earlier 82-boot series](huge-pages-off.md) |
| a batched op | 47 ns, median of three completed boots on the shared Mac (36–539). Two further boots timed out before reporting | 2026-11-30 | [B1 start grants](sv-b1-start-grants.md) · [Earlier 82-boot series](huge-pages-off.md) |
| the same two in a browser tab (docs/web.md), by the browser host's clock | 9.78 µs and 123 ns, medians of 16 runs in headless Chromium 149 on unkernel df6d726 (8.97 to 10.57 and 108 to 140, the Mac busy; about 0.4 µs under the kernel before it in pairs) | 2026-11-29 | [unkernel-df6d726](unkernel-df6d726.md) |
| a message round trip between two cells, the send and the `WAIT` in two doorbells a side | 100.9 µs, median of 30 boots (99.6 to 115.7) | 2026-11-10 | [hand-off](hand-off.md) |
| a two-cell request/reply in one doorbell per side | 50.28 µs median (48.46–52.32) | 2026-11-20 | [EL0 cells](el0-cells.md) |
| a first store to a closed space window, per block, 32 after a commit | 82.71 µs median (77.76–86.46) | 2026-11-20 | [EL0 cells](el0-cells.md) |
| 1 GiB mapped Memory object revoked, backing retained | 5.61 ms median (5.59–5.64) | 2026-11-20 | [EL0 cells](el0-cells.md) |
| neighboring cell’s largest counter gap during that revoke | 1.00 µs median (0.62–4.08) | 2026-11-20 | [EL0 cells](el0-cells.md) |
| a cell's round trips beside another cell's commits with `SYNC`, mean | 41 to 73 µs | 2026-11-10 | [flush-off-lock](flush-off-lock.md) |
| a Memory object of 1 MiB made and dropped, two doorbells | 65.0 to 65.5 µs | 2026-11-11 | [pool-share](pool-share.md) |
| a Channel made and both ends dropped, three doorbells | 87.1 to 87.7 µs | 2026-11-11 | [pool-share](pool-share.md) |
| a `CAP_CLONE` and the `CAP_DROP` of the clone, pushed 500 pairs to a doorbell, with a few handles held and with 250 more | medians 84.9 and 85.3 ns, ten boots (80.3 to 149.8 and 80.5 to 139.1, the Mac three times as busy as usual) | 2026-11-16 | [cap-table-growth](cap-table-growth.md) |
| a `CAP_CLONE` and the `CAP_DROP` of the clone in `tests/captable`, a few handles held and 65,535 held but one slot; and a message a cell sends itself and its event, a few held and every slot | 82.4 to 83.2 and 82.5 to 84.4 ns; 30.5 to 31.2 and 30.4 to 32.7 µs, six boots of main at 482ee96; the pools' first step asks a count before it looks ahead of a drop, and was not told from main on a busy Mac | 2026-11-17 | [memory-large](memory-large.md) |
| a capability table's step of 128 slots, written and asked of the room | 3.9 to 7.8 µs, median 6.7, six boots | 2026-11-16 | [cap-table-growth](cap-table-growth.md) |
| a cell's end with a full table, 65,530 capabilities of any kind, beside 100 cells that receive on its endpoint too: another cell's longest `NOP` meanwhile | 1.5 to 3.2 ms, against 0.4 to 0.5 for a table of none | 2026-11-16 | [cap-table-growth](cap-table-growth.md) |
| **Cells** | | | |
| Additional time through STARTED for a named child reading one bound integer | 259 µs median paired difference (249–294), five boots of 20 pairs | 2026-11-26 | [Reviewed A8e startup](lang-a8e-review.md) |
| native G QUIC cell through a second cell | 202,808-byte binary, 405,440 payload bytes/s median on a 256 KiB echo, provider VmHWM 1,656 KiB on bulk and 3,096 KiB with four connections | 2026-11-21 | [Native QUIC](quic-native.md) |
| a cell that waits, of the host's memory, `tests/cells`, under nested KVM, in slots after the eighth; not measured since cells are tasks | 442 to 496 KiB, median 452, ten boots | 2026-11-16 | [cap-table-growth](cap-table-growth.md) |
| `sv`'s own anonymous memory at the end of a run of `tests/hello` | 7.4 MiB, none of it on a huge page | 2026-11-27 | [huge-pages-off](huge-pages-off.md) |
| the source cell, of the guest's memory, in a line's slot: idle, and after an import of `src/`, five puts and checks and a commit | 4 to 9 MiB, and 71 to 87 | 2026-11-13 | [g1-source-cell](g1-source-cell.md) |
| cells that wait at once with 2,048 MiB and the pools empty: what the memory holds by `sv`'s count at startup | 1,768 to 1,776, six boots | 2026-11-27 | [huge-pages-off](huge-pages-off.md) |
| the most a line's eight trees of `tests/cells` make | 958 to 967 with 1.3 GiB free, none refused for the memory | 2026-11-12 | [cell-ram-small-pages](cell-ram-small-pages.md) |
| `sv`'s question to the machine's memory at a start, the answer yes | 0.7 µs | 2026-11-12 | [memory-room](memory-room.md) |
| Slot memory share on a 2,048 MiB guest and first refused byte of a growing data stack | 220 to 222 MiB, six boots ([huge-pages-off](huge-pages-off.md), 2026-11-27); the byte, 47,579,136, measured when the share was 224 | 2026-11-20 | [Stack range grants](stack-range-grants.md) |
| a SPAWN to the new cell's first message, into a slot never used, beside 10 to 121 cells | 1.8 to 2.1 ms in four boots; 2.6 to 11.5 in a fifth, the Mac busy | 2026-11-12 | [descriptor-table](descriptor-table.md) |
| the same beside two other trees of `tests/cells` growing, at a tree's 10th cell and its 100th, the median of 30 boots | 2.86 and 3.48 ms | 2026-11-12 | [sched-mc](sched-mc.md) |
| a memslot call under `sv`'s lock while three trees of `tests/cells` grow, about three to a start: the step up to real time and the ioctl | 18.6 µs at the median, 106 at the 99th of a hundred; 0.5 ms or more in 2 of 4,438 calls; the step back to the default policy, after the lock, 3 µs at the median, 0.3 ms or more in one hold of 34, at most 5.5 ms | 2026-11-12 | [hold-realtime](hold-realtime.md) |
| a block of RAM's first store past the blocks the binary's word names: the exit that commits it and the host's huge page, median of 64 | 670 to 710 µs, about 45 more than without the exit | 2026-11-14 | [cell-ram-first-touch](cell-ram-first-touch.md) |
| a `SPAWN` into a slot whose last cell committed 100 blocks at first touches, 102 memslots, against one whose last held 2: the median | 313 to 347 µs, 55 to 61 more | 2026-11-15 | [cell-ram-first-touch](cell-ram-first-touch.md) |
| A recycled 4 KiB stack page touched, and growth by 1 MiB on fresh and recycled RAM | 0.585 µs per page, 0.273 ms per fresh MiB and 0.205 ms per recycled MiB, six boots | 2026-11-20 | [Stack range grants](stack-range-grants.md) |
| Warm 1 MiB stack growth on EL0, time in the five supervisor calls and first writes to pregranted pages | 157.6 µs in the calls and 49.8 µs for the writes, twelve boots | 2026-11-20 | [Stack growth costs](stack-growth-costs.md) |
| 5,000 512-byte records appended to a Garden buffer on EL0 | 721 µs fresh, 489 µs after trim, 42 µs with mappings retained, six boots | 2026-11-20 | [Stack growth costs](stack-growth-costs.md) |
| a GiB of data stack touched for the first time, a word a page, in a cell's RAM to 2 GiB, from 2 to 4 and from 4 to 5, where `sv` commits units of 2, 4 and 8 MiB; and the cell's memslots for 5 GiB | 599 to 612, 581 to 596 and 561 to 592 ms; 1,663 units, where blocks would be 2,565 | 2026-11-15 | [ram-511g](ram-511g.md) |
| a megabyte of data stack touched for the first time: on huge pages, and in the small-page start of a later slot's RAM | 1.3 to 1.4 ms, and 8.0 to 8.2 | 2026-11-12 | [cell-ram-small-pages](cell-ram-small-pages.md) |
| a cell's end in a burst of 122 | 0.4 to 0.7 ms | 2026-11-12 | [memory-room](memory-room.md) |
| a Memory object of 16 GiB: made, and mapped by the runtime; a word stored in every page of memory the kernel had not used, and read back | 40 to 50 µs, and 1.1 to 1.3 ms; 10.9 to 11.6 s, and 4.5 to 4.7 s | 2026-11-16 | [memory-large](memory-large.md) |
| the end of a mapping of 16 GiB in a cell that lives on, a drop or a send: the cell's own wait; `sv`'s lock held by it; what the Mac's nested virtualization stops every cell for | 0.63 to 1.81 s; no hold of 3 ms; 15 stops of 22 to 31 ms | 2026-11-16 | [memory-large](memory-large.md) |
| the same for 128 MiB: the end; the longest turn of a cell beside it, the Mac's stop, once | 7.0 to 26.0 ms; 3.9 to 5.6 ms | 2026-11-17 | [memory-large](memory-large.md) |
| a small unit of the block pool that a busy VM may still map, freed: cleared in place; and by `madvise`, as it was | 4 to 5 µs, the longest 54; a millisecond or more one time in twelve, up to 8.6 ms, under the lock | 2026-11-17 | [memory-large](memory-large.md) |
| a memslot set under the lock while another thread unmaps 4 GiB after it: in steps of 256 MiB; and in one call, as it was | 0.15 ms at the most, as any set; 0.43 to 0.56 ms | 2026-11-17 | [memory-large](memory-large.md) |
| a third cell's message to a lender whose thread would run a cell that drops 128 MiB: the cell not lent the thread; and lent it, as it was | within 0.4 ms; up to 3.5 ms | 2026-11-17 | [memory-large](memory-large.md) |
| what another cell waits at the end of a cell past its first GiB: one that filled 5 GiB and 16; one that committed 64 GiB and touched a byte a unit, 7 GiB | 4.1 to 4.2 and 11.5 to 11.8 ms; 5.3 to 7.0 ms | 2026-11-16 | [ram-end](ram-end.md) |
| **The cell runtime** | | | |
| a binary: `tests/hello`, `tests.user` with two persistent roots | 53,588 and 107,066 bytes, the second 22 fewer than the entry has, since two changes to the language on main (rsms/garden#220, rsms/garden#221) | 2026-11-17 | [window-blocks](window-blocks.md) |
| `memset` of 4 KiB and of 4.6 MiB, `tests/membench` | 31.0 to 32.0 ns, and 61.4 to 65.6 µs | 2026-11-12 | [memset-memcpy](memset-memcpy.md) |
| `memcpy` of 4 KiB, on 16 bytes and off them, and of 4.6 MiB | 31.5 to 31.7 and 43.6 to 43.9 ns, and 74.5 to 82.6 µs | 2026-11-12 | [memset-memcpy](memset-memcpy.md) |
| a `map` in the language, a call to `sv` every time: of a handle mapped before, and the first of one: 4 KiB and 4 MiB | 31.3 to 35.4 and 31.4 to 35.1 µs; 49 to 57 and 47 to 100 µs | 2026-11-16 | [memory-large](memory-large.md) |
| a call with a `str` argument of 4 KiB, and with an `arr byte` one, which is copied | 0.6 to 0.7 ns, and 41.7 to 42.1 | 2026-11-16 | [lang-a12-slices](lang-a12-slices.md) |
| a copy of a buffer of 10,000 records with two `str` fields, a record: names in the slices' 16 bytes, names behind; with counted buffers instead | 1.4 to 1.5 ns, 5.2 to 5.6; 1.3 | 2026-11-16 | [lang-a12-slices](lang-a12-slices.md) |
| **The store** | | | |
| `COMMIT` of 1 block with `SYNC` | 8.1 to 8.7 ms | 2026-11-13 | [store-v3](store-v3.md) |
| `COMMIT` of 1 block without, to its event | 8.1 to 9.0 ms | 2026-11-13 | [store-v3](store-v3.md) |
| `COMMIT` of 32 blocks written whole, with `SYNC` | 68.5 to 70.2 ms | 2026-11-13 | [store-v3](store-v3.md) |
| a flush's two `fsync`s | 5.4 to 5.9 and 4.0 to 4.1 ms | 2026-11-12 | [store-plan-reads-and-flush](store-plan-reads-and-flush.md) |
| a flush alone, the records changed, `tests/bench` | 8.6 to 9.1 ms | 2026-11-13 | [store-v3](store-v3.md) |
| a read from the drive, the cache cold: 4 KiB, 32 KiB, 256 KiB, 2 MiB | 90 to 94 µs, 122 to 139, 175 to 250, 510 to 750 | 2026-11-12 | [store-plan-reads-and-flush](store-plan-reads-and-flush.md) |
| a commit of one page, bytes written: into an object of one page, of a full block, of 1 GiB whose block is full | 12,288, 45,056, 102,400 | 2026-11-13 | [store-v3](store-v3.md) |
| a commit of one page of block 0, `tests/pages`'s thousand | 293 to 315 µs | 2026-11-13 | [store-v3](store-v3.md) |
| a snapshot mapping of 1 block, block 0: copied, shared, from the drive | 52 to 54, 41 to 56, 82 to 84 µs | 2026-11-13 | [store-v3](store-v3.md) |
| a snapshot mapping of 32 blocks: copied, shared, from the drive | 1.46 to 1.62 ms, 0.31 to 0.33, 2.56 to 2.82 | 2026-11-13 | [store-v3](store-v3.md) |
| a block's first access through a live window, from the cell: read from the drive and verified, never written, loaded already through another window | 179 to 195 µs, 144 to 150, 124 to 131 | 2026-11-13 | [store-v3](store-v3.md) |
| a small object's first read, which loads it, in a scattered order: among 1,017 objects of one page, among 16,377 | 147 to 148 µs, 192 to 194 | 2026-11-13 | [store-limits](store-limits.md) |
| 16,377 objects of one page made under the default store, written and committed 64 to a commit, each born at its commit and passed by the walk; of which the commits | 5.55 to 6.00 s; 1.18 to 1.27 s | 2026-11-16 | [store-owner](store-owner.md) |
| the store opened: with 2 objects, with 1,022, with every record in use, 16,382 | 6.5 to 6.9 ms, 10.1 to 10.5, 72 to 82 | 2026-11-13 | [store-limits](store-limits.md) |
| the core's tables in `sv`'s static data, promised whatever the store holds | 23.7 MiB | 2026-11-13 | [store-limits](store-limits.md) |
| a cell's round trips beside a cell whose every access loads a block, mean | 91 to 95 µs | 2026-11-13 | [store-v3](store-v3.md) |
| the same where the block pool holds the space, `tests/evict` on 8,192 and 32,768 MiB | 31.3 to 35.0 µs | 2026-11-17 | [block-cache](block-cache.md) |
| the block pool's huge units, on 2,048, 8,192 and 32,768 MiB; its records, which `sv` promises whole, and its nodes, asked for by the unit | 512, 1,920 and 7,936; about 64 bytes a unit, and 20 KiB | 2026-11-17 | [block-cache](block-cache.md) |
| a drop of a space capability whose windows have memslots, about 450, the hold of `sv`'s lock | 31.4 to 33.4 ms | 2026-11-17 | [block-cache](block-cache.md) |
| `REVISION` after a commit | 787 to 950 µs | 2026-11-13 | [store-v3](store-v3.md) |
| fill 64 MiB, a Memory object, the cell's first touch | 39.0 to 42.1 ms | 2026-11-10 | [memory-object-blocks](memory-object-blocks.md) |
| **The key-value store, the tree and the sync** | | | |
| a small object in the block pool, of the host's memory: a heap of one block, a heap and a small table | 4 KiB, 20 KiB | 2026-11-12 | [pool-small-block-zero](pool-small-block-zero.md) |
| a put in a transaction of 10,000, block 0's pages touched first; `kv_get` | 953 to 959 ns; 208 to 250 ns | 2026-11-12 | [pool-small-block-zero](pool-small-block-zero.md) |
| a transaction of one put and `kv_commit`, in block 0 | 18.3 to 18.9 µs | 2026-11-13 | [store-v3](store-v3.md) |
| `cell_space_open` and `cell_kv_open` of a store of 84 blocks | 1 ms | 2026-11-12 | [demand-loading](demand-loading.md) |
| the first such transaction after a `cell_commit`, its pages faulted again and the shadow taken | 0.63 to 0.95 ms | 2026-11-13 | [store-v3](store-v3.md) |
| a put into the tree, in a transaction of 10,000 | 8.2 to 9.0 µs | 2026-11-12 | [pool-small-block-zero](pool-small-block-zero.md) |
| a transaction of one put into the tree | 59 to 62 µs | 2026-11-13 | [store-v3](store-v3.md) |
| a diff of two forks 10 and 1,000 entries apart | 20 and 52 µs | 2026-11-08 | [k2-step-4-numbers](k2-step-4-numbers.md) |
| a pull over the boot Channel, 10 and 1,000 entries apart | 0.88 to 1.21 and 19.6 to 23.9 ms | 2026-11-13 | [store-v3](store-v3.md) |
| the replicator's direct pull, 1,000 apart | 25.5 to 47.3 ms | 2026-11-13 | [store-v3](store-v3.md) |
| a commit on one Garden to the program's notice on the other | 38.3 ms | 2026-11-13 | [store-v3](store-v3.md) |
| a commit on each of two linked Gardens to one head on both, their source cells' meets, at the first look; the other's `main` after an import | within 32 ms of the commits; within 73 ms | 2026-11-13 | [g1-source-cell](g1-source-cell.md) |
| **The display and input** | | | |
| the compositor's turn for 1,000 rects, linear P3 on the Studio Display XDR, budget 4 ms | 343–384 µs mean and 526–593 µs maximum in two boots after the drawable handoff change. An earlier boot peaked at 10,237 µs | 2026-11-25 | [Linear P3](linear-p3.md) |
| the same scene from its tick to Dawn's present, and bytes per frame on the GPU ring | 3.76 ms mean, 26.32 ms maximum over 20 frames. Frames 2–20 averaged 2.57 ms. Each frame used 64,640 bytes | 2026-11-25 | [Linear P3](linear-p3.md) |
| client present to the frame message for 1,000 rects on the window's surface at 120 Hz | 9.77 ms mean (6.86–25.97) | 2026-11-25 | [Linear P3](linear-p3.md) |
| `NODE_PUT` including node construction on warm scene-ring pages, per node | 37 ns median (29–37) | 2026-11-25 | [Linear P3](linear-p3.md) |
| an input record to the cell's message, 12 rects on the window's surface | 418 µs mean over 61 records | 2026-11-25 | [Linear P3](linear-p3.md) |
| input to the present of the frame that shows it, and the estimated time to glass | 1.60 ms mean to present, about 16.4 ms including present to glass | 2026-11-25 | [Linear P3](linear-p3.md) |
| the compositor's first window present after its cell's start on the shared Mac | 181 ms with inputbench, 529 ms with the traced scenebench | 2026-11-25 | [Linear P3](linear-p3.md) |
| additional first-present time when Metal compiles a new shader, and the time in the fragment library and pipeline state | 230 ms more, including 199 to 211 ms and 17 to 23 ms respectively | 2026-11-14 | [m7-cold-start](m7-cold-start.md) |
| the kit's frame of 2,000 elements, build, layout and reconcile: all new; the same again, mean; one text changed, mean | 2.6 to 2.7 ms; 0.44 to 0.47 ms; 0.92 to 1.09 ms | 2026-11-18 | [home-kit](home-kit.md) |
| **The GPU ring** | | | |
| Surface state sent on open and on change | 28 bytes, 40 including the frame header and padding | 2026-11-25 | [Presentation modes](surface-presentation.md) |
| window cadence on a shared 120 Hz Studio Display XDR, 2560 × 1600 surface after warm-up | 99–100 frames/s, 227–254 missed ticks in 1,200 frames | 2026-11-25 | [Linear P3](linear-p3.md) |
| a round trip, both sides awake | 273 to 278 ns, no exit | 2026-11-10 | [m7-b1-surface-size](m7-b1-surface-size.md) |
| a client's request and its answer through the `gpu` cell | 131 to 138 µs | 2026-11-10 | [m7-a1-gpu-cell](m7-a1-gpu-cell.md) |
| frames a second on the window's WebGPU surface, the MacBook's display at 120 Hz, the surface at the screen's pixels | 119 to 120 in a window, with 0 to 8 refreshes in 1,200 without a frame | 2026-11-14 | [m7-fullscreen-hand](m7-fullscreen-hand.md) |
| the same fullscreen, nobody at the Mac; with a hand at it | 118 to 119, with 1 to 10 refreshes in 1,200 without a frame; 110 to 113, with 74 to 98 in about 1,280 | 2026-11-14 | [m7-fullscreen-hand](m7-fullscreen-hand.md) |
| the same: lost in a run's first 0.5 s; after it, with nothing over the window; after it, in a run where the menu bar came down | 2 to 5; 0 in 7 runs of 9, 8 or 9 in the others; 29 to 187 | 2026-11-14 | [m7-fullscreen-chrome](m7-fullscreen-chrome.md) |
| the same, the run's first half second not counted, the Mac's pointer hidden at the take, no menu bar, nobody at the Mac; with the pointer crossing into the strip beside the camera | 0 to 6 in 1,200, 4 or fewer in 6 runs of 8, none composited; 1 to 16 a crossing, 10 to 13 crossing every 0.6 s | 2026-11-15 | [m7-acceptance-7-fullscreen](m7-acceptance-7-fullscreen.md) |
| a client's request and its answer beside a client that presents as fast as it can | 108 to 113 µs, 109 to 143 alone | 2026-11-10 | [m7-b1-latency](m7-b1-latency.md) |
| Dawn's present to the glass on the window's surface, the MacBook's display at 120 Hz, the surface at the screen's pixels | 23.5 to 23.9 ms in a window | 2026-11-14 | [m7-fullscreen-hand](m7-fullscreen-hand.md) |
| the same fullscreen, nobody at the Mac; with a hand at it | 6.9 to 7.7 ms; 10.3 to 12.6 | 2026-11-14 | [m7-fullscreen-hand](m7-fullscreen-hand.md) |
| the same with the Mac's pointer hidden at the take and no menu bar, nobody at the Mac | 6.6 to 6.8 ms, 15.7 at most | 2026-11-15 | [m7-acceptance-7-fullscreen](m7-acceptance-7-fullscreen.md) |
| the same in a window with presents that do not wait for the screen | 8.1 to 8.2 ms | 2026-11-10 | [m7-b1-latency](m7-b1-latency.md) |
| Dawn's present to the glass for a frame after a pause with none a refresh after it, in a window: of 0.34 to 1 s; of 1.5 s or more | 23.0 to 24.1 ms, but for one of 82 at 15.4; no time from Core Animation, and 11 such frames seen on the screen by a capture | 2026-11-14 | [m7-glass-count](m7-glass-count.md) |
| a tick of the screen to its `GPU_VSYNC` on the ring | 12 to 13 µs | 2026-11-10 | [m7-b1-surface](m7-b1-surface.md) |
| an empty submit and its work-done answer, from a client in the language through the `gpu` cell | 152 to 169 µs; from the `gpu` cell's frame onto the ring to `vzrun`'s next, mean of the run, 88 to 99 | 2026-11-13 | [m7-work-done-wake](m7-work-done-wake.md) |
| 16 MiB written into a buffer from a client in the language, after the first | 2,102 to 2,707 MiB/s | 2026-11-12 | [m7-a2-wgpu](m7-a2-wgpu.md) |
| 16 MiB of a buffer mapped and read by a client in the language, after the first | 3,635 to 3,777 MiB/s | 2026-11-12 | [m7-a2-wgpu](m7-a2-wgpu.md) |
| **The app language** | | | |
| a `push` on a `buffer byte`, the pages mapped | 1.13 to 1.20 ns | 2026-11-07 | [lang-a5-growable-values](lang-a5-growable-values.md) |
| a `push` on a persistent root's `buffer byte`, its blocks written since the last commit; clean since it | 1.08 to 1.15 ns; 1.50 to 1.53 ns | 2026-11-13 | [lang-a8b-growable-roots](lang-a8b-growable-roots.md) |
| a megabyte of `push` into a block a persistent root's space did not have, its grow, map and first load | 3.37 to 3.58 ms | 2026-11-13 | [lang-a8b-growable-roots](lang-a8b-growable-roots.md) |
| a start's read of a persistent root's entry, warm: of the program's schema; of an earlier form, walked; of a later form, its fields kept | 31.2 to 43.2 ns; 308 to 326 ns; 128 to 129 µs | 2026-11-13 | [lang-a8c-schema](lang-a8c-schema.md) |
| a start's rewrite of a persistent root's object of an earlier form, 200,000 elements of 24 bytes into 32 | 60.3 to 63.7 ms | 2026-11-13 | [lang-a8c-objects](lang-a8c-objects.md) |
| a round trip between two coroutines in one cell | 19.4 to 20.3 ns, six boots, against 18.3 to 20.2 before the order of evaluation in the same sitting | 2026-11-16 | [lang-order-of-evaluation](lang-order-of-evaluation.md) |
| a warm coroutine created and awaited, empty or filling a buffer of 512-byte records | 14.31 ns empty, 72.59 ns for 2 KiB, 16.03 µs for 1 MiB, 226.74 µs for 1 MiB with explicit trim, eight cool-host boots | 2026-11-20 | [Scope-exit offers](coroutine-buffer-scope.md) |
| a round trip between two cells, `src/tests/ping.g` | 99.6 to 101.5 µs | 2026-11-09 | [lang-a7-actors](lang-a7-actors.md) |
| Init starting the C counter, first use and warm in the same instance | 0.388 ms and 0.951 ms, medians of three boots (0.365–0.497 and 0.713–3.188) | 2026-11-30 | [B1 start grants](sv-b1-start-grants.md) |
| a spawn in the language, which waits for the cell's start: into a slot never used, and on average into one used before | 3.4 to 3.9 ms, and 2.6 to 2.8 | 2026-11-14 | [lang-spawn-start](lang-spawn-start.md) |
| a spawn in the language to its cell's start, into the slot the last cell left, a slot's first reuse (the next row) left out, which the row above's average holds: one that names its cell, its table read, against one that names none, on average | 1.27 to 1.50 ms against 1.20 to 1.43, eight boots | 2026-11-15 | [lang-a8g-spawn-names](lang-a8g-spawn-names.md) |
| the first spawn into a slot a cell left, which no later spawn into it is | 17 to 27 ms, not explained | 2026-11-15 | [lang-a8g-spawn-names](lang-a8g-spawn-names.md) |
| the check of a value's links at `decode` and `send`, a link; the most a root's entry holds, 65,000, at `commit`, by that cost | 1.63 to 1.74 ns; about 0.11 ms, about 1% of a commit, which the commits do not resolve | 2026-11-13 | [lang-link-check](lang-link-check.md) |
| **Boot and build** | | | |
| Packaged compiler, compressed zip increase and cold `garden run HASH client` build of Clicker | 18,672,357 bytes and 705 ms on the physical M4 Pro | 2026-11-22 | [Bundled compiler](bundled-compiler.md) |
| Mac command launch to Home's first drawable presented by Dawn, repeat foreground boots on EL0 | 267 ms median via `./run.sh` (252–276) and 252 ms via the packaged `garden boot` (242–260) | 2026-11-21 | [Home's first frame](home-first-frame.md#the-runner-change) |
| the kernel to `Run /init`, four virtio devices | 22.5 to 27.9 ms, mean 25.2 of 20 | 2026-11-10 | [virtio-probe](virtio-probe.md) |
| `sv`'s first instruction; every cell made | mean 23.0 ms; 35.1 ms | 2026-11-10 | [virtio-probe](virtio-probe.md) |
| `garden boot` with a window, the desktop of the compositor, the gateway and the `gpu` cell, to the gateway's pong | 299 to 397 ms, mean 318 | 2026-11-14 | [m7-b4-deletion](m7-b4-deletion.md) |
| a boot from the boot space, offscreen, to the gateway's pong; a restart, `ACTIVATE` to the restarted gateway's pong | 251 to 279 ms, mean 268.0; 102.5 to 122.2 ms, median 113.9 | 2026-11-13 | [boot-slot-v2](boot-slot-v2.md) |
| init's map of the boot space and its read of a root's line, at a boot from it | 420 to 532 µs | 2026-11-13 | [boot-slot-v2](boot-slot-v2.md) |
| the build of one app in C, `tools/build-app.sh tests/hello.c` | 129 to 139 ms | 2026-11-11 | [build-app](build-app.md) |
| Mac one-app build of `tests.hello.main` and `tests.clicker.main` | Development 273.1 and 373.5 ms, packaged 208.0 and 435.7 ms, medians of five | 2026-11-27 | [Explicit builds](g2-build-workspace.md) |
| Source-cell build of Hello and Clicker | Development 373.1 and 484.7 ms, packaged 336.1 and 569.0 ms, medians of five | 2026-11-27 | [Explicit builds](g2-build-workspace.md) |
| the compiler's tests, `lang/test.sh`, 1,232 runs of the compiler in as many shells at once as the Mac has CPUs, 18 | 12.0 to 14.4 s, three runs beside other sessions' builds | 2026-11-29 | [lang-test-full-form](lang-test-full-form.md) |
| the source graph: `src/` imported into an empty session, `lang graph ... import`; a put of one definition, as `-O2` and with the build's compiler | 4.5 and 14.3 ms; 3.8 and 13.0 ms | 2026-11-12 | [l3c-source-graph](l3c-source-graph.md) |
| the tree's check of `src/`, 803 definitions and 30 programs, `lang check src`; a commit of `src/` through the source graph, which is that check and its writes, as `-O2` and with the build's compiler | 56.5 and 163.5 ms; 57.7 and 172.9 ms | 2026-11-13 | [lang-frame-fields](lang-frame-fields.md) |
| the source graph's merge of two commits of a tree of 2,000 definitions, `lang graph ... merge`: 10 and 1,000 definitions apart, clean, which is a check of the tree and 2.6 and 3.8 ms; 500 conflicts into a merge session, as `-O2` | 62.5 and 63.9 ms; 7.5 ms | 2026-11-12 | [l4-merge](l4-merge.md) |
| the source graph's app index, as `-O2`: what it adds to a commit of one definition of a tree of 1,000 apps, of 134.8 ms; `apps` of the 1,000 from the index and by the scan | 4.4 ms; 4.1 and 8.9 ms | 2026-11-13 | [l5-app-index](l5-app-index.md) |
| the source graph in the source cell, from `garden src` on the Mac, its process and the port included: a read; a put of one definition; the tree's check of `src/`, 808 definitions; a commit; the import of `src/`, open to export | 10 to 13 ms; 30 to 36; 48 to 55; 61; 163 to 168 | 2026-11-13 | [g1-source-cell](g1-source-cell.md) |
| the two hashes of a program, `lang hash`, of which the hashing itself | 12.7 to 21.6 ms, median 13.9; 20 to 143 µs | 2026-11-10 | [host-asan-start](host-asan-start.md); the hashing, [l2-hashes](l2-hashes.md) |
