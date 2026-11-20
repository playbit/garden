# 2026-11-20, the M2 persistent heap in TTBR0, nested KVM round trip

Garden splits its 48-bit TTBR0 range into two 128 TiB halves. The heap base
is 0x0000_8000_0000_0000 and the space slots begin one TiB later. The EL1
cell runtime now uses one level-0 table, saving a 4 KiB table in the binary.
The EL0 backend can use the same absolute addresses in a Linux process.

The usual machine, Apple M5 Max (Mac17,7) on macOS 27.2, ran Garden Linux
7.3.3 under Virtualization.framework with 4 KiB Linux pages, four CPUs and
2,048 MiB. Four fresh boots alternated the old and new KVM hello binaries
with the same supervisor and stock kernel. Each value covers one million ops.

| Round | Old sync, µs | New sync, µs | Old batched, ns | New batched, ns |
|---|---:|---:|---:|---:|
| 1 | 29.651 | 30.390 | 34 | 38 |
| 2 | 30.438 | 32.300 | 37 | 33 |

The two synchronous samples rose by 0.74 and 1.86 µs. The batched samples
moved in opposite directions. Two pairs on a shared Mac do not establish a
performance change. The hello flat binary shrank from 53,588 to 49,492 bytes.
