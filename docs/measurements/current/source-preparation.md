# Source preparation outside Garden

## Reading only what a program consults, M5 Max

Preparing Hello takes 2.7 ms and Home 336 ms in the guest, against 377 and
780 ms with the whole tree read. From start to binary, Hello takes 0.40 s and
not 0.81, and Home 2.5 s and not 3.0. A batch of all 381 programs takes about
as long as before. All binaries are the same.
[Dec 31, preparing a program from the files it consults](../demand-preparation.md)

The least VM is 112 MiB for an empty program, 152 for Hello and 248 for Home,
against 104, 328 and 360. The times stayed.
[Jan 1, tables that grow](../demand-preparation-memory.md)

## Stored source on an M5 Max

Hello reached 887 tokens and Home's session reached 797,487 of
2,367,471. Reading their containing files whole would cover 1,482
and 838,081 tokens respectively, before any additional scope lookups.
[Dec 31, stored source by program](../namespace-inputs.md)

With only the other files' declarations, each of the 718 files of `src/` reads
the same. Declarations are 301,326 of 2,452,458 tokens as full forms, and the
largest file is 156,514.
[Dec 31, what a file needs from the others](../source-declarations.md)

## M5 Max, a loaded Mac

Preparing source in G, a batch of one built Hello in 0.72 s and Home in 3.56 s
at the median, VM start included. The C importer took 4.62 s and 8.27 s in the
same pairs. All 367 programs took half the time or less with six jobs.
Both compilers were built by Clang there. Built by the native compiler, as they
are now, Hello took 0.88 s and Home 3.50 s, against 0.64 s and 2.08 s.
[Dec 29, source preparation in G](../g-source-preparation.md)

## What a batch repeats

Each definition is bound and written once in a batch. The page and objects
that every program links are now read in place, where 368 programs copied 243 MB
of them. Build time stayed the same. The records of `src/` still go to the
compiler cells 8.4 times over, since every program compiles from its own set.
[Dec 29, what a batch repeats](../batch-repeats.md)
