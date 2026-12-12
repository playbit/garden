# Desktop source sharing, 2026-12-11

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages. Two offscreen
2 GiB Virtualization.framework guests running Garden Linux 7.3.3, 4 KiB
pages, EL0 cells, no nesting. Compare b759f212 with the sharing changes
on that tree. Single runs on a shared Mac. Times include the recipient's
verification and store work and vary with host load.

## Memory

| Source | b759f212 | With desktop closures |
|---|---:|---:|
| ELF BSS, bytes | 213,590,304 | 212,433,440 |
| Static peer + closure within BSS, bytes | 1,165,156 | 7,992 |
| Graph workspace within BSS, bytes | 207,618,048 | 207,618,048 |
| Startup memory held, MiB | 206.0 | 204.0 |

Use `llvm-size` and `llvm-nm --print-size --radix=d` on
`_build/elf_app/apps/source.elf` and `garden cells` on the guest.
The cell's initial RAM is rounded in 2 MiB blocks. A local walk reuses
graph memory. Across peer frames each side holds 36 bytes per object,
and the recipient holds four bytes plus its largest missing object.
For the 10,691-object offer these requests were 384,876 and 24,438 bytes.
Memory objects below 2 MiB use 64 KiB units. Pausing before relaying WANT
to the author, both cells showed 204.4 MiB held. Cancelling returned
the recipient to 204.0 MiB. Pong needs one unit per inventory and one
for the incoming record. A full 16,384-entry inventory takes nine units.

## Transfer

Run [Pong and the desktop fixture](../running.md#share-a-program-between-two-gardens).
For wire counts, relay the two peer sockets, counting all escaped bytes
including delimiters. The desktop measurement cut 16 bytes into PACK 125.
The regression test cuts in PACK 2 like Pong. The byte counts exclude
the local origin's blob traffic. Elapsed time comes from `src status`.

| Transfer | Objects received | Encoded bytes | To recipient / to author, bytes | ms |
|---|---:|---:|---:|---:|
| Cold Pong, b759f212 | 10 | 776 | 1,255 / 63 | 46.1 |
| Cold Pong, desktop capacity | 10 | 776 | 1,255 / 63 | 49.7 |
| Gallery, interrupted | 1,550 | 497,922 | 605,765 / 387 | 1,576 |
| Gallery, resume after collection and reboot | 1,054 | 454,902 | 557,428 / 388 | 1,703 |
| Home, empty source cache | 5,672 | 2,077,123 | 2,319,854 / 769 | 5,094 |
| Gallery after Home | 344 | 158,600 | 257,277 / 390 | 534 |
| System after both | 4,675 | 2,110,775 | 2,534,622 / 1,402 | 5,835 |

At b759f212 neither Gallery nor Home could be published. To isolate
framing cost, an intermediate build with desktop capacity and the original
four-record flush sent Home in 1,475 PACKs, 2,333,321 / 769 wire bytes
in 14,436 ms. Filling frames above one inventory batch took 514 PACKs.
A frame that updates the cache can require a disk sync.

The supervisor references Home, GPU, clipboard, filesystem, Gallery,
AP, QUIC, vault and compositor. Those nine programs with the supervisor
reached 9,667 objects and 3,701,416 bytes. Adding 512 reachable functions
with comments raised that to 10,691 objects and 4,346,498 bytes.
The test uses the stock asset catalog, excluding the LLM's separate
model. It checks the source closure and builds the supervisor. Staging
the entire desktop still requires addressing the separate 1 MiB program
limit in the [boot slots](../source.md#9-the-binary-cache-boot-and-the-way-back).

## Boot by hash

To exercise actual boot at this scale while keeping the binaries small,
I also used the G4 fixture with 13 extra namespaces. Each had 400
parameterless functions returning distinct integers, each preceded by a
720-character comment, and one function calling all 400. The child called
all 13 before reporting readiness. A fresh recipient fetched 10,432
objects, 4,585,446 encoded bytes, in 13,406 ms. The peer port counted
5,031,484 bytes in and 1,364 out. The child ran and the system reached
ready twice, the second boot with the publisher stopped, networking off
and the build port disabled.
