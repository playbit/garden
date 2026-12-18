# 2026-12-17, what must persist for a prepared G program?

**Try a single resolved table with the entry first.** Keep compiler edges
as small local indexes if a surviving child must be able to let go of
siblings after a cold reopen. In the eager boot path, reconstruct the
code column from the verified images. Keep a P to B map in memory.
A lazy loader that must resolve P before reading an image has a reason
to persist the column. Leave that decision open.

[Reproduction, mechanism and limits](../../tools/prepared-study/README.md)
for the first of [#408](https://github.com/playbit/garden/pull/408)'s
three questions, extended for [#411](https://github.com/playbit/garden/pull/411).
Apple M5 Max, Darwin 27.2.0, 16 KiB pages, no nesting, Linux 7.3.3.
Two measurements answer different questions. The guest
uses the [foundation prototype](foundation-root.md) to exercise real
preparation, collection, cold boot and return. The Mac compares disposable
metadata objects for those exact selections. No production disk format,
launcher or authority changed.

## How much information is new?

P identifies code and B is the SHA-256 of the executable. A checked
executable already identifies P and the boot type in its trailer, runtime
R in the header, and the asset IDs in its manifest. Keep the exact choice
of B. In particular, knowing P, or P and a toolchain, does not tell a
retained caller which historical B it chose.

* Keep the exact source H, checked declaration, target, recipe, authorized
  evidence and chosen result together at the approval boundary. Keep the
  foundation, installation grants, generation and attempts in the owner.
  Sharing the bytes gives a second installation no approval.
* The reusable selection needs an entry, the chosen executables and the
  required direct content. In these runs the native leaf is Source
  (939,576 bytes). Its independent recipient checks remain mandatory.
  The shared runtime was installed. A different runtime would require
  retaining and fetching its bytes once by the header edge.
* One catalog digest is needed with the current packed asset path.
  The per-image asset IDs already identify users. An installation serving
  assets directly by verified ID can omit that digest in the host model.
  The VM still uses the packed catalog. No separate asset list, R vector, T per
  program, Bedrock field, duplicated native P=B, source walk or editable
  cache key belongs in the compact selection.
* Images alone do not supply the compiler's typed start edges. Retain
  enough of those edges to release unrelated programs, or accept holding
  the entire table. A flat selection can do this without separately
  storing or looking up a child result.

## Metadata bytes and object counts

Each cell gives the small case followed by the desktop. First preparation
writes the complete metadata once. Cold reconstruction reads that amount
once plus common payloads. Switch is the additional immutable metadata
after one worker edit. A tracing collection of both choices can visit the
union once. After releasing one choice, only the other needs to remain.

| Representation | Objects per choice | Write or read one | Write on switch | Shared between versions | Both retained |
|---|---:|---:|---:|---:|---:|
| Versioned rows | 5 / 7 | 990 / 1,466 | 817 / 774 | 173 / 692 | 1,807 / 2,240 |
| Flat P and B | 1 / 1 | 327 / 455 | 327 / 455 | 0 / 0 | 654 / 910 |
| Linked results | 4 / 6 | 316 / 458 | 277 / 302 | 39 / 156 | 593 / 760 |
| Flat B, eager | 1 / 1 | 199 / 263 | 199 / 263 | 0 / 0 | 398 / 526 |
| Flat B with indexes | 1 / 1 | 207 / 275 | 207 / 275 | 0 / 0 | 414 / 550 |

Omitting P saves 32 bytes per code identity. Indexes then cost 8 or 12 bytes for the compiler's four or six typed edges
and the counts. The entry occupies position zero. Each result uses a
small counted prefix with a domain. This prices logical bytes. A file,
database key, allocator page or object directory can dominate these sizes.
All the individual results fit within a 4 KiB page if packed. Retaining
the very same result under another foundation adds one 32-byte reference
where a new reference is needed and zero new result or payload bytes.
The actual prototype still uses its fixed directory and separate manifests.
Returning to an already retained result likewise adds zero immutable bytes.

## Where the direct edges could live

Replaying the same accepted rows with [compare.py](../../tools/prepared-study/compare.py)
prints two `direct bytes` lines per workload. These are incremental
logical bytes over the eager table. Use one count byte per G executable
in both models. For an embedded requirement count the [compiler's
33-byte kind and hash](../../cell/build_cache.h) per distinct direct edge.
For the indexed table count a byte per target, whose row already
distinguishes code from native content. An empty list needs a count too.

| Placement | First choice | Additional on switch | Both choices |
|---|---:|---:|---:|
| Inside each image, small | 136 | 135 | 271 |
| In the selection, small | 8 | 8 | 16 |
| Inside each image, desktop | 204 | 200 | 404 |
| In the selection, desktop | 12 | 12 | 24 |

The small case changes three of four images. The desktop changes two
of six, including the root with all six edges. Both versions share
unchanged B values. A second foundation sharing the exact choice adds
zero dependency bytes in either model. Choosing a different B for the
same P need not change an embedded parent.

This prices the dependency lists only. It excludes version markers,
integrity framing, alignment, transfer granularity and any savings from
reusing literals already present in the image. In particular it does
not measure new binaries or a new slot writer. Embedding could make bare
loading simpler. Indexes allow opening the graph before reading the
binaries and preserve existing B values. [G4](../source_plan.md#retiring-the-executable-catalog)
chose indexes in the selection. The on-disk encoding remains open.

## Surviving child

The model releases both saved choices and projects only the live branch
after the parent exits. It drops the other payloads before resolving the
delayed worker. The small branch keeps 70,404 bytes for itself and 63,420
for its worker. Plain flat retains 1,290,440 bytes, including the parent,
a 63,124-byte sibling, native Source and a 78,832-byte catalog. Rows,
links and indexed flat retain 133,824 bytes. The second case leaves just
the original desktop relay. It needs 103,524 bytes. Plain flat retains
10,454,096 bytes, including five other G executables. Keeping Home instead
requires 1,849,012 bytes and the whole 6,696,400-byte catalog, 8,545,412
bytes total. These are distinct reachable payloads. The live projection
and in-memory bookkeeping are extra. No executable bytes can be reclaimed
while a saved choice still owns them. These figures measure reachability. Today's Bedrock
still retains the publication catalog after a parent exits.

## Switching a worker and fetching only the difference

The small edit changed the worker (63,422 bytes), its caller (70,404)
and the root (75,084). A receiver holding the first edition has 1,081,532
bytes in common, needs 208,910 new executable bytes and can retire
208,908 old bytes after return is no longer needed. The desktop edited
only the GPU relay. That changed the relay (103,580) and the root
(85,428). The receiver already has 10,265,144 bytes and needs 189,008.
It can retire 188,952 old bytes. No unchanged program, Source or catalog
is fetched again. A preliminary edit to a volume program outside this
desktop's checked edges changed nothing. The run requires a new root.

| Missing payload and public metadata | Small, bytes | Desktop, bytes |
|---|---:|---:|
| Versioned rows | 209,631 | 189,718 |
| Flat P and B | 209,237 | 189,463 |
| Linked results | 209,187 | 189,310 |
| Flat B, eager | 209,109 | 189,271 |
| Flat B with indexes | 209,117 | 189,283 |

The receiver starts with the old metadata too. It differences the payload
inventory using public [Blob IDs](../../tools/blobid.py) derived from size
and B. The row case excludes local tags and counts the public projection.
These are computed byte budgets for complete missing objects assuming
known lengths and authorized storage. Add transport, discovery, length
information if needed, evidence and any missing source separately.
No network transfer, delta compression or second physical machine was
measured. Even the largest metadata saving is less than one KiB here.

## What crosses installations?

[The portable build design](../system.md#prepared-programs) can reuse the
**same 207 or 275 bytes** across compatible installations. If the loader
can resolve asset IDs, even the catalog reference can go. I would try
the smaller form with a locally derived catalog. This leaves three
distinct things to retain.

| Part | Required information |
|---|---|
| Prepared selection | Entry first, exact executable digests, direct native digests, compiler-derived child indexes. The digests cover runtime requirements, code identities, boot types and asset slots through the executable bytes. |
| Build result and evidence | Associate the selection digest with H, checked entry declaration and P, target ABI, recipe and toolchain. Check the runtime and dependency requirements against the request. Verify evidence from an authorized builder or retain local approval of that exact result through an authenticated operation. |
| Local state | Private cache authentication, recipient checks, admission policy, grants, data names, live and storage references, installed foundation, next and previous choices, revision, attempts and confirmation. Each installation creates its own. |

The first line measures the selection alone. A result that can answer
“who built which source for what target?” needs the second line too.
Several results can refer to the same selection. A provider location,
account, Space membership or transport credential has no place in its
identity. Private inputs keep their restrictions. Public locator costs
below apply only where publication is authorized.

```mermaid
flowchart LR
    R[Reviewed result for H and target] -->|Selection digest| S[One immutable table]
    S -->|B and child indexes| I[Verified images]
    I -->|P, boot type, runtime R and asset IDs| L[Local admission]
    D[Authorized storage] -->|Missing bytes and descriptors| L
    L -->|Local holds| A[Installation A]
    S -->|Same digest| B[Installation B verifies independently]
    B -->|Own grants and rollback| O[Owner B]
```

### Can the catalog be local?

[The host probe](../../tools/prepared-study/portable.py) changed the
toolchain metadata and reversed program and edge enumeration while
holding checked bytes fixed. Both indexed encodings kept their digests.
The guest probe independently prepared the same small selection on two
foundations with different launch bindings. A real toolchain change
that alters B changes the selection.

The probe read the actual public system catalog and the asset slots
observed by trusted init. It rebuilt the selected catalogs from the
verified entries and matched the guest SHA-256 and length for both
editions of both roots. It also rejected a missing entry, altered
payloads and range descriptors, a wrong Source length or byte, and a
rehashed selection with a circular child index.

The smallest tested selection with child indexes was **175 bytes for the small root and
243 bytes for the desktop**, including the child indexes. It omits
the catalog digest. Asset IDs and their slot order are already inside
the hashed executable. The local loader can supply scoped assets or
derive the packed catalog for its own use. It still needs a verified
local copy before offline start. These fixtures each had one image
using assets. With several users, preserve per-image slot order and
deduplicate by ID. Today's packer uses first encounter order. Two
different pack orders need not have the same catalog hash. Deriving
the catalog locally removes that packaging choice from the selection.
The packed and unpacked experiments have distinct identities. Never
strip a digest from an already approved result.

### Locating missing bytes

1. Carry the approved result reference and a way to resolve it through
   authorized storage. An exact reference avoids a lookup by H. If
   using a public v1 blob for the selection itself, supply its Blob ID
   or enough information to derive it. A SHA-256 alone cannot locate it
   at a service keyed by Blob ID. Keep source retention by H separate.
2. Compare the ordered executable and native digests with verified local
   content. A provider keyed by raw digest may need no extra locator per
   item. For [public v1](../../tools/blobid.py), B and byte length derive
   the Blob ID by hashing the 64-byte descriptor with zero times.
   A length hint is sufficient in this case. A private provider needs its
   own authorized mapping. Check bounds, actual length, descriptor and
   payload digest before trusting any header. Wrong hints can prevent
   retrieval and cannot authorize substitution.
3. Read R and the asset IDs from verified images. A missing external
   runtime has the same lookup problem as an executable. Asset slots
   already name Blob IDs. Resolve their descriptors and verify the
   corresponding bodies. Reading images first can cost another discovery
   round. A separate inventory can expose those dependencies up front
   without changing the selection digest.
4. Check each P, entry type, target and runtime compatibility, exact
   native Source and other privileged recipients, and the authenticated
   dependency relation. A digest alone cannot prove which children the
   compiler found. Publish only after retaining promised dependencies.
   Missing content, stale approval or incompatible bytes leave the old
   local choice intact. Another build of H requires a new decision.

The following adds one illustrative eight-byte length per missing
raw digest in selection order to the earlier calculation. It assumes
the result reference and selection locator are already known, an
installed runtime and either no other content or the previous edition.
The receiver and sender must agree which positions are missing. The
table excludes that request, provider routing, discovery, evidence,
source and transport framing. No length is sent for IDs already in
asset slots. The by-ID case counts the actual asset bodies and installed
range descriptors without the packed header and table.

| Local inventory | Selection with catalog, hints / total bytes | Selection by asset ID, hints / total bytes |
|---|---:|---:|
| Empty, small | 48 / 1,290,695 | 40 / 1,290,599 |
| First edition, small | 24 / 209,141 | 24 / 209,109 |
| Empty, desktop | 64 / 10,454,435 | 56 / 10,453,899 |
| First edition, desktop | 16 / 189,299 | 16 / 189,267 |

**Offline readiness has a limit.** Two of the twelve desktop assets
are [v2 ranges](../store.md#public-range-descriptor-v2). The packed
catalog includes two 64-byte descriptors. Home reached readiness
without the full payloads. In the absence of the filesystem, installed
ranges can be [empty slices](../file_system.md#verified-public-range-reads).
A promise of complete offline access would additionally require the
manifests (21 chunk digests, 672 bytes) and up to 41,212,532 payload
bytes before deduplication, assuming none present. Check the descriptor
against its ID, the manifest against its digest and each 2 MiB chunk
against its digest and exact length, including the short final chunks.
The measurements cover descriptor verification and byte accounting.
Actual cross-installation transfer and complete range retrieval remain
separate experiments.

## What happened in the guest

Staging wall times include the CLI request through reply, after importing
source. Each is one observation on a busy host. The guest made four
compiler requests for each small B edition, taking 2.886 and 3.077 s.
C prepared the same first edition in 2.964 s with four jobs. It later
prepared the second in 2.336 s with three jobs in a warm session. The
desktop made six requests per edition, taking 109.827 and 117.423 s.
Separate management boots can recompile unchanged programs. Identical
retained content does not imply a compiler cache hit.

The management probe changed and read back all ten compiled rows on
the small disk, including the seven distinct programs in the saved
choices, then verified all ten absent. The operation including the
real sweep took 18,986 µs and removed three abandoned executables.
The desktop changed and evicted eight rows, deleted no executable and
took 5,490 µs. Collection here ran with the management service present.
The model also traced the retained objects with no private key. Current
guest collection still needs the authenticated cache when compiled rows
remain. No claim of keyless collection of mixed caches follows.

The offline archives were 567,808 bytes. The small case used 256 MiB
and the desktop 1 GiB, each one vCPU with a 512 MiB disk. Bedrock
rehashed itself at the trusted first cell's readiness message. B was
`33f90cbb`, C was `ae4a000c`. For each small edition the two
foundations shared H, P and executable digest B. Their launch bindings
differed. The
desktop trials booted independent copies of the same collected disk,
one confirmed and one explicit candidate. Only the edited relay
printed its new message. Both reached Home.

| Cold launch through readiness | Read requests | Bytes read | Bytes written |
|---|---:|---:|---:|
| B second, C first, each | 43 | 1,089,536 | 0 |
| B return to first across restart | 174 | 5,935,104 | 184,320 |
| C still first | 44 | 1,064,960 | 0 |
| B return to second across restart | 175 | 5,910,528 | 184,320 |
| Desktop first and second, each | 95 | 39,432,192 | 0 |

These are measured store requests for the common VM path. They include
the existing manifest and guest startup work. Do not add the entire
metadata table to them or infer a VM speed difference between codecs.

A fresh run on a clone of the completed #409 export reproduced all seven
staged program and asset inventories. B second and C first again read
1,089,536 bytes each. Both desktops read 39,436,288 bytes, one page
more than in the first run. All four starts wrote zero bytes through
readiness. Both returns again wrote 184,320 bytes.

## What the host comparison establishes

The table uses the fresh run of `compare.py` at `04e037da`. Each value
is the median of 31 batches of 100 in-memory operations, in µs per
operation. Preparation includes canonicalization,
checking the input graph and hashing. Opening checks the preapproved
object digests, reconstructs bindings against observed headers and checks
payload availability. The indexed reader also checks ordering, cycles
and reachability. The other readers do less structural validation.
The timings include those differences and exclude file I/O, payload
hashing and compilation.

| Representation | Small prepare / open | Desktop prepare / open |
|---|---:|---:|
| Versioned rows | 15.00 / 6.59 | 23.30 / 9.49 |
| Flat P and B | 7.74 / 2.92 | 9.65 / 3.38 |
| Linked results | 11.07 / 8.85 | 15.48 / 11.38 |
| Flat B, eager | 6.38 / 2.45 | 10.13 / 2.96 |
| Flat B with indexes | 10.18 / 6.98 | 17.55 / 16.80 |

For vault, the guest selected `3a4f75be` and the checkout produced
`895d856a` for P `5f68ae1a`. The comparison opened both choices side by
side for every design. Substituting the other B in an ordinary lookup
changed the newly prepared digest and left the retained choice intact.
The small comparison used a synthetic second digest. After clearing the
mutable dictionary, the model reopened the files, switched, returned and
collected. Missing a dependency or payload, conflicting bindings, or
substituting a different object under the retained digest caused refusal.
A different builder's bytes still require appropriate evidence. A matching
trailer alone cannot authorize a private recipient.

## Smallest next steps

1. In trusted preparation, resolve the current authenticated compiler
   results into one complete checked choice, reject conflicts and separate
   the approval of H from reusable content. Initially keep the P column
   in memory. Exercise the same choice in ordinary launch and boot.
2. Mark exact artifacts directly from each retained choice. Stop keeping
   mutable P and T rows alive on its behalf. In the prototype this means
   dropping the code marks in `slot_hashes_load` once exact content owns
   retention. In `mark_cache` keep the separate rules for ordinary pins,
   running cells and legacy readers. Follow runtime and asset
   references already present in verified images. Preserve ordinary cache
   authentication and existing readers while they have users.
3. Hand the live owner the checked bindings and child indexes. Verify
   actual release and delayed spawn with the separate lifetime experiment.
   If all admitted images are read anyhow, omit durable P. Revisit the
   tradeoff before supporting lazy reads or larger graphs.

This would remove the saved launch's dependency on cache authentication
and edge traversal at open, duplicate dependency lists per foundation,
and any need for an immutable cache history or a separate tree of child
objects. It does not by itself retire Bedrock's publication catalog,
the legacy boot reader or the private compile endpoint. The current
eager launch already inspects the images. On these graphs an indexed
flat object gives precise reachability with one lookup. Linked nodes
saved some rewrite bytes compared with full P and B pairs, but neither
switch justified a separate object per child. Keep the encoding open.
