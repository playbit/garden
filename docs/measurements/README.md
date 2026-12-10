# Measurements

## Current numbers

Use the entry for its benchmark, configuration, spread and comparison builds.
The Mac rows below use EL0 cells. Earlier nested-KVM runs in this directory
describe a different backend. Raspberry Pi 5 performance remains unmeasured.

| Quantity | Measured result | Entry |
|---|---|---|
| `tests/hello`, one synchronous NOP / batched NOP | 1.149 µs / 5 ns, medians of three boots (1.115–1.202 µs / 5–6 ns), a doorbell answered on the cell's CPU. `main` before it in the same sitting 32.644 µs / 30 ns (24.347–33.745 µs), above its records. Previous 14-boot series 23.956 µs / 27 ns. | [Dec 6, sync doorbell](sync-doorbell.md) · [Dec 2, snapshot grants](kvr-snapshot-grant.md) · [Dec 1, the ring as bytes](sv-a2-ring-bytes.md#testshello) |
| Same benchmark, larger reference series, the pipe doorbell before Dec 6 | 22.044 µs / 26 ns, medians across 82 boots (21.503–23.367 µs / 25–30 ns). | [Nov 27, huge pages off](huge-pages-off.md#testshello) |
| Same benchmark, A3 mailbox close, the pipe doorbell | 63.091 µs / 60 ns, medians of three boots on the shared Mac (38.865–64.592 µs / 42–67 ns). | [Dec 2, last SEND drop](sv-mailbox-close.md) |
| Browser synchronous / batched NOP | 7.91 µs / 90.5 ns on unkernel a406e9d, medians of 16 runs, measured by the host clock in headless Chromium 149. df6d726 read 9.03 µs / 118 ns in the same sitting. | [Dec 5, unkernel](unkernel-a406e9d.md) · [Nov 29, unkernel](unkernel-df6d726.md) |
| G two-cell request/reply (`tests.ping`), round trip | 2.62–2.75 µs, three boots, on the sync doorbell, where it took 19.1–24.0 µs before. Every round trip a hand-off. On the pipe doorbell before Dec 6, 46.6–50.0 µs against 87.9–110.4 µs. | [Dec 7, a send with its recv's WAIT](g-send-then-recv.md) |
| Two-cell request/reply, one doorbell per side | 2.498 µs median (2.394–2.579), `tests/handoff`, six passes in two boots, where `main` took 49.33 µs (48.53–51.54). With two doorbells a side 19.24 µs (18.80–20.02). | [Dec 6, sync doorbell](sync-doorbell.md) · [Nov 20, EL0](el0-cells.md) |
| A `WAIT`'s deadline, how late the cell wakes, a sleep of 1 ms | 300 to 1,032 µs late, means of 100 sleeps in each of six boots, the worst sleep of a boot 0.4 to 26 ms late, on a Mac under load: the host's wake of an idle vCPU. `tests/hello` and the hand-off's round trip are as `main`'s in the same sitting. In G, a round trip between two cells is 24.0 µs while a coroutine of the cell waits until a deadline, 3.4 without. | [Dec 9, a WAIT with a deadline](wait-deadline.md) |
| Agent port, a 1 MiB record into the guest / out of it | 1,072 / 1,131 MB/s, medians of 30 passes in ten boots (756–1,343 / 620–1,242), 3.7 / 3.5 µs per 4,000 bytes, where `main` took 274 / 398 MB/s (242–346 / 309–619). A record of 4,000 bytes costs its round trip, about 80 µs. `garden blob put` 199 MB/s where it was 134. | [Dec 9, port pulls](port-pulls.md) |
| First write after commit / revoke 1 GiB with backing retained | 82.71 µs per block / 5.61 ms, medians of six boots. The neighboring cell's largest counter gap during revoke had a median of 1.00 µs. | [Nov 20, EL0](el0-cells.md) |
| One 36 MB blob pinned, mapped whole and 256 KiB of it read, first cell / a second cell | 6.03 ms / 0.98 ms, medians of five boots (5.11–6.66 / 0.83–1.23 ms), where `main` took 84.9 / 74.2 ms in the same sitting. `sys.fs` is charged no memory for a mapping, where it held 36 MiB for each, and an object only while its reply waits to be taken: the mapping cell's slot pays one of its 128 for the body and one for each 16 MiB extent, 4 here. The block pool holds 2 MiB for each block read, 4 MiB here, shared by both cells. | [Dec 8, whole-body map](blob-map.md) · [Dec 9, Space charges](sv-space-charge.md) |
| A start of a program with one blob constant from the store, 3 bytes / 5 MiB | 1.19 ms / 2.26 ms, medians of 40 starts in two boots (1.06–4.60 / 2.06–3.38 ms), where `main` took 1.21 / 14.17 ms in the same sitting. The cell is handed a 4 KiB blob table and the store's own blocks, where it was handed a copy charged to its slot. | [Dec 9, blob constants mapped from the store](blob-constant-start.md) |
| `garden blob put` of a public blob, 5 GiB on a 2 GiB guest | 33.9 s, 151 MiB a second, the seal included; the first of two runs. No cell holds a blob whole, where the source cell gathered it and refused 8 MiB. | [Dec 9, a blob put and read in pieces](blob-stream.md) |
| `garden blob read`, 5 GiB / 33.5 GB on a 2 GiB guest, an answer 2 MiB | 13.3–16.4 s, six reads / 94.5–112.4 s, four, on a busy Mac. With answers of 8 MiB, 16.6–19.6 s and 103.8–104.8 s, and three reads of eleven ended the gateway, the port's 4 MiB in `sv` full. | [Dec 9, 33.5 GB](blob-33g.md#the-read-and-an-answer-that-fits-the-port) |
| A 33.5 GB public blob on a 2 GiB guest, a 64 GiB store: put / a blob constant's start / a pass over its 15,983 blocks / over every page | 210 s, 152 MiB a second / 3.3–4.3 ms / 19.5–20.1 s first and 20.8–22.2 s again, 1.4–1.6 GiB a second, each pass loading every block (45.6 s on the busiest boot) / 25.0–27.4 s. Every sum as the Mac's file gives. | [Dec 9, 33.5 GB](blob-33g.md) |
| A blob constant mapped and read through, its extents opened at their first touch: 600 MiB / 1.9 GiB / 5 GiB on a 2 GiB guest | A first pass over every block 403–419 ms / 972–1,064 ms / 2.63–2.73 s, as `main` for the first two, which does not map the third. A second pass 41–48 µs / 910–994 ms / 2.55–2.66 s: past the 64 extents a cell keeps open, 1 GiB, a closed extent's blocks are loaded again, a fifth slower than `main` at 1.9 GiB and 2.5 times on reads far apart. A start 1.6–4.3 ms whatever the size. | [Dec 9, extents at their first touch](blob-lazy-extents.md) |
| A spawn in a program of 20 store blobs, of a cell that reads none / one; that cell's first read | 0.45 / 0.50 ms and 158 µs, medians of ten loads in the quieter of two boots each, where `main` took 1.65 / 1.76 ms and 81 µs: a cell maps a store blob at its first use, where every cell mapped all of its program's at its start. A program of 16 blobs of 16 MiB spawns 8 cells that read one each, where `main`'s sixth ended in its start with `SYS_E_FULL`. | [Dec 9, a store blob at its first use](blob-first-use.md) |
| A push that stores, and a cold start, of a binary in the cache: 11 KB / 1 MiB / 3 MiB | Push 1.8 / 12.2 / 21.2 ms, where `main` took 0.5 / 14.0 ms and refused the third; a cold start a second later 1.1 ms for the small one on both builds, 2.7 and 7.4 ms for the others. Medians of seven boots on a loaded Mac. 48 MiB is pushed in 0.3 s and started cold in 45 ms. | [Dec 9, a cached binary in a Space](binary-cache-spaces.md) |
| Init starts the C counter under one label, first use / warm; a cell's `CELL_SPAWN` of a catalog program | 0.560 ms / 0.473 ms, medians of nine boots on the shared Mac (0.421–2.608 / 0.308–1.095 ms), where the two ops before it took 0.518 / 0.462 ms in the same sitting. A child's spawn 0.429 ms, the median of nine boots' medians of 40 (0.369–0.669), where it took 0.465. | [Dec 9, one op makes a cell](cell-spawn-one-op.md) · [Nov 30, start grants](sv-b1-start-grants.md#november-30-after-executable-resources-merged) |
| Capacity on a 2 GiB guest | Startup estimate of 1,773–1,774 waiting cells with empty pools. Slot memory share 220 MiB across six boots. Twelve trees of `tests/cells` are 1,402 and 1,459 cells at once, where `main` stopped at 972 on its table of 1,024 objects. On 4 GiB, 1,428 cells beside a cell holding 1 GiB. | [Dec 9, object table](object-table-growth.md) |
| First 1 MiB of stack growth, fresh / recycled after trim | 0.273 ms / 0.205 ms, medians of six boots. | [Nov 20, range grants](stack-range-grants.md) |
| KV compaction / following durable table commit | 1.922 ms / 13.101 ms, medians of five pairs, three live 256 KiB values out of 48. | [Nov 27, range discard](store-range-discard.md) |
| 1,000 rectangles, 1280 × 800 | Without a window the compositor's draw is 220 µs (209–228, six boots; 228 for the build before it in the same sitting) and a frame with the memory Display's read back 2.1 ms. A frame is 128,640 bytes of the GPU ring and a rect's put 208 of the scene ring. In a browser tab, 2.9 ms from tick to present. 100 shadows, boxes seen through a blur, cost the compositor what 100 rects do (234 and 288 µs in one sitting), and the GPU about a millisecond more for round corners over a display's worth of pixels (5.0 ms with the read back where the rects take 4.0 and square shadows 3.2). A group at an opacity over draws that overlap is one picture, which costs the compositor a pass, 0.14 to 0.19 ms of its draw, and a group's rounded clip nothing that shows (the least composite of a boot, under another's load). The last windowed run, on 64-byte instances, averaged 0.948 ms per compositor turn (4.530 ms maximum) and 3.760 ms from tick to present. The turn budget is 4 ms. | [Dec 8, scopes](ui-scopes.md) · [Dec 7, menus](ui-menus.md) · [Dec 7, states](ui-states.md) · [Dec 6, motion](ui-motion.md) · [Dec 6, the split](ui-split.md) · [Dec 6, float records](ui-floats.md) · [Dec 6, baselines](ui-baseline.md) · [Nov 25, linear P3](linear-p3.md#pr-verification-on-the-shared-mac) |
| A description of 2,000 elements by `std.ui` | In Inter, 733 µs when nothing changed (750 at the median, and the parts' medians build 331, layout 41, reconcile 380) and 4.5 ms all new, which is the shaping, once: the least of eight boots under another's load, where the bitmap face before it read 551 and 895 µs (519 and 887 on a quiet Mac). A list's 27 rows of 10,000 take 10 µs. The pointer crossing a client's window costs that program no turn. The owner's draw of a frame of Home is 0.44 ms at the median in either face. | [Dec 7, Inter](ui-inter.md) · [Dec 7, states](ui-states.md) · [Dec 7, the client library](ui-library.md) |
| 48 changing GUI lines, offscreen | Median compositor time was 6.28 ms for Inter, 11.89 ms with four common emoji and 187.81 ms with the cached flag workload. | [Nov 30, GUI text and COLRv1](gui-color-text.md) |
| Window cadence, 120 Hz Studio Display XDR | 227 and 254 missed ticks per 1,200 frames at 2560 × 1600. Allowance is four. Input record to present averaged 1.60 ms in the input benchmark, with an estimated 16.4 ms to glass. | [Nov 25, cadence and input](linear-p3.md) |
| Repeat foreground boot to Home's first Dawn present | Checkout under compiler load 492 ms (474–545 ms). Earlier packaged median 252 ms (242–260 ms). | [Nov 30, deferred DHCP](deferred-dhcp.md) · [Nov 21, Home startup](home-first-frame.md#the-runner-change) |
| `sv` start through a QUIC caller's connection, one echo and its exit | 42 to 60 ms in ten boots, where it took 1,015 to 1,019 ms, with the DHCP lease some 30 to 45 ms in. 13 to 15 ms in eight when another VM keeps the Mac's DHCP server running. | [Dec 1, the provider waits for a route](udp-route.md) |
| MCP one-line edit through replacement Clicker frame | 549.3 ms median across 100 builds (481.1–997.7 ms). | [Dec 2, label replacement](g3-label-replacement.md#a-one-line-edit-through-mcp) |
| An Ed25519 login proof, signed in the caller's cell / through the vault | 1.72 ms / 1.67 ms, medians of three boots of 50 calls (1.69–1.80 / 1.65–1.79 ms). The round trip alone, a `get` of an absent name, 0.10 ms. A vault `put`, one commit, 9.2 ms. | [Dec 2, the vault](vault-signing.md) |
| One-app builds, Hello / Clicker | Development SDK: 299.7 / 397.9 ms direct, 492.3 / 592.5 ms via the source cell. Packaged: 208.0 / 435.7 ms direct, 336.1 / 569.0 ms via the cell. Medians of five. | [Dec 2, init cache and development SDK](g2-init-cache.md) · [Nov 27, packaged SDK](g2-build-workspace.md) |

For a subsystem change, go directly to the relevant series.

| Subsystem | Measurements |
|---|---|
| Store and files | [Page I/O and write amplification](store-v3.md) · [Store limits](store-limits.md) · [A volume that grows](store-growth.md) · [Growing record tables](store-record-growth.md) · [Deletion](store-3c.md) · [The binary cache in Spaces](binary-cache-spaces.md) · [Blob seal and pin](local-blobs.md) · [Whole-body map with no copy](blob-map.md) · [A blob put and read in pieces](blob-stream.md) · [A mapped body's extents at their first touch](blob-lazy-extents.md) · [33.5 GB put, read and mapped](blob-33g.md) · [A store blob mapped at its first use](blob-first-use.md) · [A Space capability's charge](sv-space-charge.md) · [Multi-extent blobs](multi-extent-local-blobs.md) · [Retained blob storage and memory](blob-retention.md) · [Public HTTP/3 blob reads](public-blob-reads.md) · [Wired upload baseline](wired-blob-uploads.md) · [Optimized uploads and virtual networking](blob-upload-provider.md) · [Clock correction on resumed uploads](quic-event-clock.md) · [Offline file resolver](fs-offline-resolver.md) |
| KV, trees and replication | [KV workloads](k1-step-4-numbers.md) · [Tree diff and merge](k2-step-4-numbers.md) · [Peer sync](k3-step-4-numbers.md) · [Replicator](k4-step-5-numbers.md) · [Snapshot costs](k6-snapshots.md) |
| Cells and G | [C0 clone/drop pair](sv-c0-cap-pair.md) · [Ring test coverage and planted bugs](sv-a2-ring-bytes.md#the-host-tests) · [Stack growth](stack-growth-costs.md) · [Coroutine buffers](coroutine-buffer-scope.md) · [Coroutine frames sized at go](co-frames-at-go.md) · [A start of one block](start-one-block.md) · [Shared binary code](shared-binary-text.md) · [Filesystem close and coroutine scheduling](fs-seal-yield.md) · [A WAIT with a deadline](wait-deadline.md) · [Bound roots](lang-a8e-review.md) · [Capability loans](capability-loans.md) · [G primer size and agent cost](g-primer.md) · [Source listings from a kept tree](source-kept-tree.md) · [A function's selection from the kept model](source-function-click.md) · [A whole read of a source tree](source-whole-read.md) |
| Graphics | [GPU buffer transfers](m7-a2-wgpu.md) · [Presentation modes](surface-presentation.md) · [Home UI kit](home-kit.md) · [Changing text](changing-text.md) · [UI system baselines](ui-baseline.md) · [Float records and box coverage](ui-floats.md) · [The scene split in three](ui-split.md) · [Motion on the display's tick](ui-motion.md) · [The client library](ui-library.md) · [States](ui-states.md) · [The GPU queue's frame](wgpu-frames.md) · [Scrollbars](ui-scrollbars.md) · [The kit's text in Inter](ui-inter.md) · [Menus and shadows](ui-menus.md) · [Scopes](ui-scopes.md) · [Text fields in the kit](ui-fields.md) · [A canvas with a display list](ui-canvas.md) · [Effects](ui-effects.md) · [Images of a program's own](ui-images.md) · [A GPU stream for a compositor's client](ui-gpu-stream.md) · [Backdrop](ui-backdrop.md) |
| Networking and tools | [Native QUIC cutover](quic-retirement.md) · [Provider comparison](quic-native.md) · [Hybrid AP handshakes](pqc-ap-quic.md) · [AP reconnect](ap-reconnect.md) · [Vault operations](vault-signing.md) · [Packaged compiler](bundled-compiler.md) · [Compiler tests](lang-test-full-form.md) · [CI toolchain and app-index tests](ci-app-index.md) · [CI on the Playbit Mac mini](ci-playbit-mac.md) · [Shared CI package cache](ci-blob-cache.md) · [Host compiler sanitizer and batching experiments](ci-lang-batch.md) |

Find other entries by benchmark, symbol or title, for example
`rg -il 'tests/kvbench' docs/measurements`. Read only the cited entry.

## The usual machine

Use the setup for the date of the run and the overrides in its entry.

### November 2026 Mac setups

The linked setups use an Apple M5 Max (Mac17,7, 18 logical CPUs),
macOS 27.2 and 16 KiB Mac pages. **M5 Max host** identifies the machine
alone. **Garden VM** adds Virtualization.framework, Garden Linux 7.3.3
with `linux/garden.config`, 4 KiB Linux pages, four vCPUs and 2,048 MiB
by default.
**Nested KVM** ran a VM per cell inside that guest. **EL0** ran cells as
Linux processes with nesting disabled. Each entry gives its overrides,
including guest RAM, disk mode and kernel variants. The earlier notes
call the Linux page size the “host page size” because Linux hosted KVM.
In those entries a cell’s “image” is its binary (`SYS_IMAGE_RAM` became
`SYS_BINARY_RAM`).

## Adding an entry

- For ring, doorbell, scheduling, fault or mapping changes, run
  `./run.sh _build/tests/hello.bin` before and after. Hello times one
  million synchronous NOPs and one million batched NOPs (1,000 per
  doorbell) and cross-checks the cell counter against the supervisor's monotonic clock.
- Alternate the two builds in one sitting. Record machine, kernel, page
  sizes and nesting, or cite the usual machine and list differences.
  Include the workload, sample count, units, spread and incomplete runs.
- Write a new `docs/measurements/<change>.md` headed
  `# YYYY-MM-DD, change, quantity`. Keep merged entries intact. Replace
  the current row a measurement moves and link to the new entry. Keep
  behavioral transcripts and suite output in the PR.
