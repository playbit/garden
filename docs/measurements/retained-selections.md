# 2026-12-29, collection from exact selections, bytes kept and pages read

**We can retain and collect the right bytes without a compiler row.** A
header that names every P, B and direct child is enough for every kind
of owner. In the prototype no row is a root and no edge comes from one.
It collects with the compiler replaced or absent, where today's walk
loses an app's children or refuses. It needs a stored-data change first:
an existing pin that names only P does not say what to keep.

This is the second [G4 study](../source_plan.md#making-build-results-disposable).
[The prototype](https://github.com/playbit/garden/blob/6275e9e5fc24e395488936c56197b5d38edfc551/tools/retention-study/README.md) changes no production
code. Approval and the cost of a restart belong to the other two.

## What holds what

| Owner | Today | Names exact B? | In the prototype |
|---|---|---|---|
| Current, good, trial | v4 slot header, each entry and direct mask | Yes | Same header |
| Previous | The same header under `r ‖ good's binding` | Yes | Same header |
| App started by P | `app/label` → P, resolved under the active T | No | Header under `s ‖ name` |
| App from a checked start | `app/label` → B of the entry | Entry only | Header under `s ‖ name` |
| Explicit pin of bytes | name → B | Yes, no children | Unchanged |
| Offline hold | None beyond pinning each B by hand | | Header under `s ‖ name` |
| Live cell | Bedrock's Images, and rows of every T that name its B | In memory | Its choice, in init's memory |
| Pending start | The request's hash, `held` | No | Its choice, before the first read |
| Request being served, stage or build in progress | Its hash, bindings or runtime, in init's memory | Yes, but a start by P | Not covered |
| The other desktop of a shared Pi | Its slots and previous, same headers | Yes | Not covered |
| Runtime | Digest in each binary's header | Yes | Same. A named owner with a missing one refuses |
| Public assets | Packed catalog, a content row of the header | Yes | Same |

Slots never needed the rows for their bytes. They keep them for the
three privileged services alone, whose [admission](../system.md#keeping-software-independently-of-the-compiler-cache)
reads an authenticated row. The prototype keeps those rows unread and
follows no edge from them, so that check is untouched.

The rows today's walk follows cannot answer two questions.

- **Which children?** Two choices of Music Box share the player's P and
  B. One row per P and T holds one B for the exporter. The two headers
  keep both exporters and each start gets its own.
- **Which toolchain?** T covers Source, the compiler and the SDK. The
  first boot after an update has a new T, and every P pin's rows are
  under the old one.

## Same disk, both collectors

M5 Max, 16 KiB host pages, macOS 27.2, Garden Linux 7.3.3, two vCPUs,
1 GiB RAM, EL0 cells, no nesting, 025d20d3a with the study. The test
Bedrock counts store pages as in [the retained boot](retained-boot.md).

```sh
gmake
python3 -u tools/retention-study/exercise.py --measure
```

A root, 1 or 32 apps and 24 unrelated binaries. Every app has two
programs of its own and shares two with the root. Its pin names P. The
rows of eight older toolchains are there too. The candidate's disk
had its pins converted in an earlier boot, so each collection starts
with a cold cache.

| Apps | Collector | Deleted | Keys marked | Bytes marked | Bytes reclaimed | Pages read | Pages written | Pool, KiB | ms |
|---:|---|---|---:|---:|---:|---:|---:|---:|---:|
| 1 | Today, same compiler | 23 binaries | 13 | 1,533,245 | 4,600,313 | 1,250 | 87 | 4,096 | 13.1 (10.8 to 18.0) |
| 1 | Today, compiler replaced | 25 binaries | 7 | 1,285,093 | 4,848,465 | 1,123 | 84 | 4,096 | 16.2 (10.7 to 28.0) |
| 1 | Today, no compiler | Refused |  |  | 0 | 525 | 0 | 4,096 | 5.3 (4.6 to 21.2) |
| 1 | Candidate, no compiler | 23 binaries | 9 | 1,533,245 | 4,600,313 | 1,250 | 88 | 4,096 | 13.5 (13.0 to 16.0) |
| 1 | Candidate, pins not converted | Refused |  |  | 0 | 525 | 0 | 4,096 | 5.5 (5.1 to 7.4) |
| 32 | Today, same compiler | 23 binaries | 137 | 9,225,957 | 4,600,313 | 5,218 | 308 | 4,096 | 79.7 (55.3 to 104.6) |
| 32 | Today, compiler replaced | 87 binaries | 7 | 1,285,093 | 12,541,177 | 1,237 (1,226 to 1,237) | 865 (833 to 865) | 4,096 | 94.7 (60.7 to 120.4) |
| 32 | Today, no compiler | Refused |  |  | 0 | 525 | 0 | 4,096 | 6.0 (5.7 to 12.3) |
| 32 | Candidate, no compiler | 23 binaries | 71 | 9,225,957 | 4,600,313 | 5,258 | 601 (577 to 601) | 8,192 | 87.8 (51.7 to 104.6) |
| 32 | Candidate, pins not converted | Refused |  |  | 0 | 525 | 0 | 4,096 | 5.5 (5.0 to 7.0) |

Median of five boots, with the range where they differ. Pages are 4 KiB
requests to Linux from the boot to its end, less what an idle boot of
the same disk reads. Bytes marked are the binaries' own sizes. A refusal
stops before it has marked everything, so its marks are left out.

- **The bytes agree when the compiler does.** With the same T both keep
  the same set. The candidate holds it with no grant at all.
- **After a replacement today's walk deletes the apps.** Their pins still
  stand and name nothing. With the source and a compiler they build
  again. Offline they are gone.
- **Reads do not improve.** A mark still visits every binary's header to
  find its runtime. The rows are a small part. The first sweep writes
  more because it also deletes the rows.
- **Memory does not improve.** Both use init's fixed table of 4,096
  marks, 264 KiB. The candidate fills about half as many. Bedrock's pool
  grew to 8 MiB for the candidate with 32 apps and 4 MiB for today's
  walk. I did not trace why. Its disk had 32 more commits in the cache's
  map from the conversion.
- **No claim on time.** The Mac was busy and the ranges overlap.

## Who releases what

The driver works out the set from the choices and compares it with
everything the cache holds. Eight owners were released one at a time in
two orders with a collection after each. Nothing went early and the
shared programs went with their last holder. At the end all
1,877,857 bytes had left the cache and 1,900,544 or more were free again in the
store, counted after the next boot had walked its retired Spaces.

| Case | Result |
|---|---|
| Exporter that never ran, after collection and an offline reboot | Starts. Returning to previous starts the other exporter |
| Two choices with the same entry | Each starts its own exporter |
| Live cell, every stored copy deleted | Its delayed child starts from Bedrock's Image |
| Its hold released and a collection in the middle of a start | Completes if registered before the first read. Refused otherwise |
| Power lost while publishing | The old choice, or the new one once synced. Never a mix |
| Power lost between two batches of a sweep | The rest goes at the next collection |
| Bad record, missing worker or runtime, pin with no selection | Refuses. Deletes nothing. Releasing that name collects |
| Bad slot | Production refuses it before the marks, so the prototype's own check of slots is untested |
| Slot whose programs need another Bedrock's runtime | Collects. The slot carries that Bedrock |
| Disk written by production init, Source and the compiler, with one app loaded by bytes | Same set as production. Production init still boots it |

Pins with rows are tested on rows the study writes, since its image never
holds an installation's key.

I also planted 23 mistakes in the collector, one at a time, such as
skipping previous or a child. Each made its group fail.

## Pins that name only P

A conversion writes the record and removes the pin in one commit, before
anything deletes a row. Afterwards an unresolved P looks like a hash of
nothing.

| Rows for the pin | Conversion |
|---|---|
| A complete selection under the active T | Takes it. That is what a start would open |
| None active, one distinct complete selection under older Ts | Takes it |
| Two or more that differ | Refuses. Nothing records which one ran |
| No key to check the rows with | Refuses |
| `app/label` → B of a G program | As above, among selections whose entry is B |
| The same with no such row, as when a person loads a file | Those bytes alone. A start by bytes binds no child, but see below |
| Any other B | Stays a hold on exact bytes |

Today's collector drops a linked app's row and children once the app
closes. What is left looks like a loaded file, so the conversion records
an app that fails when it starts its child. The bytes were already gone.
A cutover has to say so to the person rather than call it a saved app.

The second row matters most: the active T is already the new one at the
first boot of an update. My conversion looks up each row in a snapshot of
its own, which loads the cache's map again. It read 162,333 pages for
32 apps, four times as many for twice the apps. One snapshot for all of
them would avoid that.

## Before any cutover

1. **An older init deletes the records' bytes.** Today's collector does
   not know `s ‖ name`. After a rollback it collects what only a record
   holds. The test shows it. Pin each B beside the record, within the
   64-pin limit, or make the older init refuse.
2. **A runtime can live only in the old Bedrock.** Nothing stores the
   embedded one. Unless a record stores that runtime when it is written,
   one saved app stops every collection after a foundation change.
3. **A refusal needs a way out.** The [contract](../store.md#the-binary-cache)
   lets a pin or slot name bytes the cache lacks, for a later push to
   repair. The prototype refuses both. A pin can be released. Good and
   previous can only be replaced. It takes two confirmed builds, since the
   first moves the broken good to previous. At the cache's cap a push
   collects first, so the repair is refused too.
4. **Cover the owners above that the prototype leaves out.** Without the
   other desktop's bank a collection deletes that desktop's programs.
5. **A record has 16 rows**, 15 with a public catalog. Files a program
   owns privately are not in it.
6. **Marking checks entries and headers, not every byte.** An open still
   hashes the bytes, as today.

## Code and decision

| Lines | Production today | Prototype |
|---|---:|---:|
| Marks | about 95 | about 150 |
| Writing and reading a record | | about 45 |
| Conversion, removable once no old pin is left | | about 140 |

The 95 are the row walk, the slot hash list and its lookups. The
sweep, runtime marks and holds on live objects stay. So do the row tags,
key and grant, which admission and build reuse still need. The 95 handle
both desktops and a stage in progress. The 150 do not.

**Keep production's collector for now.** This part alone adds code and
saves no reads or memory. What it buys is correctness: an app keeps its
children through an update and a Garden without a compiler can collect.
Adopt it for that, or once the other two studies let the tagged rows go.
Resolve the first four points above first.
