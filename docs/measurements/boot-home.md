# Boot a G root containing Home by hash, 2026-12-12

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages. Garden Linux
7.3.3 ran in Virtualization.framework with 2 GiB of RAM, 4 KiB pages,
EL0 cells and no nesting. Single runs on a shared machine.

Import `src` without `tests` or `c` on a fresh 512 MiB disk. Add a
`system.main` declaring the local supervisor, taking the readiness endpoint,
naming `prog sys.home.main`, printing a marker and sending ready. Halt,
then time `garden boot -n NAME network=0 HASH` through power-off. The
second boot adds `buildport=0`. Neither starts the graphical desktop.

## Isolating the publication limit

Before rebasing on the shared runtime, two attempts at b66de69f hit
Source's compiler reply deadline after 64.29 and 63.98 seconds of wall
time. For the following comparison I gave Source 30 extra seconds to
wait. The Mac image used the same prebuilt 60-second worker throughout.
Both compilations finished within the original budget and the change
to the wait was discarded.

| Publication limit | Result | Wall time |
|---|---|---:|
| 1 MiB | Both builds completed, staging refused Home | 35.42 s |
| 2 MiB | Cold preparation, boot and readiness | 32.63 s |
| 2 MiB | Same slot, offline and compiler disabled | 0.33 s |

Both preparations sent 9,505,834 bytes to the worker and received
1,368,544, including framing. The root was 58,940 bytes and Home
1,309,388. Both successful boots reported 1,664 KiB in the Memory pool
at exit. Peak usage was unmeasured. Init sizes each frozen copy to the
image rounded to a page. The higher limit adds no fixed buffer. The
supervisor can now hash up to 2 MiB under its lock and compare that
many bytes on a duplicate.

## After rebasing on 03049f25

With the original deadlines, the [local G4 test](../running.md#boot-a-local-g-system)
first timed out waiting for the Home compiler reply. A second run passed.
The root started its test child and reached ready. Collection kept the
1,308,796-byte Home executable. The same root booted again with both
network and compiler disabled. Cold compilation remains sensitive to load.
