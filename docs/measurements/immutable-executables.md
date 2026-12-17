# 2026-12-17, G4, retained executables in local blob records

**Share the private record implementation. Keep the two owners and their
existing durable layouts.** A filesystem service cannot be a prerequisite
for loading its own binary. Init can read a retained record directly
through the cell runtime before starting any service. Deduplication
across owners would additionally require one authority to decide when
both have released a body. This trial gives no reason to add that
coordination to boot.

This is the [filesystem storage experiment](../file_system_plan.md#immutable-executable-storage)
from [#411](https://github.com/playbit/garden/pull/411), for project
milestones 12 and 13. It changes neither the installed system nor the
representation or lifetime of a prepared program. [Replay the study](../../tools/immutable-study/README.md).

## One cold start

```mermaid
flowchart LR
  I["Trusted init fixes filesystem role, size and B"] -->|check named pin| V
  S["Init's private store"] -->|v3 child or local record| V["Verify the body against B"]
  V -->|frozen Memory| A["Init checks assets and supplies mount"]
  A -->|CELL_SPAWN| D["Bedrock checks ABI and maps RX"]
  D --> F["sys.fs.main"]
  F -->|session and synchronous close| C["tests.fs_map"]
```

A seed VM stores the ordinary G filesystem. A fresh VM starts just init.
Its image contains a test client and a placeholder. The driver excludes
the filesystem bytes and supplies no network, share or compiler. Init
replaces the placeholder with its verified object before ordinary role
wiring. The client must write and synchronously close a 36,174,296-byte
file. The mount archive belongs to the filesystem and opens separately
from init's store. This demonstrates a service-free dependency path
from a trusted first cell. Bedrock and init still need their bootstrap
source, such as today's boot slots.

The test fixes one trusted role in the harness so it needs no new disk
format. In Garden the boot selection, authorized START or authenticated
build selects B. An operator can already start a pushed B directly. A
public Blob ID, possession of readable bytes, a pin, and evidence of
remote retention confer no such authority. The ordinary G first cell
also has a [cache reader](../../cell/binary_cache.c). Any change to what
an entry points at must work there and during staging, confirmation,
fallback and return.

## Method

The [usual M5 Max Garden VM](README.md#the-usual-machine), Mac17,7,
macOS 27.2, 16 KiB host pages, Linux 7.3.3 with 4 KiB pages, 2 GiB,
four vCPUs, EL0, nesting off. Disposable 256 MiB disks. One instrumented
build with three paths. Six rounds using every ordering once. Each
sample starts a fresh VM on a fresh copy of its seeded disk. Cold here
means empty guest caches. The Mac can cache disk data. No Pi run.

The filesystem is 975,596 bytes, flags 1 (no asset slots), using the
same embedded runtime as init. For this build B is
`6f9830c87ecf0b0f91fbdb43b07317be732ea495a437cde876e47d51c678f3dd`.
The zero-time Blob ID is
`9c602634418a6bfa33c2a6fc1ffcf5d750cab6899efdc2765f99d60b28831056`.

Time from pin lookup through the first verified frozen object, then
separately around init's start_binary for the service. The second timer
includes admission, spawn and initial wiring. It excludes archive
preparation, client work and time to first reply. Device counters count
ostore read requests and requested bytes, including metadata. Hash
and copy counters cover logical bytes at the executable fill only.
They exclude the store's block integrity checks, kernel I/O, page
initialization and the per-cell tail copy. No performance budget changes.

## Measurements

Medians with min–max in milliseconds. All 18 timed boots completed.
Earlier pilots and an incomplete matrix stopped by a log parser
matching Linux's “default” as a fault are excluded. We repeated the
whole matrix after moving the end timestamp before the first logging
call. Only this last run is tabulated.

| Path | Fill | Spawn | Bytes hashed | Bytes copied | Store reads through spawn |
|---|---:|---:|---:|---:|---:|
| Current v3 | 2.152 (2.118–2.183) | 0.268 (0.224–0.331) | 975,596 | 1,951,192 | 18 / 2,084,864 B |
| v3 mapped writer | 2.100 (2.048–2.192) | 0.299 (0.269–0.443) | 975,596 | 975,596 | 18 / 2,084,864 B |
| Private record | 2.309 (2.207–2.707) | 0.319 (0.271–0.372) | 975,660 | 975,660 | 26 / 2,150,400 B |

All three reached selection at 11 reads and 65,536 bytes. Through
fill the two v3 paths reached 17 reads and 2,080,768 bytes, the record
25 and 2,146,304. The record path takes separate index snapshots for
journal recovery and lookup. It added eight requests and 64 KiB here.
The current [64 KiB bounce buffer](../../cell/window.c#L12-L26) and
[Bedrock copy](../../bedrock/cell.c#L1045-L1065) move the body twice.
The control writes once into mapped Memory with the existing reader.
The record adds a 64-byte descriptor read and hash. The saved copy
is available independently of storage. Record fills took longer than both v3 paths in these six rounds.
Spawn times overlap. A mapped writer also needs a free window. Keep the bounded copy path for now.

**Storage.** At shutdown, the formatted control used 110,592 bytes.
Both single installs used 1,138,688 bytes, an increment of 1,028,096
or 52,500 bytes above the body including index, pin and store overhead.
Both bodies fit 239 data pages. A 64-byte prefix can cost another
page at an exact page boundary. The v3 key and value total 65 bytes,
the record pair 57, excluding KV overhead. The prototype gets size and
B from the fixture. It would need a way to resolve arbitrary B values
to descriptors, or keep a B-keyed adapter. Adding a second placement
of the same bytes next to v3 raised allocation to 2,162,688 bytes.
The v3 path still served the client from that disk.

**Sharing and collection.** Two independently opened read capabilities
in init mapped one stored body. Two real cells waited for distinct Mount
messages with two external holds on one frozen Memory. Both starts
shared 974,848 bytes (238 RX pages) and copied 748 tail bytes apiece.
A second lookup added zero fill bytes or hashes. A reader maps the
stored body, distinct from the frozen execution copy.

After unpin, the first sweep retained both users. Closing one reader
and stopping one cell still kept the body. Closing the last reader
before stopping the last cell allowed one retirement after exit.
In the opposite order v3 unlinked while the last mapping stayed
readable. The record's UNHELD retirement returned BUSY, the mapping
still hashed to B and a retry after close retired it. Each run reopened
absent. From 1,138,688 bytes at seed shutdown to 135,168 after the
overlap boots for v3 and 135,168–139,264 for the record, the net
release was 1,003,520 and 999,424–1,003,520 bytes respectively. This
includes unrelated cell and index metadata. The record leaves a stale
locator whose Space no longer opens. A general collector must bound
or compact those rows and retry busy candidates.

**Ten interruptions.** One VM kill per boundary per layout. Half a
stage reopened absent. A synced payload without the named selection
opened for reading, failed selection and was swept on retry. After
the synced pin the filesystem served the client. Killing after a
live sweep with two readers and cells left an unpinned body for the
next collector. Killing after synced retirement reopened absent.
These are publication boundaries, not torn writes within the store.
A record with one substituted payload byte under the expected
descriptor failed before the object entered the pool. Passing the
Blob ID as the executable choice was refused.

The prototype uses the real private stage, record index, grants and
retirement, plus init's pin and running-root checks. It does not scan a
general record inventory or exercise the filesystem's public eviction
policy, large extents, selected runtimes, asset-bearing executables,
full disks, or a mixed-version upgrade. The current build paths and
their limits below still apply.

## What can be common

* **Bytes.** B is SHA-256 of the entire executable, including its
  runtime digest, ordered asset manifest and optional trailer. For the
  trial the record key is SHA-256 of `GRDNBLB1 || LE64(size) || zero[16] || B`.
  Other timestamps yield other IDs for the same B. The [public cache](../store.md#private-records-and-local-blobs)
  has a further domain-separated placement key and distinct eviction
  evidence. The test writes neither a public mark nor an origin. Keep
  local builds in init's non-replicated store, outside public lookup,
  enumeration, transfer and eviction. An export requires separate
  permission. Sharing code across owners gives no cross-owner existence
  oracle or disk deduplication.
* **Admission.** Preserve [Source's authenticated binding](../source-build.md)
  of P and T to B, size, Bedrock and typed edges. Check the tag before
  trusting edges or identity, rehash the selected bytes on fill, check
  the trailer and freeze before use. Keep role-specific grants, argument,
  ISA, RAM, ABI and page permissions where they are. The fixture does
  not establish compiler provenance. A blob descriptor alone cannot
  replace those checks.
* **Dependencies.** Keep authenticated code edges at the parent's T,
  direct content edges by B and the header edge to runtime R. A cold
  mark reads the executable header at body offset zero (record offset
  64), never the descriptor as an executable. A selected external R
  needs its own retained verified artifact and ABI checks. The boot
  fixture uses the embedded runtime. Bind ordered asset IDs separately
  from the executable. Bootstrap needs the verified image or retained
  boot catalog for required complete bodies. An installed range can
  give the documented empty slice without a pager. Never wait for the
  filesystem to supply its own required assets. Keep normal frozen
  tables, Space grants and provider receipts for later launches.
* **Liveness.** Init still traces pins, slots including previous good,
  in-flight work, running and waiting cells, published programs and
  dependencies. File revisions, local-only data, program holds, active
  readers, mappings and verified remote coverage remain filesystem
  policy. A common retirement operation can enforce the final capability
  check. A frozen executable is a separate object, so a Space hold count
  alone loses running roots. Keep the graph walk and refuse incomplete
  marks. No distributed reference count is needed.

## Deletion budget and compatibility

On the pinned source, count function definitions through their closing
brace, including internal comments and blank lines.

| Candidate | Lines | What remains |
|---|---:|---|
| [draft_drop, draft_begin, draft_write](../../apps/init.c#L4535-L4588) | 6 + 21 + 16 | Ordered transfer bounds and hashing of the private copy |
| [cell_binary_read](../../cell/binary_cache.c#L8-L45) | 38 | Exact B verification, checked snapshot errors and destination choice |
| [draft_commit](../../apps/init.c#L4594-L4615) | 22 | Atomic publication with init's index |
| [sweep_delete_full and sweep_delete](../../apps/init.c#L4000-L4073) | 26 + 31 | Batched index edits, rollback and full-disk progress |

The first two rows bound four functions, 81 gross lines, that could
be replaced by a caller-owned flat stage and checked block reader
extracted from the record implementation. Wrappers and verification
reduce the net saving. The last 79 lines are **not** savings. The record
API has one active stage and one cached reader. Init can have a partial
PUSH and a build in flight, and needs its own transaction boundaries.
The record API's flat limit is 512 MiB and the G blob writer switches
to extents above 16 MiB. Init accepts up to 1,071,120,384 bytes. Keep
these bounds, distinct concurrent stages, cache accounting, duplicate
repair and pressure behavior. The study removes zero production lines.

Keep reading and writing the [version 3 entry](../store.md#the-binary-cache)
and byte-zero children on v7 installations. Factor implementation below
the adapters if maintenance warrants it. A record body begins 64 bytes
later and cannot simply be mapped as a page-aligned executable. A
record-only install would disappear to an older init. Never alias a v3
child into a second independently collected index. Any eventual layout
change needs a new stored-data version, old readers during rollback,
verified copy before switching roots, space for both copies, interrupted
upgrade/reopen tests and retirement only after the last old boot choice
is gone. No conversion is proposed.
