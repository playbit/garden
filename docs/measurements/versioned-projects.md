# 2026-12-25, versioned project directories, storage and peer reads

**Keep ordinary file publication. Do not adopt this archive or live
transport.** A short body fits in its own immutable edit group. That cut
the space retained for 192 edits by about half. Even then, edits averaging
64 bytes cost 20.23 KiB each in additional Garden space. Reopening
the resulting 204 groups took 410 ms. A peer actually read a value
which disappeared on restart.

For [M12–13](../file_system_plan.md#versioned-directories), use an
explicit project root with a stable File ID and its own authorized
history. A causal past covering the entire mount blocked a Weather
station update behind an unrelated Clock save. A fixed-root experiment
let both arrive independently. It required a trusted common seed.

## What ran

The primary build used Garden da215f051 plus the
[slot-set check](fs-group-context.md) from
[#773](https://github.com/playbit/garden/pull/773), staged tree
6a26556d0. The mount-wide scope control used da215f051 and the
fixed-root control used d24c780bd with the slot check. The
comparison owner used the current v7 writer. Two separate
copies of the G owner used an incompatible test record for eligible
single-row plain births and replacements. No mixed-version deployment.
Keep the [stored data contract](../store.md) and old readers intact.

```mermaid
flowchart LR
  W["Writer replaces Clock 101"] -->|"Observed revision, request ID, −480 LF"| L[Local owner]
  L -->|"One checked record"| A[Archive]
  L --> P[Install projection]
  P --> R[Local scoped reread]
  A -->|"138 B with one parent"| N[Peer]
  N -->|"Check digest, epoch, grant, parents and command"| B[Receiving owner]
  B --> C[Install projection]
  C --> D[Peer lookup and byte read]
  B -->|"Publication ACK"| W
  D -->|"Read ACK"| W
```

The diagram's ACKs return to the sender's measurement cell. A
publication ACK follows successful admission. Read completion may race
that ACK. The second ACK additionally waits for a different cell to
look up the File ID, compare the actual bytes and close its handle.

* Each test record carries 109 fixed bytes, 24 per maximal causal parent,
  the birth basename and the body. The fixed part includes the tag,
  request, filesystem, writer epoch and serial, grant root, file and
  parent IDs, descriptor metadata and lengths. Reconstruct and validate
  the exact causal past and canonical descriptor. No span encoding in
  these guest numbers. Metadata, multiple births, spills and larger
  values still use v7. Signed membership and epoch archives are outside
  the trial.
* Both paths use the owner's command validation, resolver, journal and
  projection. Each retained receipt gains an eight-byte body offset.
  Look up inline descriptors by scanning history backwards. Read from
  the immutable record. Materialize a separate grantable object for a
  whole-body map so the caller cannot map neighboring metadata.
* Main machine was an M4 Pro, 14 cores, 48 GiB, Darwin 27.0.0.
  The second mini was an M4 Pro on Darwin 27.2.0. The additional host
  was an M5 Max on Darwin 27.2.0. All had 16 KiB host pages.
  Virtualization.framework, Linux 7.3.3, 4 KiB pages, four vCPUs,
  2 GiB per VM, EL0, no nesting. Fresh 256 MiB stores, checked with
  storeverify. Shared machines, no cache flush between boots. Local
  auxiliary tests reused a previously built runner and guest image.
  The primary build supplied both live test owners, clients and
  instrumented transports. Each guest image supplied Init and, for
  reconnect, its regular paired transport. The minis used identical
  images. The Max receiver used the same kernel and a different
  initramfs.

## What takes space

The small seed has 12 files and 3,888 payload bytes. It includes the
Weather station directory, display.g with an explicit icon Blob ID,
the SVG, lib.g, bindings, a caller, three G values, Clock and a private
sibling. File 101 holds an ASCII minute offset with LF for this test.
Save 0 as −480, replace 32, 64 and 96 bytes, edit FOO from 123 to
124, then change the SVG width. Six conditional SYNC closes, 3,718
new bytes. A second session checks pinned old and new bytes, heads
and reverse lookup. A stale writer must lose. The icon literal stays
exact. This exercises the settings document path independently of Home.

The larger input uses the first 64 sorted eligible std G files up to
8,192 bytes and the Garden SVG, 224,618 payload bytes. It tests
storage of real text and art, not building a complete dependency graph.

| Input and inline limit | Inline / groups | Group bytes | Garden pages | Host allocated bytes | Owner mount ms |
|---|---:|---:|---:|---:|---:|
| Small, v7 | 0 / 18 | 8,886 | 181 | 2,809,856 | 9.02 |
| Small, 96 B | 14 / 18 | 4,624 | 125 | 2,527,232 | 7.06 |
| Small, 4 KiB | 18 / 18 | 10,078 | 105 | 2,469,888 | 6.45 |
| Tree, v7 | 0 / 65 | 70,786 | 688 | 4,096,000 | 101.25 |
| Tree, 96 B | 0 / 65 | 70,786 | 688 | 4,063,232 | 104.50 |
| Tree, 4 KiB | 33 / 65 | 104,356 | 515 | 3,076,096 | 61.93 |

One pass per configuration, v7 then 96 then 4,096. Garden pages are
65,536 minus free pages after the writes, including metadata and
uncollected records. Multiply by 4,096. Host allocation is st_blocks
times 512 on the sparse image, including old writes. Group bytes sum
record extents and exclude external blobs, so moving an SVG inline
can increase that column. Mount times bracket mount inside the owner
on another fresh boot after a verification boot. They exclude VM
startup and subsequent client reads. Full tree write work took 1.40,
1.14 and 1.42 seconds respectively. The larger limit's space saving
does not establish a write-time win.

The six-edit boots added 48, 36 and 24 Garden pages over the seed.
The store counted 12, 8 and 6 commits and 112, 65 and 50 node plus
data pages respectively. Reader verification after SYNC took
0.396–0.860 ms across the 18 edits, including lookup, EOF, hashing
and head checks. These are reads started after a reply.

### Growing history on three stable IDs

From copies of the small seed, cycle through Files 109–111. Write
32, 64 or 96 copies of the increasing byte number, one file per edit.
Reboot every 64 edits. Only the last close of each batch requests
SYNC. Recover all 192 receipts and read the final three bodies.
Group bytes exclude the 24,576 additional flat blob bytes in v7.
The inline branch stores all 12,288 new value bytes inside its groups.

| Groups on mount | v7 group B | 96 B group B | v7 / inline mount ms | v7 / inline dependency words |
|---:|---:|---:|---:|---:|
| 12 | 5,094 | 2,535 | 5.44 / 5.07 | 11 / 11 |
| 76 | 90,086 | 15,111 | 136.75 / 67.35 | 86 / 86 |
| 140 | 273,382 | 27,719 | 388.53 / 190.34 | 225 / 225 |
| 204 | 554,982 | 40,359 | 795.24 / 409.76 | 428 / 428 |

| Close without SYNC | v7 p50 / p95 / p99 ms | 96 B limit p50 / p95 / p99 ms |
|---|---:|---:|
| 32 B | 6.806 / 13.188 / 17.490 | 1.421 / 2.433 / 2.576 |
| 64 B | 6.485 / 12.467 / 15.222 | 1.425 / 2.215 / 2.418 |
| 96 B | 6.734 / 12.451 / 13.917 | 1.354 / 2.208 / 2.574 |

63 samples per width, nearest rank, guest monotonic time around close.
One pass on a busy machine during another build. Medians per batch
grew from 2.82 to 6.73 to 11.46 ms in v7 and from 0.74 to 1.41 to
2.05 ms with inline records. The three SYNC samples ranged from
13.30 to 28.52 ms and 10.56 to 24.52 ms respectively.

* Incremental group bytes per edit averaged 2,864 versus 197. The
  final verification boot showed 2,167 versus 1,060 occupied pages.
  Deduct each seed's 133 or 89 pages to get 42.38 versus 20.23 KiB
  per edit, about 678× versus 324× average payload. The store's node
  plus data counters across the three batches were 24,829 versus
  6,529 pages. Those counters include index maintenance and boot work.
  They do not measure device writes, filesystem compression or wear.
* Reopening still constructs 204 receipts, groups and facts, 205
  versions, 13 rows, nodes and bindings, 12 current heads and 428
  64-bit membership words. Multiplying occupied counts by compiled
  arm64 widths gives 295,464 versus 297,096 bytes. In order the widths
  are 536 (544 inline), 112, 224, 512, 288, 48, 312, 64 and 8.
  The two backlink tables separately reserve 198,656 bytes each.
  Counts exclude unused capacity, other pointed-to data, staging and
  scratch. They are neither RSS nor a peak memory measurement.
  There is no new persistent index. The 1,024-group ceiling remains.

### Retire physical copies without pruning history

On two clones of the 204-group disk, the owner packed the 192 new
records in batches of 16. Each immutable pack uses an eight-byte tag,
16 two-byte lengths and the original bytes. Publish it synchronously
under a separate key derived from the batch number. Compare each range
byte for byte before retiring the original record. On boot prefer a
complete pack, even if the corresponding original records still exist.

The twelve packs occupied 38,304 logical bytes, 480 more than their
contents. Occupied Garden pages fell from 1,060 to 545 and objects
from 224 to 46. The sparse host image retained its old allocation.
Even this left 456 pages above the seed. The uninterrupted cleanup
boot took 6.26 s end to end with 244 flushes. This is expensive
maintenance. A second run killed the VM after 37 drops. The recovered
disk verified and the owner retired the remaining 155. Both runs
reread all 192 historical bodies and receipts and checked the latest
revisions. Four subsequent fresh-VM mounts took 93–127 ms.

This was offline collection at fixed positions on a closed disk with
one writer, no leases and no further incoming groups. The experiment
does not offer packed records to peers. Online publication would have
to keep existing pins and group digests valid across a pack switch.
Do not infer a safe logical pruning point. Deletion witnesses, competing
heads, unresolved bases, branch and installed pins, grants and retry
windows can outlive a selected body. A checkpoint must give late peers
a way to repair or explicitly rejoin. Without one, the next 820 edits
would still exhaust the fixture's group slots.

A separate MAP check held an independent payload grant. Dropping the
materialized copy returned Busy. After release three redundant copies
could be retired. The original five group records sufficed to recreate
them after restart. This checks an explicit retirement under controlled
ownership. It provides no policy for evicting other clients' data.

## Grants determine whether the history is usable

Two local VMs, ordinary paired inventory and transfer, 4 KiB trial limit,
one shared 12-group seed. Clock and Weather have separate grants at IDs
101 and 100. The interval 1000–1099 controls new births, not these
replacements. On the mount-wide path, Weather edit 14 depended on Clock
13. Weather alone stopped at 14 and a cold reader found zero edits.
The 872 / 274 bytes sent / returned did not include Clock's body or
inventory key. They did include the parent stamp. A separately authorized
Clock pass (497 / 313) made a byte-identical Weather retry succeed
(5,106 / 483). An unchanged pass used 252 / 272.

```mermaid
flowchart LR
  S["Trusted seed through 12"] --> C["Clock 13"]
  S --> W["Weather 14"]
  W --> E["Weather 15–18"]
  C -. "Mount-wide dependency blocks 14" .-> W
```

In the second design the author explicitly selects the seed plus the
chosen project's prior events before constructing the operation.
The receiver independently validates layout, coverage and every named
parent. It never removes a dependency during transfer. The first
Weather edit now names seed 12. Weather alone sent 5,119 / 481 bytes
and replayed five edits. Clock stayed at its seed value. Retrying sent
no records. Clock first and Weather first yielded the same six keys
and verified bodies after restart. A Weather record naming Clock was
refused even with Clock present. The trial refused new births, broad
writes, deletion, rename and moves across roots. It still leaked an
author epoch and serial gap.

Both recipients already had **all seed bytes**, including the private
sibling. This proves independent updates on a shared base. A production
design needs an authorized per-root bootstrap and separate writer
sequences. Ordinary moves inside a project must keep their stable IDs.
A grant cannot prevent an authorized client from copying bytes it
can already read. A cross-project transfer requires explicit authority at both ends and
an atomic visibility rule. Do not silently weaken the grant, copy and
delete, or declare a missing predecessor observed.

### Empty Weather replica

For [the empty-recipient question](https://github.com/playbit/garden/pull/780),
give Weather a filesystem identity of its own. In a local two-VM
control at bea39dbe8, both blank disks started with the same
random test identity provisioned out of band in their owners.
The operator separately authorized three author epochs. The
isolated mount accepts only the expected project shape. The
one-birth root grant is **on this dedicated filesystem only**.

| Paired pass | Scope | Record count | Forward / return B |
|---|---|---:|---:|
| Birth of Weather, ID 100 | Root | 1 | 494 / 312 |
| Births 103–111 | 100 | 9 | 6,221 / 645 |
| Five edits | 100 | 5 | 5,100 / 481 |
| Retry | 100 | 0 | 252 / 271 |

The cold reader checked the original project and then all five
edits. All 15 wire digests matched records on the receiving disk.
A wrong birth interval and sending edits to an empty replica
without their parents were refused. Clock and the private sibling
were never on this mount. This demonstrates a possible isolation
boundary, **not** selective bootstrap from a mixed mount. The
control uses sequential histories, fixture layout checks and
prearranged trust. It cannot establish general invitation security,
checkpoint repair or concurrent onboarding.

## What a connected peer can read

Two fresh VMs per pair. Take clones of the 96-byte seed. Pair one
test writer epoch and grant 101 through Init. The isolated sender
uses that reserved epoch on its first mount. After the normal
transport handshake, echo a byte 40 times and push 64 changes one
at a time without a new inventory. Alternate 4 or 5 bytes of Clock
text with synthetic 32, 64 and 96 byte bodies at the same File ID.
Only the short bodies are settings examples. The stock transport
does not stream these pushes.

Start the sender's guest monotonic clock before releasing the client
for lookup, conditional replace, write and close. A second local
session rereads the value before dispatch. Send the 40-byte key,
size and exact group over the peer port. Use the normal owner
Begin, Append and Finish operations. Mark the change immediately
after projection and row installation in publication.apply. Signal
outside that call when the handler returns. An earlier attempt to
suspend inside apply exhausted the owner's coroutine data stacks.
A one-slot test channel wakes a scoped reader for both local and
received updates. It assumes one outstanding write. It does not
implement a general revision wait or test cancellation.

The sender times both replies. No synchronized host clocks, no
one-way subtraction. Each read ACK is an upper bound on when the
remote read completed. An ACK can be delayed or coalesced with
another. The receiver's own lookup through byte comparison is a
separate duration. Queued uses an ordinary close and recordpublish
at both ends. SYNC waits for recordfinish at both ends.

| Path and mode | Echo RTT | Writer close | Publication ACK | Read ACK |
|---|---:|---:|---:|---:|
| One mini, queued | 0.189 / 0.355 / 0.417 | 0.759 / 1.142 / 1.356 | 2.920 / 5.413 / 34.949 | 3.493 / 8.374 / 47.323 |
| One mini, SYNC | 0.155 / 0.394 / 0.656 | 17.119 / 20.260 / 22.984 | 38.535 / 42.836 / 48.656 | 39.771 / 44.933 / 50.875 |
| Two minis, queued | 7.290 / 709.392 / 1,109.145 | 1.746 / 2.388 / 3.121 | 14.547 / 19.608 / 1,246.662 | 17.247 / 23.673 / 1,246.666 |
| Mini to Max, queued | 52.598 / 1,580.938 / 2,092.328 | 2.379 / 4.881 / 5.290 | 44.850 / 1,515.640 / 1,543.657 | 44.863 / 1,515.647 / 1,543.660 |
| Mini to Max, SYNC | 77.563 / 103.254 / 108.843 | 14.401 / 17.247 / 21.026 | 80.218 / 107.435 / 824.557 | 80.897 / 107.442 / 824.560 |

Times in ms, p50 / p95 / p99 nearest rank. At these sample counts
p99 is the maximum. One mini used two VMs and a socket pair. Two
minis used TCP over a private VPN. Mini to Max used SSH. Each has a
host relay at each VM port. Echo measures that whole path before
edits. The long tails and variable load preclude attributing a
difference between machines to the archive. One-minute loads around
launch were 16 on the single mini, 11 and 12 on the two minis at
their respective capacity checks, and 9 / 21 then 14 / 15 on the
SSH pair. The direct SYNC and reconnect follow-ups were skipped
when the minis lacked simultaneous capacity. CPU counts were 14 on each mini and 18 on the Max.

With one parent the three synthetic records were 165, 197 and 229
bytes. The queued mini pair sent 14,717 bytes and returned 331
including handshake, echoes, escaping and both ACKs. Its median
receiver read took 1.950 ms. The corresponding one-mini read took
0.528 ms. Even before sending, the latter trial took at least
1.037 ms. Its median read ACK rose from 3.046 ms for the first 16
edits to 4.569 ms for the last 16.

To remove the local reread from the critical path, release the
sender bridge from the owner's installation signal. Keep the remote
read check. On the first run, echo was 0.349 ms and the read ACK
took 5.643 / 7.851 / 9.145 ms. Repeat in A, B, B, A order on the
same mini at lower load (11.77 at launch, nice +15), 64 edits each.

| Wait for local reread | Echo p50 ms | Before dispatch p50 ms | Read ACK p50 / p95 / p99 ms |
|---|---:|---:|---:|
| Yes | 0.087 | 1.297 | 2.803 / 6.832 / 9.321 |
| No | 0.090 | 1.119 | 2.610 / 3.963 / 7.978 |
| No | 0.096 | 1.162 | 2.602 / 3.774 / 7.883 |
| Yes | 0.090 | 1.278 | 2.689 / 3.921 / 4.095 |

**Sub-millisecond median connected visibility was out of reach for
this implementation.** In both B runs the median already exceeded
1 ms before any bytes left. This rules it out for this measured
submission path without guessing one-way network delay. The interval
includes the test gate, a fresh lookup and a conditional writer.
There is no lower bound here for other APIs or implementations.

### Checking the proposed revision wait

In a separate queued run on one mini, use the filesystem changes
from [#778 at 99aebee1f](https://github.com/playbit/garden/pull/778/commits/99aebee1f6fcc74131ade84efb5244e22cb859cd).
Replace the one-slot notification with `std.fs.wait`. Keep the
harness gates that pace writes and confirm reads. A second scoped
session on the writer waits after each local close. The receiving
cell waits for the merged change. Each waits against the last
revision actually read, looks up the same File ID and checks the
bytes. Both still read 0 LF from the initial pinned handle at the
end. All 64 edits passed. The echo, publication ACK and read ACK
took 0.090 / 0.169 / 0.258, 2.232 / 3.142 / 3.227 and
2.729 / 3.848 / 7.399 ms respectively. Receiver reads alone took
0.470 / 0.909 / 4.222 ms. Different load and echo distributions
preclude attributing the timing difference to the wait.

### Recovery after an acknowledgement

On the same mini, kill the receiver VM process immediately after
forwarding the first read ACK. Verify on the sender that the ACK
actually arrived. In one queued run, the peer had read −480 LF
but reopened at seed revision 2, length 2 and first byte `0`.
One synchronous run reopened at revision 13, length 5 and first byte `-`. The reboot
probe checked only those three fields. Both disks verified.

A separate local five-cut test compared complete bodies, receipts,
indexes and historical reads. Killing before recordfinish left the
old value. Killing after its success, even before projection or
reply, preserved the new value. After a second session read the
update, SYNC survived and an ordinary close was lost. A 50 ms
delay after an ordinary read preserved the update in another run.
One sample per cut, no physical power interruption. Neither
acknowledged visibility nor a timer is a durable receipt.

For reconnect, restart the SSH sender with its existing history
and a fresh seed-only receiver, use the ordinary inventory, KVTS
and group transfer with the experimental owner, and restart the
reader. The 64 missing records cost 17,792 bytes forward and
2,922 back. Both live SSH receivers and the repaired receiver
reopened at serial 76, length 96 and first byte 95. The live readers
compared every byte of every edit. This run repairs a full gap
after orderly shutdown. Stock [paired tests](../../tests/fs-peer.py)
separately covered interruption through the first group’s pre-ACK boundary.

## G and application-directed resolution

Three scoped writers each changed Weather's display.g on a clone
of the seed. The harness moved the three 325-byte records between
boots using the peer owner's description, read and admission calls.
It read the actual alternatives with head and payload grants, plus
the known seed via its receipt. A temporary host Source graph loaded
that base, lib.g, the caller and the two assignments. It checked
source and exported text without building or loading the icon.

* FOO 124 and UNUSED 8 merged. Source exported 195 canonical bytes
  from 192-byte inputs. Comments, order and the literal Blob ID
  survived. Formatting changed. A conditional SYNC save of File 103
  against the composite revision left one head after reboot and
  both parents in history.
* FOO 124 versus 125 produced one `both display.FOO` conflict.
  Both bodies survived restart. No resolution was written.
* After a third assignment arrived, publishing against the previously
  reviewed pair failed. The immediate check found all three
  alternatives. The test harness held root authority to issue historical payload grants.
  A general reader still needs scoped base discovery.

Separately, opposite delivery orders of two Clock assignments gave
the same composite token. Repeated identical delivery was harmless.
A divergent duplicate, unknown parent, redundant ancestor, wrong
author, wrong grant and sibling edit were refused. A pinned reader
kept the original alternatives across a resolution.

## Ranges or definition spans

A separate in-memory check used the earlier
[experiment D](https://github.com/playbit/garden/pull/765) model's
143-byte single-operation envelope. One exact directory parent pins
the base. Replacing a span adds a four-byte ordinal and its new bytes.
A general patch adds a four-byte count, then three four-byte numbers
per range for offset, old length and replacement length, then bytes.

Start with 4,096 lines. Line i spells `const D00000 int = 10000 -- `
with the ID and number increased by i. Pad with x to one byte short
of the width, then LF. At step j from 0 through 63 change the number
to 30000 + j, either always on line zero or on line 97j modulo 4096.
Use the exact changed interval after stripping common prefix and
suffix. Check that replay reconstructs the entire file at each step.

| Width | Whole B | Span B | Range B, whole definition | Range B, mean hot / sparse |
|---|---:|---:|---:|---:|
| 32 | 131,215 | 179 | 191 | 160.09 / 163.72 |
| 64 | 262,287 | 211 | 223 | 160.09 / 163.72 |
| 96 | 393,359 | 243 | 255 | 160.09 / 163.72 |

For comparison, one independent 64-byte file edit took 207 bytes
in the same model. Clock took 148 whole versus 162 patched, the
SVG width change 3,472 versus 161 and a small prose edit 175 versus
165. A two-file control rejected stale or unauthorized groups,
overlaps, ordering and extent errors, trailing data and every
truncated second patch, leaving the original map unchanged. These
are serialized sizes and checks on a host model. They omit guest
costs of base access, validation, materialization and fragmentation.

## Production recommendation

1. Keep a namespace as one exact editable file. Prefer a whole
   replacement for tiny documents and general base-relative ranges
   where they save space. Rebuild definition spans for navigation and
   semantic editing. Preserve incomplete syntax, order, comments
   and separators. Neither an offset nor an ordinal survives arbitrary
   reorders. Concurrent versions still need structural review. The
   guest owner in this study accepts complete body replacements only.
2. Use immutable groups with exact ancestry and a project frontier per
   branch. Pin the common base and immutable bindings. A fork needs a
   new writer epoch. A physical duplicate needs new IDs. Trial the
   packing and checkpoint policy with bounds on transient space,
   background work and late-peer repair before choosing a threshold.
   Keep large assets independently transferable. A descriptor with
   missing bytes must remain unavailable.
3. Publish the move, caller, dependency bindings and asset changes
   as one checked group. Earlier model work exercised all 322 byte
   prefixes of a 321-byte edit. This guest trial keeps existing
   multi-entry operations on v7. It **does not** provide an arbitrary
   multi-file transaction, project fork API or online checkpoint.
   Six successive closes can expose six revisions. The previous
   model's three-way rename, delete and resolution permutations
   remain model evidence.
4. Keep visibility separate from durability and repair. A connected
   notification may trigger transfer after publication. A gap,
   restart or lost notification must still be repaired by inventory.
   Do not equate the one-slot test signal with the proposed scoped wait.
   Require a bounded replay cost, scoped waiting under concurrent edits,
   mixed-version interoperability and a reviewed data contract before
   adoption.

### Deletion budget

The [merged change](https://github.com/playbit/garden/pull/773)
removed repeated expansion, sorting and linear membership scans
from divergent v7 context validation. The resolver still uses
expansion elsewhere. No current archive reader can be removed.

For eligible future writes the packed design could eliminate a
separate flat blob record, its key and commit, redundant descriptor
fields and the transitive stamp list on the wire. Whole-body grants
still need isolation. For new editable projects only, a directory
frontier could replace per-replica mutable project refs, the extra
ref advance in `graph_commit_if_root`, discovery of those editable
refs in `graph_meet`, and full namespace lists and Source commits
written solely for draft history. These functions still serve
existing graphs. Removing a caller for that role would not justify
deleting the functions.

Keep immutable published Source objects, binding and identity checks,
structural merge, conflict review, compiler and installed pins.
Keep filesystem grants, resolver, tombstones, alternative heads,
receipts, reverse indexes, pinning, durable publication, large blobs,
pull repair and v1–7 replay. None has a demonstrated replacement.
