# 2026-11-28, the web host: tests/hello under vzrun before and after, and in a browser tab

The web host (docs/web.md) changed three things on paths this directory
watches. A port may be a vsock stream where no console port exists
(sv/port.c). The GPU ring's pages may be exported through `/dev/kwshm`
where the kernel has it (sv/gpu.c). And every binary carries a word for
what its code needs of the CPU, which `sv` reads at each start
(cell/sys.h, `SYS_BINARY_ISA`). Under vzrun neither of the first two is
taken, and the third is one read a start. This entry has `tests/hello`
under vzrun before and after, and what the same test reads in a browser
tab, by which clock.

## Under vzrun

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages. The Garden guest
ran Linux 7.3.3 with 4 KiB pages, four CPUs and 2,048 MiB under
Virtualization.framework, EL0 cells, nesting disabled, every boot with
`incognito=1`. Before is main at 65c4c2b3; after is this change at
2d7d1eb3. Each was built whole and kept as a set of kernel, initramfs
and `hello.bin`: the kernel is the same bytes in both, the binaries are
10,916 and 10,920 bytes, the word's four. One runner, this change's,
booted both. One sitting, 64 boots in two sets of 16 pairs, the order of
each pair by a coin.

The Mac was not quiet. Other sessions compiled through the first set and
one booted `tests/hello` of its own; its load average was 8 to 13 then,
and 5.6 to 7.6 through the second set. About one boot in three read 2 to
16 µs high, in either arm.

The synchronous round trip, µs:

| Set | Before: median, mean, range | After: median, mean, range | After less before, by pair |
|---|---|---|---|
| 1 | 23.128, 26.065, 21.914 to 38.675 | 23.178, 25.364, 21.798 to 37.453 | median -0.032, 8 above zero and 8 below |
| 2 | 22.085, 24.212, 21.627 to 38.276 | 22.796, 24.902, 21.458 to 35.630 | median +0.038, 8 above and 8 below |
| both | 22.770, 25.138 | 23.050, 25.133 | median +0.038, mean -0.005, 16 above and 16 below |

A batched op: 28 and 27 ns in the first set, before and after, 27 and
26.5 in the second (medians; 25 to 57 before, 25 to 46 after but for one
boot of 139).

What to take from it: the pairs do not tell the two apart, sixteen each
way, and the means over 32 boots are 5 ns apart. With a third of the
boots disturbed, the sitting would not show a difference much under a
microsecond; docs/measurements/huge-pages-off.md is a quieter sitting of
main's ring and stays the row of "Current numbers".

## In a browser tab

The same `hello`, built for the web target, in a headless Chromium 149
on the same Mac, the kernel and the cell on one thread of the tab
(unkernel 30d35d0, one CPU, 2,048 MiB). Three runs.

The guest's counter there counts instructions and not time, so the
figure `hello` prints from the cell's counter is the same every run, 699
ns a round trip and 135 ns an op, and says nothing of speed. The figures
below are the ones `hello` prints beside them from `sv`'s two `CLOCK`
calls, which is the browser host's clock:

| | Three runs |
|---|---|
| a synchronous round trip | 8.82, 8.97 and 9.53 µs |
| a batched op | 108, 109 and 121 ns |

A round trip there is a system call into a kernel that is WebAssembly
on the same thread, and reads under half of vzrun's. A batched op is
emulated aarch64 and reads four times vzrun's.

## Not measured

The GPU ring's round trip on either host in this sitting: `tests/gpuring`
passes on both, and its own figures in the tab are by the instruction
counter. Fault handling in the tab against vzrun's. The Raspberry Pi.
A visible browser window, Safari and Firefox.
