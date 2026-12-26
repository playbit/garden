# 2026-12-25, small edits to ordinary files, retained pages and I/O

**Use whole files and optional byte ranges against one exact file
version. Leave definition boundaries in Source.** On 64 real namespaces
with artwork, 64 small edits added 59 Garden pages whole, 16 with packed
definition spans and 5 with ranges. Over 8,255 sparse edits, spans and
ranges tied at 700 pages including the seed when packed 64 edits at a
time. Packing by bytes separated them at 461 and 332 pages. Sending
less data did little for synchronous write traffic.

This qualifies a choice of representation for
[M12–13](../file_system_plan.md#small-changes-to-ordinary-files).
[Reproduce it](../../tools/edit-study/README.md). The study uses the
Garden store core and separate host models of editing and replication.
The production publisher, retention rules, resolver and paired protocol
are unchanged. No disk or wire format is proposed.

## One file, three ways of saving the same bytes

```mermaid
flowchart LR
  A["display.g v7 · FOO = 123"] --> B["Change 123 to 124"]
  B --> W["Whole file"]
  B --> S["Ordinal and replacement definition"]
  B --> R["Replace final digit at its v7 offset"]
  W & S & R --> C["Separate runs · same group with a second file edit"]
  C --> D["Verify both bodies and publish together"]
  A --> E["Offline edit from v7"]
  E & D --> F["Preserve both display.g versions for Source"]
```

The harness gives each encoder the same ordered bytes and edit intent.
It checks each changed body and compares the cold result against the
expected files. Whitespace, incomplete text, order and comments are
ordinary bytes. No compression, content deduplication, history pruning
or rename inference. The span trial gets explicit boundaries on input
and pays to persist them. A range writer gets the actual changed
intervals, trimming equal edges of each requested splice independently.
This excludes the cost of discovering edits from a whole replacement.

* **Common cost.** A frame has a four-byte length, a 32-byte digest,
  writer and serial (eight bytes each) and a two-byte row count.
  A row has an eight-byte File ID, one byte each for operation and
  observed count, two four-byte lengths, a 32-byte result digest
  and 16 bytes per observed version. One edit with one base costs
  120 bytes before its payload. One request identity doubles as the
  version stamp. These are file or placement dependencies in one
  fixed scope. Directory-wide causality, membership, signatures,
  encryption, paths at seed and persistent lookup by version are
  outside the size comparison. The receiver already has the bases.
* **Whole.** Send the resulting bytes. No structure to reconstruct.
* **Span.** Seed each span with its u32 length. A single replacement
  carries a four-byte ordinal and the new span. Other changes carry
  start, removed and inserted counts (three u32s) and length-prefixed
  insertions. Moves pay to reinsert the bytes. No permanent IDs.
* **Range.** Send a u32 start and removed byte count, followed by bytes.
  Multiple intervals add a u32 insertion length to each. The containing
  row supplies the end. All starts refer to the original body. Copy the
  untouched gaps, replacements and remaining suffix in one pass. Both
  compact encodings materialize and hash a complete result here.

The [earlier comparison](versioned-projects.md#ranges-or-definition-spans)
used a 143-byte envelope and a count plus three u32s for one range.
Here the single-range tag saves eight bytes. Charging those eight back
on every sparse 64-byte definition edit at 4,096 entries gives 9,006
bytes versus 12,032 for spans, still three data pages each. If a caller
sends an entire changed definition as its single range, it pays four
bytes **more** than the single ordinal. The benefit depends on intent.

## Storage after 64 edits

Triples throughout are **whole / span / range**. Each row starts
empty. History excludes the seed and includes all 64 frames. Added
pages subtract that encoding's seed. Writes are 4 KiB pages across
64 separately flushed edits packed in one growing object. Reopen
times are median milliseconds to rebuild a host view from its log.

| Input | History B | Added pages | Pages written | Reopen ms |
|---|---:|---:|---:|---:|
| 4,096 × 64 B, sparse | 16,784,896 / 12,032 / 8,494 | 4,182 / 5 / 5 | 5,644 / 966 / 966 | 13.724 / 10.934 / 6.541 |
| Same, 128 changes per edit | 16,784,896 / 663,040 / 115,052 | 4,182 / 172 / 31 | 5,644 / 1,934 / 1,073 | 13.766 / 16.872 / 10.764 |
| std.math | 201,896 / 44,344 / 11,960 | 52 / 13 / 5 | 1,176 / 990 / 966 | 0.333 / 0.387 / 0.330 |
| 64 namespaces and SVG | 229,737 / 54,613 / 8,960 | 59 / 16 / 5 | 1,173 / 995 / 966 | 0.615 / 0.898 / 0.573 |
| Prose | 434,560 / 12,288 / 8,704 | 117 / 5 / 5 | 1,538 / 966 / 966 | 0.530 / 0.560 / 0.387 |
| SVG | 220,736 / 14,336 / 8,262 | 56 / 6 / 5 | 1,197 / 967 / 966 | 0.358 / 0.316 / 0.305 |
| Clock setting | 9,024 / 9,280 / 8,320 | 5 / 5 / 5 | 966 / 966 / 965 | 0.174 / 0.230 / 0.225 |
| Bare minutes | 7,936 / 8,192 / 8,320 | 4 / 4 / 5 | 965 / 964 / 965 | 0.181 / 0.232 / 0.229 |
| Opaque binary, full churn | 269,824 / 286,208 / 282,112 | 68 / 72 / 71 | 1,256 / 1,273 / 1,269 | 0.401 / 1.230 / 0.923 |

* The math cycle inserts and deletes a declaration, moves a function
  and puts it back, renames a constant and its use and undoes it,
  then adds and removes two comments. Repeat eight times.
* The tree uses the first 64 sorted `src/std` G files up to 8,192 bytes,
  728 declarations and 16 free headers, plus the unchanged 3,329-byte
  Garden icon. Seed payload 224,618 bytes. Add a 12-byte comment to the
  final definition in each file. The range log spends 7,680 bytes on
  frames and rows, 512 on coordinates and 768 on comments. No artwork
  repeats. Total pages were 141 / 99 / 87, or 314 / 287 / 286 with an
  object per edit. A change in object count can outweigh the codec.
* Outside G, give spans line boundaries. Toggle a word in README.md,
  increment the SVG width and cycle eight offsets in the
  [Clock trial](https://github.com/playbit/garden/blob/3ffc8651f390fa238f03e95799c08633def5fff9/src/sys/home/clock.g)
  spelling `offset_minutes = -480` plus LF and the earlier decimal-only
  fixture. These are generated settings documents. Change all 16
  256-byte records of a binary file including NULs. Sixteen adjacent
  replacements illustrate the penalty for blindly forwarding ranges.

### Increasing the number of small definitions

Start with the same padded G declarations as the earlier experiment.
Replace the value on line zero repeatedly or line 97j modulo the count
at step j. The 128-change case above edits every 32nd declaration.
Total Garden pages below include the seed and 64 edits. Hot and sparse
gave identical page counts. For each width the whole histories cost
64 × (120 + file length) bytes and spans cost 64 × (124 + width).
Range histories took 8,262 bytes hot and 8,304 / 8,472 / 8,494 sparse
at the three counts, independent of width.

| Definition width | 16 definitions | 256 | 4,096 |
|---|---:|---:|---:|
| 32 B | 39 / 32 / 32 | 169 / 34 / 34 | 2,153 / 68 / 64 |
| 64 B | 47 / 32 / 32 | 299 / 36 / 36 | 4,273 / 100 / 96 |
| 96 B | 55 / 33 / 32 | 429 / 39 / 38 | 6,401 / 141 / 136 |

At 4,096 × 64 bytes this is 4,273 / 100 / 96 physical bytes per
live definition including history. The four pages between compact
forms are the 16,384 seed length bytes. With a separate object per
edit, totals at that size were 4,391 / 299 / 295 pages.

**Context controls.** The host Source graph on the Max took the same
64-byte inputs via replace-all and commit on every edit. Its allocated
store grew from 2 to 4 MiB for either 256-definition run and from 4 to
26 MiB for 4,096 sparse. The final export preserved declarations,
comments and order but moved inline comments above their declarations.
Source also records semantic objects and history. The
[paired filesystem experiment](versioned-projects.md#growing-history-on-three-stable-ids)
measured 42.38 KiB of growth per v7 save on **different** inputs,
including owner and guest work omitted here. Neither control measures
a production speedup from changing the body encoding.

## Where the savings go over time

One file, 256 definitions of 64 bytes, stride 97 as above. Continue
past the file service's current 1,024-group bound. All three seeds
occupy 31 pages. The 64-edit packs keep every version.

| Edits | History B | Total pages | Page writes | Full replay ms | Current read from snapshot ms |
|---|---:|---:|---:|---:|---:|
| 319 | 5,264,776 / 59,972 / 42,149 | 1,367 / 56 / 56 | 12,202 / 4,815 / 4,815 | 5.37 / 4.03 / 3.07 | 1.08 / 0.91 / 0.66 |
| 2,111 | 34,839,944 / 396,868 / 277,268 | 8,877 / 202 / 202 | 78,328 / 31,905 / 31,905 | 35.11 / 25.79 / 20.33 | 1.11 / 0.90 / 0.66 |
| 8,255 | 136,240,520 / 1,551,940 / 1,083,812 | 34,623 / 700 / 700 | 305,524 / 124,841 / 124,841 | 145.89 / 101.79 / 78.07 | 1.09 / 0.93 / 0.66 |

At 8,255 edits the host logs occupied 136,257,536 / 1,572,864 /
1,101,824 bytes by st_blocks × 512 on the mini. A Max repeat allocated
137,969,664 for the same whole log. Ranges cost 131.29 bytes per edit,
of which 120 were common metadata, eight held the offset and cut length and
3.29 were inserted bytes. Every pack of 64 took three data pages in **both** compact
forms. At this boundary compact edits still wrote 15.12 pages per
edit. Holding each pack for one flush lowered that to 2,951 pages
**total** for each compact form. That delays durability until the
batch ends. The whole-file batch run failed to reserve a leaf on
both machines. A full pack needs 258 pages, above the
[256-page threshold](../../lib/ostore.h) for attempting a whole
512-page extent. The same workload flushed after each edit fit.

### Pack by size

Repeat the 8,255 edits closing a pack before crossing 64 KiB, still
flushing each edit. Each row includes the seed and 16 fixed pages
for superblocks and free space. Table and ID index include their own
nodes. Open and scan count page reads separately for mounting the
store and reading every pack. The writer kept its current block and
record tables resident and needed zero device reads after the seed
in these six runs.

| Pack, encoding | Data | Pack nodes | Table | ID index | Total pages | Pages written | Open + scan |
|---|---:|---:|---:|---:|---:|---:|---:|
| 64 edits, whole | 33,283 | 1,292 | 20 | 12 | 34,623 | 305,524 | 28 + 33,929 |
| 64 edits, span | 392 | 260 | 20 | 12 | 700 | 124,841 | 28 + 769 |
| 64 edits, range | 392 | 260 | 20 | 12 | 700 | 124,841 | 28 + 709 |
| 64 KiB, whole | 35,777 | 5,506 | 354 | 180 | 41,833 | 171,823 | 279 + 38,567 |
| 64 KiB, span | 385 | 50 | 6 | 4 | 461 | 128,354 | 17 + 463 |
| 64 KiB, range | 270 | 36 | 6 | 4 | 332 | 128,156 | 17 + 308 |

A byte limit let many more small edits share an object. For ranges
this removed 368 retained pages but increased writes by 2.66%.
It made the whole case worse for retention because only three whole
edits fit. The best limit remains open.
The range run retained 5,312 physical bytes per live definition
including all history, down from 11,200 with the count limit.

### Reopen, indexes and memory

At 8,255 edits the median validation, in-memory installation and
buffered append took 15.29 / 12.65 / 9.96 µs over the first 64 and
15.23 / 12.71 / 9.98 µs over the last 64. This excludes finding edits,
encoding and fsync. Full replay spread over five trials was
140.70–153.81 / 101.55–102.34 / 76.38–78.31 ms. Traced peak Python
memory reached 1,451,653 / 1,435,665 / 1,418,905 bytes. Process peak
RSS including the interpreter was 25,149,440 / 24,936,448 / 25,051,136
bytes. The receipt dictionary alone reached 1,236,176 bytes including
stamp and digest objects. This exceeds the entire range log. The
dictionary is rebuilt, with no separate on-disk receipt index.

Every 256 edits the long run also wrote a replaceable host snapshot
of the current file, stamp and eight-byte tail offset. Each measured
stop had 63 edits left. For ranges the last snapshot took 16,496
bytes and its final tail 8,316. Writing all 32 snapshots cost 527,872
bytes beyond the log. The last read peaked at 208,818 traced bytes.
These side files are excluded from the Garden page counts. They
accelerate a current read on trusted input. They cannot recover prior
receipts, branches or conflicts, serve as a publication boundary or
authorize pruning. Whole files could instead use a direct offset to
the last full version. Full replay here checks every frame equally.

### Branches and a returning writer

One fork per form at each stop. The harness retains the immutable
parent file. Store 56 bytes for its tip, frame digest and a new writer
ID. At 8,255 edits, creating that host file took 224 / 200 / 173 µs.
The first edit added 16,504 / 188 / 132 bytes and took 217 / 103 / 112 µs
including encoding and close without fsync. Host allocation after
that edit was 20,480 / 4,096 / 4,096 bytes. Reopening through the
entire parent took 137 / 101 / 78 ms. The parent stayed unchanged.

Separately supply a concurrent version relative to the **seed**.
Admission with that base already loaded took 17.5 / 14.8 / 10.9 µs
at 319 edits and 18.5 / 15.3 / 11.8 µs at 8,255. Keep both file heads.
One sample each, one-minute load 19.72. This excludes finding or
repairing a missing base. A tip record cannot keep ancestors alive
on its own. This is no test of a production collector.

## Publication, recovery and offline edits

* Publish a G change, a rename and two splices to another file together.
  A strict prefix of the 275 / 305 / 290 byte group never exposed
  one row alone. Reopen every byte prefix. Verify length, checksum,
  grants, unique fields, observed versions, bounds, result length and
  hash before installing the group. Fail closed on a damaged suffix.
  Retrying identical bytes after restart is a no-op. Reusing that
  stamp for different bytes fails. Changing a file and restoring its
  bytes cannot make an older base current again.
* Append the same group to its seed's page through Garden's object
  store. Open and verify a second view after **each** ordered 4 KiB
  device write. Each encoding gave 13 seed-only states, then two
  complete states. No reordered writes, partial device sectors,
  physical power interruption or production receipt recovery here.
* Partition three writers after the same display.g. A edits FOO
  and renames, B edits UNUSED, C competes on FOO and deletes the
  placement. A and B retain two bodies even though their changes
  are disjoint. Source merges the two constants. Source reports a
  conflict on A and C. A review of A and B becomes stale when C
  arrives. A disconnected reviewer who already committed a resolution
  of A and B can still send it. All 24 orders of the four frames,
  with missing-parent retry, duplicates and reopen, leave C and the
  resolution as body heads and the rename and tombstone as placement
  heads. The dedicated fixture retains every base. Seed plus four
  frames cost 1,001 / 967 / 905 bytes, including the deletion witness.
  The trial checks alternatives, leaving winner selection and directory
  rules to the existing resolver.

## Connected peer

Two separate processes on one mini, one outstanding frame over a Unix
socket pair. The sender starts with a prepared frame, validates,
installs and flushes its file buffer, then waits for local fsync
before sending. The receiver validates and installs into a separate
view, appends, flushes its buffer, reads and hashes the selected bytes,
sends that digest, calls fsync and sends one more byte. The sender
compares digests. The two journals match the input after shutdown.

Times in **µs**, p50 / p95 / p99 nearest rank on 64 samples per row
after the seed. RTT uses 64 one-byte echoes before the seed. All
other times are cumulative on the sender's monotonic clock. No
cross-host subtraction or one-way visibility estimate. Each return
stream totals 2,112 bytes excluding startup, echoes and seed.
One-minute load 9.88. Order as shown.

| Case | Sent B | Echo RTT | Staged | Local fsync | Read ACK | Peer fsync ACK |
|---|---:|---:|---:|---:|---:|---:|
| Clock whole | 9,024 | 11/17/25 | 8/14/24 | 31/49/57 | 50/87/199 | 73/128/295 |
| Clock span | 9,280 | 5/8/12 | 10/24/33 | 37/58/70 | 62/109/208 | 92/147/239 |
| Clock range | 8,320 | 5/7/17 | 10/25/33 | 36/60/65 | 62/109/210 | 91/132/274 |
| Sparse 4,096 × 64 B whole | 16,784,896 | 5/8/21 | 228/256/273 | 302/360/518 | 816/1,002/1,051 | 884/1,082/1,127 |
| Same, span | 12,032 | 10/14/26 | 167/190/238 | 202/240/281 | 513/562/611 | 540/610/654 |
| Same, range | 8,494 | 5/10/22 | 109/133/162 | 138/168/199 | 349/427/520 | 382/459/562 |

This measures actual application bytes on a local socket. It omits
the network, paired inventory, cryptography, guests and service
scheduling. Host fsync is the boundary measured on each end, without
a drive-cache guarantee. A sub-millisecond local read ACK does **not**
qualify the connected Garden target.

## Conditions and limits

Garden 64a0c495d plus the isolated probe. Apple M4 Pro mini (Mac16,11,
Python 3.15.2) and M5 Max (Mac17,7, Python 3.14.7), Darwin 27.2.0,
16 KiB host pages, native processes without nesting. Clang with ASan,
UBSan and warnings as errors for the C probe. Fresh 256 MiB RAM device,
Garden store v7 with 4 KiB pages, one writer, full readback and
verification. Device writes include metadata. They do not measure SSD
wear. The cold log reader is a separate process rebuilding five fresh
views without evicting the host page cache. Allocation tracing runs
separately. Timing tables use the mini at nice +15, load 5.26 at
launch. The busy Max repeated the 87 cells. Storage and page I/O
agreed for the Garden device. One pass on the mini and two on the Max.
The Max repeats produced identical journals and snapshots. Host allocation,
timing and Python memory varied.
Page cuts and Source checks ran on the Max.

## What to keep and what to delete

1. Accept whole bytes from any editor. When an editor already knows
   small changes, validate base-relative byte ranges and use them
   only when the total encoded change beats a whole body and replay
   stays bounded. Coalesce adjacent edits. Favor whole bytes for tiny
   settings and dense churn. Measure the production read and flush
   paths before setting a threshold or checkpoint cadence.
2. Drop the experimental span journal, ordinal operations and durable
   boundary index from consideration. Rebuild spans in Source for
   navigation, review and binding-aware merge. The ordinary file
   path needs no G parser, definition identity or per-range conflicts.
   Keep the three encoders here only as reproducible controls.
3. For new small edits a pack can avoid a separate record, key and
   allocation per replacement. The trial gives no basis for deleting
   an existing stored reader, complete replacement, blob grants,
   version heads, merge bases, receipt checks, installed pins,
   tombstones or repair. Before adoption, qualify a bounded persistent
   lookup and checkpoint scheme including interrupted publication,
   historical reads, offline repair and grant isolation in the owner.
