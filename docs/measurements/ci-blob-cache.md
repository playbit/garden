# 2026-12-02, shared CI package cache

Two Garden GitHub Actions runners on pbmini2 share an APFS volume on a Mac
mini M4 Pro (Mac16,11), macOS 27.2, Darwin 27.2.0, 16 KiB host pages. These
are native build steps. Each fetch verifies the pin and installs the archive
in a fresh workspace path.

| Archive | Bytes | Empty cache | Warm cache |
|---|---:|---:|---:|
| Linux | 1,552,168 | 0.173 s | 0.044 s |
| Dawn | 2,876,924 | 0.217 s | 0.044 s |
| Release LLVM | 28,057,052 | 0.662 s | 0.056 s |
| All three, serial | 32,486,144 | 1.051 s | 0.144 s |

The first pass downloaded three archives. The second used the same disk
cache and fresh destinations, rehashed the three archives and cloned them
on APFS. Times include starting the helper. The total is the sum before
rounding, for one cold/warm pair. [Actions job](https://github.com/playbit/garden/actions/runs/46956325794/job/143731562556)

A separate empty cache exercised a simultaneous request for the Linux
archive. Both runner slots checked out the code and waited at a barrier.
Slot 1 downloaded and published the archive. Slot 2 waited and got a cache
hit. Both independently verified the 1,552,168-byte result against the pin.
Elapsed times were 0.208 s and 0.192 s respectively.
[Slot 1](https://github.com/playbit/garden/actions/runs/46956325794/job/143731562556) · [Slot 2](https://github.com/playbit/garden/actions/runs/46956325794/job/143731560548)

A second job timed the actual package rules in two clean checkouts.
`gmake -j3` prepared the Linux Image and gen_init_cpio and unpacked Dawn
and LLVM. It took **1.924 s cold** with three downloads, and **1.238 s
warm** with three hits (0.686 s saved, 36%). Checkout and job startup were
outside the timer. The normal Tests workflow runs host tests and does not
build these package targets. [Package preparation job](https://github.com/playbit/garden/actions/runs/46956530631/job/143732305980)
