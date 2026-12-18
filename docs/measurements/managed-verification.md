# 2026-12-17, peer progress during managed image checks

A second cell completed at least 100 synchronous NOPs during 71 of 72
managed 2 MiB checks after the change. It did so during none of 72
before. The 4 MiB check uses the same verifier as
[boot publication](executable-publication.md).

Apple M5 Max, macOS 27.2, 16 KiB host pages. Garden Linux 7.3.3,
4 KiB guest pages, four vCPUs, 2 GiB, EL0 without nesting. Compare
`4463e92c` with `08fd1535`. Other builds and guest tests shared the Mac.
Elapsed times include descheduling. There is no scheduling guarantee.

## Peer work

In a disposable copy of [publication.c](https://github.com/playbit/garden/blob/81a7dba5ceb3a9a2ef50b3deb284de667f0b9ad9/tests/publication.c),
fork a peer from init after reading the boot messages. Pass one byte,
no capabilities. The peer consumes its entry event and runs Hello's
million synchronous NOPs. Sample `cell_ticks()` before each group of
100 and at the end. Print samples only after the loop.

Build one frozen test image and its correct digest as in the fixture.
Call `PROGRAM_IMAGE` with that backing 24 times. Read the same counter
immediately before and after each call. Drop each returned Image before
the next call so every check hashes all the bytes. Wait for the peer.
Count a group only if both sample times are strictly inside a single
call. All sample series bracketed their 24 calls. Divide ticks by 24
for microseconds.

Run three sets of fresh incognito boots in order, 2 MiB before, 2 MiB
after and 4 MiB after. Each row gives 72 calls, median and range.

| Image | Calls with a complete group | Groups per call | Call time, µs |
|---|---:|---:|---:|
| 2 MiB before | 0 | 0 (0–0) | 1,011 (737–1,583) |
| 2 MiB after | 71 | 5 (0–13) | 1,000 (751–4,108) |
| 4 MiB after | 60 | 10 (0–342) | 1,525 (1,460–52,202) |

## Ordinary doorbells

Alternate five pairs of `./run.sh incognito=1 _build/tests/hello.bin`.
Each boot measures one million synchronous NOPs and one million
batched NOPs. All ten greeted and exited zero.

| Build | Synchronous ns per NOP | Batched ns per NOP |
|---|---|---|
| Before | 4,968, 2,294, 2,185, 1,695, 1,896 | 7, 7, 8, 12, 8 |
| After | 1,827, 1,778, 1,971, 1,725, 1,617 | 9, 8, 8, 7, 8 |

Medians were 2,185 and 1,778 ns synchronous, 8 ns batched in both
builds. The spread under load precludes a speed claim for ordinary calls.
