# 2026-12-17, G4 prepared programs, lifetime and sharing

**Keep the checked direct edges once. Give each running cell a reference
to its own part of that selection.** Reuse the same admitted backing while
it has owners. Preparing identical bytes twice can use twice the physical
memory. Keeping a whole selection for a surviving child can also retain
an unrelated desktop.

[Milestone 12](../project.md#6-milestones-after-m0) toward 13, the
[live experiment](../source_plan.md#retiring-the-executable-catalog)
from [#408](https://github.com/playbit/garden/pull/408) and
[#411](https://github.com/playbit/garden/pull/411). The test is whether
two early cells keep their exact code through later launches and collection
without charging for every program ever started. [Run the experiment](../../tools/lifetime-study/README.md).

## What changed in the disposable image

The [patch](../../tools/lifetime-study/live.patch) continues the recovered
six-file prototype on `ce071c76`. Init reads already built, authenticated
rows for the active toolchain. It deduplicates code identity P within
one choice, captures executable digest B, follows direct content by
digest and uses one byte per child ordinal. It takes a free pool object's
frozen Memory or copies a busy object. It checks the trailer and binds
children before parents. A missing row, incompatible build, cycle or
overfull choice fails. There is no build on a selection miss here.

```mermaid
flowchart LR
    I[Init] -->|Verified B and direct handles| R[Sealed parent]
    R -->|Hold| S[Survivor]
    R -->|Hold| U[Unused sibling]
    S -->|Hold| W[Worker]
    C[New owner] -->|Cell handle| D[Surviving cell]
    D -->|Own image| S
    D -->|Received P after collection| W
```

Bedrock verifies the image, including its installed runtime, key and
digest. An execute-only capability to immutable Memory travels in the
private reply. Admission still checks the expected argument and bindings.
The cell holds its image directly. Resolving P walks only sealed children
from that cell, including itself. The existing bound-object lists keep
the dependencies alive and release them through ordinary mailbox cleanup.
A raw P sent as data changes no holds. In the example, after the parent
exits only the survivor and worker remain. The survivor refuses the sibling
even though the calling launcher successfully started it.

The recovered version listed every descendant at each node. The new
version binds only direct children. For a chain of 60 programs this
reduces the theoretical 1,770 holds to 59. The lookup now walks a bounded
graph with a local worklist. One choice fits 60 nodes, including direct
content. A node can name 59 children plus its asset table. The experiment
borrows the 96 bound-list slots from assets, so simultaneous choices
can still exhaust that independent resource. Init pays for the seals and
bindings. This is unsuitable as general admission policy for arbitrary
clients. The production ABI, formats and images are unchanged.

## Sequential starts

One guest holds revision zero and a parent with a still unused worker.
Each subsequent revision adds its own index to an input. The driver
checks the sum. The first attempt at 1,000 stopped when Garden clamped
exit 256 to 255. Use 7 through index 248, then 123 minus the requested
index. Only the correct revision can return 123 for that input.
The driver also repeats revision zero 100 times, collects, then asks the
held parent to start its worker on 42. It must return 47. The edit session
has ended. All executable build work precedes the timed interval.

The catalogue admits the parent and 31 revisions. With 30 revisions
the worker fits. With 40 it refuses revisions 31 through 39 and the worker.
The reported successful repeat starts can therefore mask a failed trial.
The live path has no resident selection cache in this test.

Three timed boots per case. Each uses a separate clone or the original
halted profile for its build and count. Times are ranges of per-boot
medians from channel creation's completion to spawn return, excluding
the send and await. Only successful starts contribute. Each boot has
100 repeats. First starts cover indices 1 onward.

| Path | Successful first starts after zero | Median first, ms | Median repeat, µs | Delayed worker |
|---|---:|---:|---:|---|
| Catalogue, 30 | 29 | 1.00–1.26 | 156–187 | 47 |
| Catalogue, 40 | 30 | 1.25–3.81 | 158–222 | Refused |
| Live, 30 | 29 | 1.17–1.31 | 389–597 | 47 |
| Live, 40 | 39 | 1.05–2.15 | 398–704 | 47 |
| Live, 1,000 | 999 | 1.44–1.79 | 525–1,363 | 47 |

The guest compiler built exactly 1,000 distinct revisions during setup.
The driver and both held programs started without a compiler job during
the trial. With the two early cells still running, collection removed
1,002 binaries including the delayed worker. All 1,102 seals were freed
by the end. From request 100 to 1,100 init made 1,000 frozen reads
and zero copies from busy pool objects. Locked sealing took 30.25–33.09 ms
in total per boot, collection 141–174 ms. The driver embeds all 1,000
keys and its 147,716-byte executable costs one extra 65,536-byte unit.
This explains the change to 7,307,109 init bytes at both holds and
8,026,241 after exit. The peak selected population was identical at
30, 40 and 1,000.

The catalogue's warm lookup was cheaper. Its holder never let the
executable go. The live version repeated preparation even when revision
zero was running. The table below counts the selected executable objects
in the live version.

| Selected images | Logical bytes | Rounded Memory charge |
|---|---:|---:|
| Parent, worker and revision zero | 194,754 | 327,680 |
| Peak with one more revision | 260,790 | 458,752 |
| After all exits | 0 | 0 |

Counts change at sealing and last release. They include dormant workers,
exclude unsealed staging buffers, duplicate cell mappings, private tails,
asset tables, the ordinary object pool and program RAM. They are exact
high-water marks for this population. Only the checkpoints sample total
payer charge. At the two holds, before and after churn, init has 16
handles, 15 charged objects and 7,241,573 bytes held in the short runs.
After exit its charge is 7,960,705 bytes. Relative to before starting
the trial, the remainder is a 131,072-byte pool allocation for the driver,
a 1,048,576-byte listing buffer allocated on the first
[`binaries` request](https://github.com/playbit/garden/blob/ce071c76d3a52dbc58bd08d3b4116a22a42dc692/apps/init.c#L5019) and two 441-byte object
charges. The listing itself changes the measurement. The driver's own
share returns to zero.

## Ownership under overlap and termination

Three boots from the 17-revision fixture used a sleeper that reads both
asset payloads. These totals cover every sealed executable in the guest,
including two held references for the separate native caller. Six earlier
boots checked only lengths. Reading the bytes added 208 bytes of code
per sleeper image. The two pending images grew by 416 bytes together,
with the same rounded charge.

| Checkpoint | Sealed / freed | Live bytes | Memory charge | Init handles | Init held bytes |
|---|---:|---:|---:|---:|---:|
| Before native load | 0 / 0 | 0 | 0 | 14 | 6,780,175 |
| Two pending | 954 / 952 | 129,320 | 131,072 | 17 | 7,111,824 |
| Parent live | 959 / 953 | 392,478 | 524,288 | 19 | 7,639,640 |
| Parent exited | 959 / 955 | 258,974 | 327,680 | 19 | 7,441,268 |
| 18 concurrent starts | 977 / 955 | 1,447,526 | 2,686,976 | 19 | 9,816,440 |
| After collection and two more starts | 977 / 955 | 1,447,526 | 2,686,976 | 20 | 10,865,457 |
| Both callers exited | 977 / 977 | 0 | 0 | 18 | 8,026,682 |

The last row is fully accounted for by the baseline plus the listing
buffer, 65,536 and 131,072 bytes for the two driver binaries and three
object charges. The peak selected image charge was 2,686,976 bytes.
The 18 waiting revisions alone shared a payer with the G driver and the
survivor, holding 64,359,162 bytes together in the recorded snapshot.
There were 17 different revisions despite the normal 16-slot pool.

* **Abandonment.** Close 100 reply readers immediately, drop 100 delivered
  tokens, try mapping, copying and cloning a token for reading, try
  ordinary Memory, alter P and the argument key and try supplying assets.
  The checks reject those uses. The close races the send. The counts
  establish cleanup across the race without assigning a winner to each
  iteration. Leave a delivered token untouched until the caller exits.
* **Termination.** After 200 checked natural exits, start 100 sleepers,
  drop each reference, wait for READY and drop the last Cell handle.
  Every stop precedes the sleeper's natural return. The native caller
  later starts two more sleepers from one pending token after collection,
  drops it immediately and observes both results.
* **Assets.** Each revision checks the length of Inter from the public
  catalogue. For the two-asset sleeper init builds a private table
  binding one public catalogue object for the font and shader. The caller drops
  50 unused preparations, stops 100 and holds two. All 152 tables use
  this path. The two running sleepers share one table. After collection
  and release of the caller's reference, each sums all 78,776 font
  bytes and 10,515 shader bytes. The sums must match the source files
  (4,809,454 and 734,814). Relative to final idle, the last busy sample
  holds 2,686,976 image bytes plus 131,072 private table bytes and 47
  charged objects at 441 bytes each. Those are 22 images, 3 code edges,
  20 asset edges, 2 tables and 2 bound catalogue references. No table
  charge survives. Private filesystem content, pager failure and
  filesystem restart remain untested.

## Physical sharing and cost

Guest Linux pagemap at a hold, 4 KiB pages. Every reported task page
matched its backing frame. These are guest frames, independent of host
page size. The first pair used two independent selections of the same
revision. The second used one selection of the two-asset sleeper twice.

| Pair | RX pages per cell | Unique backing frames | Shared frames | Bytes copied per writable tail |
|---|---:|---:|---:|---:|
| Independently prepared | 16 | 32 | 0 | 452 |
| Reuse one reference | 15 | 15 | 15 | 3,220 |

The runtime page was common to both pairs. Separate preparation did
not intern equal binaries. Each independent load could take a new
frozen copy from storage even when the pool-to-seal copy count was zero.
For example, between requests 100 and 200 of the native probe, init
made 100 frozen reads and zero copies from busy pool objects.

The native test times request through exit and drop for 100 fresh starts,
then 100 from a single retained token, excluding its initial lookup.
Across the three payload checks the means were **615–948 µs** fresh
and **300–481 µs** reused. Across all nine boots the ranges were
615–1,258 µs and 298–2,027 µs. Reuse took less time in eight runs.
In the fifth boot fresh took 1,151 µs and reuse took 2,027 µs.
This is a one-entry caller cache. Releasing
its reference during running starts does not revoke their holdings.
The tests have fixed order, console output and varying host load. The
locked sealing operation including SHA-256 took 20.01–28.92 ms total
for 977 seals per boot, with per-boot maxima of 67–2,193 µs. This excludes
lookup, loading, scheduler lock waits, admission and release.

For preparation alone, request and drop a leaf, a root with eight
unused children twice, then the leaf again, 25 times per batch.
For the three payload runs leaf means ranged from **236–363 µs** and wide
means from **1.83–2.13 ms**. Across all nine boots the ranges were
228–1,379 µs and 1.83–3.11 ms.
The 69,676-byte root and eight 60,148-byte children held 550,860 bytes
and cost 655,360 bytes of Memory. The children alone added 524,288
charged bytes and eight object entries plus eight bound holds.
No child needed to run to incur that cost. The current eager path makes
this work recur on every fresh choice.

## Can persistence and execution use the same dependencies?

Yes for the observed code edges. The [foundation experiment](https://github.com/playbit/garden/pull/413)
priced flat B plus child indexes at 207 and 275 bytes for its small
program and desktop. Its plain flat model retains 10,454,096 payload
bytes for a surviving 103,524-byte desktop relay. Those are model
figures on different workloads.

Here the guest traced the four selected B values and their actual
direct indexes. The [host check](../../tools/lifetime-study/projection.py)
rehashes the images, reads P from their trailers and renumbers indexes
into the foundation's root-first, sorted-by-B order. The unmodified
`IDX1` decoder from [#413](../../tools/prepared-study/compare.py) read **142 bytes** including seven
bytes for four counts and three edges. The decoded parent and sibling
accounted for exactly the 133,504 bytes released on parent exit.
The survivor retained 69,506 bytes plus its worker's 60,148 bytes,
129,654 of the original 263,158. During the run the parent also
successfully resolved the worker through the survivor, two hops away.

Use those same direct indexes for tracing saved content, projecting the
receiver's reachable P-to-B map and taking or releasing live holds.
The indexes describe relationships. They cannot carry authentication,
authority or payment. The in-memory binding here expands each child to
an object number in a fixed list. It does not require an additional
transitive list. The host decoder caps the selection at 16, the live
trial at 60. Neither cap establishes a production limit. The projection
covers no native leaf, alternate runtime or asset encoding.

## Deletion order

1. **Prepare once at the trusted boundary.** Keep H, checked declaration,
   recipe, target and authorized evidence with the choice. Validate
   unique P-to-B bindings, runtime and content digests, typed direct
   edges and asset manifests. Reject conflicting choices within one
   graph. Before narrowing the global one-binding rule, run different
   approved B values for one P concurrently and audit every P-only
   lookup. Check malformed trailers, runtime and grant substitution.
2. **Admit from an owned reference.** Move ordinary managed starts and
   their descendants together. Charge the requesting owner, preserve
   independent-start refusal and moved spawn arguments, and keep only a
   child's reachable choice. Replace [init's copy and publish](https://github.com/playbit/garden/blob/ce071c76d3a52dbc58bd08d3b4116a22a42dc692/apps/init.c#L7031)
   and the [second lookup](../../bedrock/cell.c#L2053) with one checked
   handoff. Move dynamic requests outside the selection to an explicitly
   supplied Channel. Remove [the privileged request and queue reservation](../../bedrock/main.c#L2212)
   when the last such caller moves. No silent lookup in another selection.
3. **Mark exact roots.** Trace saved choices and any live or pending
   references whose payloads can be paged out. Verify collection between
   preparation and admission, private asset charges and filesystem
   recovery. Then remove [the publication mirror](../../apps/init_build.h#L84)
   and its marking rule. Drop pool inspection once independent starts
   and every other pool user have explicit ownership. Bound a reuse cache
   by charge and evict only its own holds.
4. **Move both boot paths and bare tests.** Give the root the staged
   choice through [C init](https://github.com/playbit/garden/blob/ce071c76d3a52dbc58bd08d3b4116a22a42dc692/apps/init.c#L7646) and
   [G bootstrap](../../src/sys/bootstrap.g#L76). Prove a late child and
   offline return with no compiler, Source or serving first cell. Keep
   existing v2/v3 installations and rollback readable. Replace bare
   program enrollment and its per-index asset setup.
5. **Delete the last machinery together.** Remove the program array,
   global lookup, program asset masks, per-index retry and recovery,
   `PROGRAM_PUBLISH`, `PROGRAM_RESOLVE`, `PROGRAM_ASSETS`, boot request
   words, their compiler/runtime wrappers and obsolete tests. Keep
   ordinary image validation and the public blob catalogue. Repeat the
   lifetime trials and [offline control](g4-install.md) before shipping.

## Scope and machine

Apple M5 Max, Darwin 27.2, 16 KiB host pages, Linux 7.3.3, 4 KiB guest
pages, Virtualization.framework, EL0 without nesting. The runner uses
headless VMs and fresh sparse 2 GiB stores. Timings include competing
work. The prototype reuses syscall fields and a private rights bit in
a disposable build. Production must review those boundaries separately.
This tests neither a durable encoding nor cross-machine transfer. It
does not remove the legacy path for boot or unselected callers. Earlier
[offline measurements](g4-install.md) already showed that a catalogue and
an independent root can share one upload. That root and its child cost
196,608 bytes in rounded Memory, as do the held parent and worker here.
The offline catalogue kept its hold after launch. Here the last owner can
release both images, and a surviving child pins only its own dependencies.
