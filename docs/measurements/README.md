# Measurements

## Current numbers

Browse [current results by benchmark](current/) or search with
`rg -i 'two-cell' docs/measurements/current`. Each summary links to the
entries with the workload, configuration, spread and comparison builds.
See [tests/hello](current/hello.md) for synchronous and batched NOP timings.

The Mac results use EL0 cells. Earlier nested-KVM runs in this directory
describe a different backend. The [Raspberry Pi 5 run](pi5-hello.md) uses
EL0 cells on hardware.

## Selected series

| Subsystem | Measurements |
|---|---|
| Store and files | [Preparing roots in the store model](prepared-roots.md) · [Page I/O and write amplification](store-v3.md) · [Store limits](store-limits.md) · [A volume that grows](store-growth.md) · [Growing record tables](store-record-growth.md) · [Deletion](store-3c.md) · [The binary cache in Spaces](binary-cache-spaces.md) · [Blob seal and pin](local-blobs.md) · [Whole-body map with no copy](blob-map.md) · [A blob put and read in pieces](blob-stream.md) · [A mapped body's extents at their first touch](blob-lazy-extents.md) · [The model a blob constant](llm-model-mapped.md) · [33.5 GB put, read and mapped](blob-33g.md) · [The store read with O_DIRECT, not taken](store-direct-reads.md) · [A store blob mapped at its first use](blob-first-use.md) · [A Space capability's charge](sv-space-charge.md) · [Multi-extent blobs](multi-extent-local-blobs.md) · [Retained blob storage and memory](blob-retention.md) · [Public HTTP/3 blob reads](public-blob-reads.md) · [Wired upload baseline](wired-blob-uploads.md) · [Optimized uploads and virtual networking](blob-upload-provider.md) · [Clock correction on resumed uploads](quic-event-clock.md) · [Offline file resolver](fs-offline-resolver.md) · [Waiting for a file revision](fs-wait.md) · [Ten filesystem sessions](fs-sessions.md) · [Branches of one history](fs-branches.md) · [Small bodies kept in memory](fs-small-bodies.md) |
| KV, trees and replication | [KV workloads](k1-step-4-numbers.md) · [Tree diff and merge](k2-step-4-numbers.md) · [Peer sync](k3-step-4-numbers.md) · [A peer's save shown before its flush](live-link-visible-first.md) · [An edit shown in Home on another Mac](home-two-macs.md) · [Replicator](k4-step-5-numbers.md) · [Snapshot costs](k6-snapshots.md) |
| Cells and G | [Shares nest](share-nesting.md) · [Share counts through one funnel](share-funnel.md) · [A share of a half](share-a-half.md) · [A share of memory alone](share-memory-alone.md) · [C0 clone/drop pair](sv-c0-cap-pair.md) · [Ring test coverage and planted bugs](sv-a2-ring-bytes.md#the-host-tests) · [Stack growth](stack-growth-costs.md) · [Coroutine buffers](coroutine-buffer-scope.md) · [Stacks claimed by live values](live-data-stacks.md) · [Native G results left where they lie](native-results.md) · [Awaited results taken over](awaited-results.md) · [Arguments read in place](borrowed-arguments.md) · [One copy for a written argument](one-argument-copy.md) · [Replacing records with slices](native-record-replacement.md) · [Coroutine frames sized at go](co-frames-at-go.md) · [A start of one block](start-one-block.md) · [Shared binary code](shared-binary-text.md) · [Filesystem close and coroutine scheduling](fs-seal-yield.md) · [A WAIT with a deadline](wait-deadline.md) · [Bound roots](lang-a8e-review.md) · [Capability loans](capability-loans.md) · [G primer size and agent cost](g-primer.md) · [Source listings from a kept tree](source-kept-tree.md) · [A function's selection from the kept model](source-function-click.md) · [A whole read of a source tree](source-whole-read.md) · [The compiler's unit at 4.5 MiB](lang-unit-4-5-mib.md) · [Whole-tree compiler workspace](lang-tree-capacity.md) · [Checking without generating C](check-without-emission.md) · [Home's documents in Home](home-documents.md) |
| Graphics | [Direct Extended Display P3](mac-direct-p3.md) · [GPU buffer transfers](m7-a2-wgpu.md) · [Presentation modes](surface-presentation.md) · [Home UI kit](home-kit.md) · [Changing text](changing-text.md) · [Shared glyph outlines](shared-glyph-outlines.md) · [UI system baselines](ui-baseline.md) · [The baselines on a quiet Mac, and in a window](ui-baseline-quiet.md) · [Float records and box coverage](ui-floats.md) · [The scene split in three](ui-split.md) · [Motion on the display's tick](ui-motion.md) · [The client library](ui-library.md) · [States](ui-states.md) · [The GPU queue's frame](wgpu-frames.md) · [Scrollbars](ui-scrollbars.md) · [The kit's text in Inter](ui-inter.md) · [Menus and shadows](ui-menus.md) · [Scopes](ui-scopes.md) · [Text fields in the kit](ui-fields.md) · [Shaping and wrapping](ui-text.md) · [Large fields](ui-text-slices.md) · [Text on device pixels](ui-text-pixels.md) · [A canvas with a display list](ui-canvas.md) · [Effects](ui-effects.md) · [Images of a program's own](ui-images.md) · [A GPU stream for a compositor's client](ui-gpu-stream.md) · [Backdrop](ui-backdrop.md) · [Shared textures](ui-shared-texture.md) |
| Networking and tools | [Native QUIC cutover](quic-retirement.md) · [Provider comparison](quic-native.md) · [Streams from shared pages](quic-stream-memory.md) · [Hybrid AP handshakes](pqc-ap-quic.md) · [AP reconnect](ap-reconnect.md) · [Vault operations](vault-signing.md) · [Packaged compiler](bundled-compiler.md) · [Guest compiler size](guest-compiler-size.md) · [The compiler as a program](compiler-program.md) · [An installation's key without a Linux service](installation-grant.md) · [A result read in place](compiler-result.md) · [A build's result as one Memory](build-result-memory.md) · [A first launch's object](first-launch-object.md) · [What vouches for a selection](approval-study.md) · [Compiler tests](lang-test-full-form.md) · [CI toolchain and app-index tests](ci-app-index.md) · [CI on the Playbit Mac mini](ci-playbit-mac.md) · [Programs shared between worktrees](program-cache.md) · [Many programs checked from one reading](check-each.md) · [Shared CI package cache](ci-blob-cache.md) · [Host compiler sanitizer and batching experiments](ci-lang-batch.md) · [All that a saved program can start](saved-programs.md) · [Garden in Nitro Sandboxes](hosted-graviton.md) · [A test batch on another machine](hosted-test-batch.md) · [Tests built and run by one Garden](combined-test-batch.md) |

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
  doorbell) and cross-checks the cell counter against Bedrock's monotonic clock.
- Alternate the two builds in one sitting. Record machine, kernel, page
  sizes and nesting, or cite the usual machine and list differences.
  Include the workload, sample count, units, spread and incomplete runs.
- Write a new `docs/measurements/<change>.md` headed
  `# YYYY-MM-DD, change, quantity`. Leave merged entries intact. Put
  behavioral transcripts and suite output in the PR.
- Update `current/<benchmark>.md` for each affected benchmark. Reuse
  its filename across runs. For a new benchmark, choose a stable name
  such as `quic-upload.md`. Give the quantity and configuration in the
  heading, summarize the result with units, and link to the entry with
  `[date, change](../<change>.md)`. Routine measurements need no README edit.
