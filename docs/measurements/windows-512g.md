# 2026-11-15, the window regions at 512 GiB (PR 203, step 2): a first map, a block's first access, tests/hello against main

The window region, where a cell's mapped Memory objects appear, was at
2 GiB of the guest-physical addresses, and the space windows, where the
blocks of its spaces appear, at 4 GiB: both right above a cell's 1 GiB
of RAM. With this change they are at 512 GiB and 516 GiB, the second
half of the 40 bits, so that RAM has the first half to grow into
(cell/sys.h, `SYS_WINDOW_IPA`, `SYS_SPACE_WINDOW_IPA`). The window region
keeps its identity mapping, through level-0 entry 1 of the cell's low
half and one more constant level-1 table (cell/mmu.S, `cell_l1_window`),
which is 4,096 bytes more in every image, a page a start writes with
the rest: docs/measurements/ram-end.md has the images' sizes and a cell
that waits, for the PR whole.
Sizes, counts and memslot ids are what they were. This entry has what
the higher addresses cost a map, a block's first access and the ring,
which should be nothing: the host's stage-2 walk is as deep at 512 GiB
as at 2.

It is also the first run of a cell with memory that high. KVM's default
for a VM is 40 bits of guest-physical addresses, which `sv` takes
(Linux 7.3.3, arch/arm64/kvm/mmu.c:927-933), and under the Mac's nested
virtualization a memslot at 512 GiB and one at 516 GiB map and run as
the ones at 2 and 4 GiB did.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework; every boot with `incognito=1`. Main at 9acc220
and this change on it, with step 1 of the same PR
(docs/measurements/stacks-2g.md). `sv` and the images both changed, so
main's initramfs and images were copied aside before the change and
booted by hand with `run.sh`'s line, turn and turn about with this
change's. Three rounds of `tests.mapbench`, `tests/ping` with
`tests/pong` and `tests/evict`, then `tests/hello` four times each,
strictly alternating. Other sessions' VMs ran on the Mac throughout:
the load average was 4.9 to 8.7. A range is over boots.

| | main | this change |
|---|---|---|
| the first map of a Memory object of 4 KiB (`tests.mapbench`) | 49.7 to 56.0 µs | 50.1 to 60.7 µs |
| of 64 KiB | 46.8 to 52.6 µs | 46.9 to 51.0 µs |
| of 1 MiB | 77.8 to 88.8 µs | 78.2 to 84.2 µs |
| of 4 MiB | 177 to 199 µs | 178 to 192 µs |
| a map again, of a handle mapped before | 0.46 to 0.58 ns | 0.47 ns |
| a cell's first access to its heap, under the lock (`tests/hello`, four boots) | 1,801 to 1,847 µs | 1,834 to 1,868 µs |
| the same in `tests.mapbench`, three boots | 1,804 to 2,028 µs | 1,815 to 2,156 µs |
| a first access in `tests/evict`, the mean of 8,801 | 187 to 211 µs | 188 to 204 µs |
| `tests/ping`, 1,000 round trips standing | 110 to 127 µs each | 109 to 129 µs each |
| the same batched, the hand-off | 63.3 to 64.3 µs each | 62.3 to 64.5 µs each |
| `tests/hello`, synchronous round trip, four boots | 30,985 to 31,946 ns | 30,905 to 32,031 ns |
| the same in the four alternating pairs, this change less main | | +85, +49, -478, -1,032 ns |
| `tests/hello`, batched | 33 to 35 ns an op | 33 to 34 ns an op |

- Nothing moved. Every row's ranges overlap, and the round trip's
  pairs differ by both signs.
- The heap's first access reads 30 µs more in `tests/hello`'s four
  boots and less in `tests.mapbench`'s median: inside the spread of
  either, and one access a cell's life.

## Not measured

- A calmer machine.
- A cell with many windows mapped at once beyond `tests/evict`'s 640.
