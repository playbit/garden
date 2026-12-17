# 2026-12-17, live Source pins, Sketch open time and closure walks

G4, milestone 13. I compared 069d28be (including [#421](https://github.com/playbit/garden/pull/421))
with the same tree plus the Source change. The two versions used the
same Home and gateway binaries. Apple M5 Max, macOS 27.2, 16 KiB
host pages, Virtualization.framework without nesting, four vCPUs,
2 GiB, Linux 7.3.3 with 4 KiB pages, EL0 cells.

## Reopening

The median warm request for the source facts went from 45.79 to
0.29 ms with a persistent key and 46.85 to 0.27 ms with a transient
key. All 20 warm opens on the changed Source had zero full walks,
code searches and compiler jobs. The [earlier retained launch](retained-launch.md)
measured 60.60 and 59.69 ms to first presentation.

Warm rows give medians and ranges for ten samples per column. Other
rows give the two observations in order. Worker times overlap launch.
Concurrent builds varied across runs, so the cold timings do not
isolate the effect of fewer walks.

| Interval | Persistent main | Persistent live pin | Transient main | Transient live pin |
|---|---:|---:|---:|---:|
| Warm Source, ms | 45.79 (42.97–49.72) | 0.29 (0.22–0.46) | 46.85 (38.81–55.74) | 0.27 (0.19–0.42) |
| Warm to first scene, ms | 63.56 (60.19–72.03) | 16.51 (11.74–26.48) | 65.30 (52.38–76.23) | 18.14 (11.71–28.35) |
| Cold to volume, s | 48.90 / 32.05 | 51.45 / 33.06 | 46.84 / 33.13 | 51.23 / 34.35 |
| Cold volume worker, s | 47.00 / 30.76 | 49.86 / 31.86 | 45.13 / 31.89 | 49.55 / 32.86 |
| Cold Sketch worker, s | 22.55 / 10.15 | 16.19 / 9.90 | 15.86 / 10.11 | 15.27 / 10.30 |
| Cold Sketch to first scene, ms | 23145.51 / 10486.20 | 16518.76 / 10130.66 | 16352.67 / 10458.78 | 15633.52 / 10517.07 |
| Restart to volume, s | 0.62 / 0.54 | 0.65 / 0.64 | 54.35 / 37.58 | 40.30 / 36.18 |
| Restart volume worker, s | 0.00 / 0.00 | 0.00 / 0.00 | 50.93 / 36.16 | 38.52 / 34.87 |
| Restart Sketch worker, s | 0.00 / 0.00 | 0.00 / 0.00 | 16.56 / 13.75 | 17.30 / 11.89 |
| Restart Sketch to first scene, ms | 62.36 / 66.46 | 16.95 / 25.35 | 16828.47 / 14074.47 | 17555.35 / 12057.10 |
| Moved main, ms | 56.82 / 56.21 | 13.57 / 23.74 | 73.53 / 52.34 | 30.03 / 15.83 |
| Comment only, ms | 69.77 / 57.28 | 16.82 / 17.02 | 70.02 / 63.58 | 12.77 / 14.01 |
| Changed dependency, ms | 17293.50 / 16611.68 | 17795.38 / 12999.44 | 17208.98 / 12900.11 | 11276.68 / 10909.58 |

## Where the work went

Home still asks twice when creating a drawing and once when opening
one. Both requests on creation use the model checked at retention.
The 1,602-object, 552,546-byte Sketch closure previously had five
walks on creation. Three disappear.

1. The filesystem hold refresh takes the pin's checked blob IDs.
   It also skips walking two unrelated probe pins.
2. The check before file creation looks up the declared argument
   by exact entry hash and compares the requested name.
3. The check before granting file access does the same. Home still
   compares the declaration's source hash to its own OpenFile.

The two remaining walks are retention and a build miss. On a miss
init can request just the code hash. Source still searches the two
probe closures and Sketch. The [#415 experiment](checked-launch.md)
also changed preparation and used the checked tree immediately,
so it needed only the retention walk. Its median warm source requests
took 0.37 ms and 0.38 ms, with first scene times of 13.16 ms and
14.02 ms. The builds and loads differed between studies.

The live inventory replaces a flat 30,720-byte scratch list of blob
IDs with 16 pin records of 2,608 bytes each and a four-byte count.
The net increase is 11,012 bytes of static storage, measured with
`llvm-nm -S`. The filesystem receives the same IDs in pin order.
Only the resolved name and the source, declaration and code hashes
survive alongside the IDs. There is no persistent format change.

## Counts per action

Each entry gives Sketch walks / probe walks / code searches / compiler
jobs. Startup and explicit collector reads are separate. Both policies
had the same counts except for the restart row.

| Request | Main | Live pin |
|---|---:|---:|
| Create | 5 / 4 / 3 / 1 | 2 / 2 / 3 / 1 |
| Warm, moved main or comment only | 1 / 0 / 0 / 0 | 0 / 0 / 0 / 0 |
| Restart, persistent | 1 / 0 / 0 / 0 | 0 / 0 / 0 / 0 |
| Restart, transient | 2 / 2 / 3 / 1 | 1 / 2 / 3 / 1 |
| Changed dependency | 4 / 2 / 5 / 1 | 3 / 2 / 5 / 1 |
| Collect before spawn | 2 / 2 / 3 / 1 | 1 / 2 / 3 / 1 |
| Drop, refresh holds and try to open | 2 / 2 / 0 / 0 | 0 / 0 / 0 / 0 |

* On reboot Source still reads the on-demand closure to restore the
  run pin. The first filesystem hold refresh checks the three roots.
  A persistent key allows both the volume and Sketch to reuse their
  authenticated builds. A fresh transient key requires one compiler
  job for each. The volume's code search then visits all three pins
  before reaching main.
* A moved main leaves the saved H unchanged. A comment produces a
  different H with the same code. The edited dependency produces new
  code and a build. The same-code probe with a changed declaration was
  refused on each attempt, even after the legitimate probe ran.
* During the pause before the grant, main moved and both collectors
  ran. The three pin roots survived. The unheld executable was absent
  after collection, so the ordinary miss compiled it again. Dropping H
  later refused the open before spawn. The pin owns no executable
  lifetime, unlike the experimental hold in #415.

## Method

Use the [checked launch fixtures](https://github.com/playbit/garden/tree/069d28be/tools/checked-launch)
at 069d28be on fresh 1 GiB disks with `service=0 network=0 offscreen=1`.
Use the ordinary gateway and the timing-only `before` and `beforegap`
Home builds on both sides. Use the probe and seed fixtures and the
on-demand CLI for the two extra roots. Count successful closure
walks, restoration reads, code searches and compiler jobs separately
in the guest console. Time from the file action to the first scene
message. Keep volume startup and the collection pause separate.
The seed alone supplies the volume executable.

Run two rounds with a fresh persistent profile and a fresh transient-key
disk per version. Keep each disk across boots. Close and reopen five
times per round, comparing the saved pixels each time.

The first timing round reached the dropped-pin refusal but the driver
then tried to use the file inspector while the retrieval prompt covered
it. The second round raises the surviving window directly. The initial
setup also tried a changed Source with a stale image grant. It could
not build the volume. Both measured images used a full build with
matching grants.
