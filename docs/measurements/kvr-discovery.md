# 2026-12-14, K4 discovery, watches and collection scans

[Design and acceptance](../kvr.md#discover-committed-stores)

**Prefer B for raw discovery.** In all six boots an otherwise idle
snapshot watch prevented retirement. With the writer's window unmapped
and its delete handle still live, `SYS_COMMIT_UNHELD` returned
`SYS_E_BUSY`. Closing just the watch let the identical deletion succeed.
[Bedrock counts every hold](../../bedrock/space.c) for this operation.
B gives up the discovery handle after reading the root. A real session
can still delay retirement while it needs the snapshot.

## Guest comparison

Garden `8a053ffb`, [usual Garden VM](README.md#the-usual-machine),
M5 Max, macOS 27.2, 16 KiB host pages, Linux 7.3.3, 4 KiB guest pages,
four vCPUs, 2 GiB RAM, EL0 without nesting. Six fresh incognito boots
alternated AB and BA. Each cell tested both paths in separate phases.
Each value is the median of six per-boot medians over 21 iterations.
Ranges span the per-boot medians. Units are µs.

Time from the last commit's return to identifying and reading all
changed roots, including verification and closing transient snapshots.
One tree changed once. B scan is the portion through ID and generation
comparison. Rows include the test trees, extra private Spaces and five
other records. The last column counts B's inspection calls including
the empty last page.

| Trees | Rows | A, persistent | B, transient | B scan | Calls |
|---:|---:|---:|---:|---:|---:|
| 1 | 6 | 94.77 (90.46–111.83) | 97.12 (90.96–114.12) | 2.88 | 2 |
| 8 | 13 | 104.60 (93.42–121.46) | 97.50 (89.29–113.54) | 3.19 | 2 |
| 64 | 69 | 91.96 (89.00–109.04) | 104.37 (94.29–124.92) | 7.04 | 2 |
| 64 | 325 | 91.35 (88.83–104.96) | 101.29 (97.17–119.88) | 10.38 | 3 |
| 64 | 581 | 91.92 (89.04–104.79) | 105.50 (100.50–121.54) | 14.17 | 4 |
| 64 | 1,093 | 96.67 (88.04–111.71) | 115.02 (111.67–127.79) | 21.52 | 6 |
| 64 | 4,165 | 91.69 (88.04–102.46) | 162.06 (154.46–187.33) | 65.75 | 18 |

One refresh after a burst, with 64 trees and 69 rows.

| Work before refresh | A, persistent | B, transient |
|---|---:|---:|
| Eight commits to one tree | 102.54 (95.67–127.79) | 113.96 (101.79–127.58) |
| Eight trees in one commit | 866.10 (805.92–929.04) | 856.15 (769.75–942.17) |
| All 64 in one commit | 7,675.44 (7,149.33–8,449.38) | 7,310.17 (6,551.46–8,440.71) |

The burst ranges overlap. Sparse changes in a large catalog cost more
with B. [Inspection](../../bedrock/inspect.c) returns even private rows
and joins each page with the object table. K4 needs neither the excluded
rows nor the holder information. Measure real G workloads before adding
a narrower enumeration interface.

## How to repeat the comparison

Use a C guest as the raw replicator with the boot Instance grant.
Create one-block KVT children of its store. Keep the writer handles.
Add committed private children and close them to grow the catalog.
For each change rebuild a one-row tree with an increasing value, record
its 32-byte root, then commit the changed handles together. An initial
pilot repeatedly edited the same fixed-size tree until insertion failed.
All measured runs rebuilt the tree to keep the modified page count fixed.

- **A** calls [`cell_replica_watch`](../../cell/inventory.c) per tree
  before timing. Drain actual `REVISION` events, combine their slot bits
  and replace the affected watches. Release all watches between phases.
- **B** starts with cached IDs and generations. Supply one synthetic
  wake per batch. Page through `SYS_INSPECT_SPACES` in 16 KiB buffers
  (256 rows), skip private, new and deleting records and compare by ID.
  For each change use the same watch call and immediately unwatch.

Every changed mask and latest root matched. At 64 trees, A retains 64
discovery handles, windows and pins between batches. B retains zero.
A pin can outlive a resident frame, so this count gives no resident
byte estimate. Writing and observing in one cell excludes inter-cell
scheduling. This comparison omits production wake delivery for B, G
dispatch, peer traffic and the cost of producing the notifications.

After reading the first page of the largest catalog, commit another
change to its first test tree. In all six boots the current scan missed
it, the next scan found it and a third scan found no further change.

## A change behind the cursor

A two-page model checked whether the final visible IDs and revisions
could be recovered after the last change. One row per page. Initially
the first row is visible and cached and the second is empty. The
individual-watch version already watches the first row.

For each of three steps, publish a fresh ID in an empty row or retire
its occupant, commit a revision to a row if occupied, or change a
private Space. That gives five choices per step across the two rows.
Place the steps, in order and allowing ties, after any of these eight
points in one scan.

1. Consume the pending wake.
2. Inspect row one.
3. If new or changed, read its snapshot by ID and establish any watch.
4. Inspect row two.
5. Repeat the snapshot step for row two.
6. Forget IDs missing from the enumeration.
7. Prepare to sleep.
8. Sleep.

Membership changes latch a new scan. In A a commit to a watched ID
latches a refresh of that ID. In B a visible commit latches a scan.
The model assumes successful reads of still-visible IDs and reliable
delivery of latched work. A pending pass after the changes stop can
reconcile the whole collection.

Of 15,000 schedules per design (120 placements × 125 action sequences),
neither left stale state without a wake to repair it. Moving consumption
of B's pending flag to step 7 lost progress in 7,036 schedules. For
example, a birth on page one while reading page two was forgotten.
Consume the indication **before** enumeration and leave any new one
pending. This checks an ordering rule. Actual delivery under queue
pressure and concurrent publication still needs a guest test.
