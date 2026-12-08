# Measurements

## Current numbers

Use the entry for its benchmark, configuration, spread and comparison builds.
The Mac rows below use EL0 cells. Earlier nested-KVM runs in this directory
describe a different backend. Raspberry Pi 5 performance remains unmeasured.

| Quantity | Measured result | Entry |
|---|---|---|
| `tests/hello`, one synchronous NOP / batched NOP | 25.185 µs / 27 ns after the QUIC batch sender, one boot. The baseline measured 24.028 µs / 29 ns. Previous 14-boot series 23.956 µs / 27 ns. | [Dec 3, upload sender](blob-upload-provider.md#guest-hello) · [Dec 2, snapshot grants](kvr-snapshot-grant.md) · [Dec 2, selected KV](kvr-owner-mapping.md) · [Dec 2, G3](g3-label-replacement.md#guest-hello) · [Dec 1, the ring as bytes](sv-a2-ring-bytes.md#testshello) |
| Same benchmark, larger reference series | 22.044 µs / 26 ns, medians across 82 boots (21.503–23.367 µs / 25–30 ns). | [Nov 27, huge pages off](huge-pages-off.md#testshello) |
| Same benchmark, A3 mailbox close | 63.091 µs / 60 ns, medians of three boots on the shared Mac (38.865–64.592 µs / 42–67 ns). | [Dec 2, last SEND drop](sv-mailbox-close.md) |
| Browser synchronous / batched NOP | 7.91 µs / 90.5 ns on unkernel a406e9d, medians of 16 runs, measured by the host clock in headless Chromium 149. df6d726 read 9.03 µs / 118 ns in the same sitting. | [Dec 5, unkernel](unkernel-a406e9d.md) · [Nov 29, unkernel](unkernel-df6d726.md) |
| Two-cell request/reply, one doorbell per side | 50.28 µs median (48.46–52.32), six boots, 10 GiB guest. | [Nov 20, EL0](el0-cells.md) |
| First write after commit / revoke 1 GiB with backing retained | 82.71 µs per block / 5.61 ms, medians of six boots. The neighboring cell's largest counter gap during revoke had a median of 1.00 µs. | [Nov 20, EL0](el0-cells.md) |
| Init starts the C counter under one label, first use / warm | 0.388 ms / 0.951 ms, medians of three boots (0.365–0.497 / 0.713–3.188 ms). | [Nov 30, start grants](sv-b1-start-grants.md#november-30-after-executable-resources-merged) |
| Capacity on a 2 GiB guest | Startup estimate of 1,768–1,776 waiting cells with empty pools. Slot memory share 220–222 MiB across six boots. | [Nov 27, memory accounting](huge-pages-off.md) |
| First 1 MiB of stack growth, fresh / recycled after trim | 0.273 ms / 0.205 ms, medians of six boots. | [Nov 20, range grants](stack-range-grants.md) |
| KV compaction / following durable table commit | 1.922 ms / 13.101 ms, medians of five pairs, three live 256 KiB values out of 48. | [Nov 27, range discard](store-range-discard.md) |
| 1,000 rectangles, 1280 × 800 | Without a window the compositor's draw is 220 µs (209–228, six boots; 228 for the build before it in the same sitting) and a frame with the memory Display's read back 2.1 ms. A frame is 128,640 bytes of the GPU ring and a rect's put 208 of the scene ring. In a browser tab, 2.9 ms from tick to present. 100 shadows, boxes seen through a blur, cost the compositor what 100 rects do (234 and 288 µs in one sitting), and the GPU about a millisecond more for round corners over a display's worth of pixels (5.0 ms with the read back where the rects take 4.0 and square shadows 3.2). The last windowed run, on 64-byte instances, averaged 0.948 ms per compositor turn (4.530 ms maximum) and 3.760 ms from tick to present. The turn budget is 4 ms. | [Dec 7, menus](ui-menus.md) · [Dec 7, states](ui-states.md) · [Dec 6, motion](ui-motion.md) · [Dec 6, the split](ui-split.md) · [Dec 6, float records](ui-floats.md) · [Dec 6, baselines](ui-baseline.md) · [Nov 25, linear P3](linear-p3.md#pr-verification-on-the-shared-mac) |
| A description of 2,000 elements by `std.ui` | In Inter, 720 µs when nothing changed (703–741, six boots, and the parts' medians build 303, layout 39, reconcile 379; 700 for the build before text fields in the same sitting) and 4.3 ms all new, which is the shaping, once. The bitmap face before Inter read 551 and 895 µs (519 and 887 on a quiet Mac). A list's 27 rows of 10,000 take 10 µs. The pointer crossing a client's window costs that program no turn. The owner's draw of a frame of Home is 0.44 ms at the median in either face. | [Dec 8, text fields](ui-fields.md#a-description-of-2000-elements) · [Dec 7, Inter](ui-inter.md) · [Dec 7, states](ui-states.md) · [Dec 7, the client library](ui-library.md) |
| A typed character in a text field | 0.2 ms in a paragraph of 600 bytes, whatever the text's size up to its 64 KiB, and 0.32 µs a byte of the paragraph it is in: 21 ms in one paragraph of 64 KiB. A draw shapes the eight rows that show in 73 to 77 µs. Putting a text in whole is 0.32 to 0.43 µs a byte. A press on a row shapes it three times, 0.9 µs a byte of the row: 15 ms in a line of 16 KiB and 59 ms in one of 64 KiB (3.5 s before a review's fix), 0.35 to 0.38 s where the line is right parentheses, the costliest text, and 11 ms on one ligature across 32,766 soft hyphens (43 s before a fourth review's). A program's edit of a line of 64 KiB is 35 ms (70 before a second review's) and a put of it at another width 34 ms; one present's field puts and edits are refused past 1,048,576 bytes of text worked over, which is 0.33 to 0.34 s of words and 2.0 to 2.1 s of the brackets that cost the most to shape (25 minutes and more before), and the one that passes it does 0.33 to 1.8 s more at the most measured. A letter under 32,767 combining marks is shaped in 18 ms (7.7 s before a third review's) and 32,767 arrow ligatures in 37 ms (1.5 s). The scene's engine alone: medians of six boots to the press, the least and the most of three after it. 20 typed characters are 6 messages to the program. | [Dec 8, text fields](ui-fields.md) |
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
| Store and files | [Page I/O and write amplification](store-v3.md) · [Store limits](store-limits.md) · [Growing record tables](store-record-growth.md) · [Deletion](store-3c.md) · [Blob seal and pin](local-blobs.md) · [Multi-extent blobs](multi-extent-local-blobs.md) · [Retained blob storage and memory](blob-retention.md) · [Public HTTP/3 blob reads](public-blob-reads.md) · [Wired upload baseline](wired-blob-uploads.md) · [Optimized uploads and virtual networking](blob-upload-provider.md) · [Clock correction on resumed uploads](quic-event-clock.md) · [Offline file resolver](fs-offline-resolver.md) |
| KV, trees and replication | [KV workloads](k1-step-4-numbers.md) · [Tree diff and merge](k2-step-4-numbers.md) · [Peer sync](k3-step-4-numbers.md) · [Replicator](k4-step-5-numbers.md) · [Snapshot costs](k6-snapshots.md) |
| Cells and G | [C0 clone/drop pair](sv-c0-cap-pair.md) · [Ring test coverage and planted bugs](sv-a2-ring-bytes.md#the-host-tests) · [Stack growth](stack-growth-costs.md) · [Coroutine buffers](coroutine-buffer-scope.md) · [Coroutine frames sized at go](co-frames-at-go.md) · [A start of one block](start-one-block.md) · [Shared binary code](shared-binary-text.md) · [Filesystem close and coroutine scheduling](fs-seal-yield.md) · [Bound roots](lang-a8e-review.md) · [Capability loans](capability-loans.md) · [G primer size and agent cost](g-primer.md) · [Source listings from a kept tree](source-kept-tree.md) · [A function's selection from the kept model](source-function-click.md) · [A whole read of a source tree](source-whole-read.md) |
| Graphics | [GPU buffer transfers](m7-a2-wgpu.md) · [Presentation modes](surface-presentation.md) · [Home UI kit](home-kit.md) · [Changing text](changing-text.md) · [UI system baselines](ui-baseline.md) · [Float records and box coverage](ui-floats.md) · [The scene split in three](ui-split.md) · [Motion on the display's tick](ui-motion.md) · [The client library](ui-library.md) · [States](ui-states.md) · [The GPU queue's frame](wgpu-frames.md) · [Scrollbars](ui-scrollbars.md) · [The kit's text in Inter](ui-inter.md) · [Menus and shadows](ui-menus.md) · [Text fields](ui-fields.md) |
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
