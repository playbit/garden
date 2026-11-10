# 2026-11-10, S2, the image cache and start by hash

docs/source_plan.md S2: an image is pushed once into a cache in init's
default store, named by the SHA-256 of its bytes, and a cell is started
from a hash; `garden load` is the two together (docs/source.md 9).
Nothing in `sv` or on the ring changed; the path that changed is the
load, which before was one record to the gateway, one request to init
and a `CELL_START`. Apple M5 Max, macOS 27.2, the Garden image (Linux
7.3.3) under Virtualization.framework with nested virtualization, 4 KiB
host pages, the memory display, every boot on a clone of the store. Main
at 15a8059 and this change were built in two checkouts and booted turn
and turn about, four turns: a boot of the compositor and the gateway,
then four loads of a client through `garden load`, each to its DONE.

| Load | Main | This change |
|---|---|---|
| the first of a boot, `apps/clicker` | 5,871 to 6,215 µs | 9,536 to 9,923 µs |
| the second, `apps/list`, into a slot never used | 5,852 to 6,312 µs | 6,119 to 6,387 µs |
| `apps/typer` into the slot the clicker left | 27,001 to 31,875 µs | 29,618 to 40,091 µs |
| `apps/typer` again, an image loaded before | 12,769 to 15,351 µs | 8,385 to 11,904 µs |
| the boot to the gateway's first pong | 317 to 345 ms | 303 to 320 ms |

By pieces on this change, one boot each: a push of a 107 KiB image the
cache does not hold 3.6 to 4.1 ms, the first push of a boot 5.9 to
7.4 ms, a push of an image it holds 2.6 to 4.9 ms; a start by hash on a
hit 3.8 to 4.2 ms. A collection that deletes 96 of 100 images of 107 KiB
and compacts took 11.9, 24.7 and 25.5 ms; one that deletes 2, 5.2 ms.

The first load of a boot pays about 3.5 ms once: init opens its store
and maps the gateway's transfer object, the gateway makes that object,
and both touch their megabyte buffers for the first time. After that a
load of a new image is within noise of main's, and a load of an image
loaded before is faster, since init keeps one Memory object per hash for
the run where each load made a new one. The first cut of this change
committed the store after every push and every pin; `sv` flushes a
commit at its tick under its one lock, and a start that followed met
it: the first load of a boot took 24.5 to 27.3 ms and the others spread
to 25 ms. The cache now commits at a collection and at a halt only,
which is what the table measures. A load into a slot a cell just left
costs 27 to 40 ms on both, which is the slot's VM torn down and made
again and no part of this change.

After the review's fixes (the entry's bytes hashed when an image object
is filled from them, image objects of one megabyte in a pool of 16 that
is reused, the pin written before the start), three more turns, with
another build running on the machine: the first load of a boot 10,837 to
11,326 µs against main's 6,322 to 14,172; the second 7,362 to 11,331
against 7,591 to 15,247; an image loaded before 7,066 to 12,278 against
9,111 to 14,257. The first load's one-time cost is about a millisecond
more than above, the megabyte object in place of one of the image's
size; the rest is inside what the machine's state moved main by.

After the second review round (a start pins nothing; a collection at the
cap runs only when something may have become garbage), three boots: the
first load of a boot 10,193 to 11,730 µs, a start by hash on a hit
2,730 µs where it took 3.8 to 4.2 ms with the pin's write. A collection
at the cap, with 31 images of a megabyte in a 64 MiB store, takes 83 to
87 ms to delete one and compact.
