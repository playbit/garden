# 2026-12-25, the flag behind `sim=` on a Pi 5, one NOP on the ordinary path

The Pi's half of [the Mac's entry](sim-clock.md): `tests/hello` on boots
without `sim=`, before and after.

Raspberry Pi 5 Model B Rev 1.0, 8 GB, Active Cooler, Garden Linux
7.3.10-garden-pi5 with 4 KiB pages, on hardware, no nesting, no display.
Before is `3ef36c13c`, after is `ce462efd1`. In one boot a small PID 1 ran the
two unmodified Bedrocks in turn, each as PID 1 of its own namespaces, with the
same `hello.bin` and a RAM store. The kernel had `CONFIG_PID_NS` for that.
Eight pairs, the order turned each time, none left out.

| ns per operation | Before, median (range) | After, median (range) |
|---|---:|---:|
| Synchronous | 3,000 (2,993 to 3,006) | 3,065 (3,061 to 3,079) |
| Batched, 1,000 a doorbell | 21 (21 to 21) | 21 (21 to 21) |

A synchronous call is 2 % slower and the ranges do not overlap. The Mac shows
no such difference.

## Checks or layout

A second boot ran six builds four times each, in a turning order. The last six
runs, one of each build, were all slower, so every value is given.

| Build | Synchronous, ns |
|---|---|
| Before | 2,996, 3,003, 2,989, 3,274 |
| Before, code moved by 1,704 bytes | 3,036, 3,034, 3,034, 3,355 |
| Before, code moved by 19,104 bytes | 2,997, 2,991, 2,994, 3,295 |
| After, the flag a constant `false` | 3,020, 3,016, 3,015, 3,124 |
| After, linked in the reverse order | 3,051, 3,056, 3,055, 3,356 |
| After | 3,070, 3,075, 3,073, 3,373 |

Where the code lies moves the same source by 20 to 40 ns. Both builds with the
tests of the flag are still slower than all four without, by at least 15 ns in
the first three rounds. So layout explains a part of the 65 ns, and the tests
or what the compiler made around them the rest. How much is each was not
separated further.
