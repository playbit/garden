# 2026-12-31, the output of a program whose slot was reused

[Usual M5 Max Garden VM](README.md#the-usual-machine), Mac17,7,
macOS 27.2 (Darwin 27.2.0), 16 KiB host pages, Linux 7.3.3 with
4 KiB pages, four vCPUs, 2,048 MiB, EL0 without nesting. Other builds ran
on the Mac, with a load average of 25 to 55. Main is `441e68560`. Both
builds ran the same programs, and the boots alternated.

[The test](../../tests/last-output.py) connects several clients to one
agent port. Each starts a program with a watch, waits for `COMPLETED`,
reads the log and starts the next. The programs are `tests.ping`, which
spawns a child, and `tests.panic`, which faults. Both end within
milliseconds. Two runs of main and three of the change:

| Clients × programs | Lost, main | Lost, after |
|---|---:|---:|
| 3 × 40 | 17, 21 of 120 | 0, 0, 0 |
| 8 × 40 | 80, 104 of 320 | 0, 0, 0 |
| 16 × 40 | 215, 208 of 640 | 0, 0, 0 |
| 16 read only after 4 × 40 others | 58, 45 of 176 | 0, 0, 0 |

After 100 programs whose clients never read, half of them gone before the
program ended, both builds had the 34 slots they had before. Main still
had 1 of the outputs, the change 33: 32 in the table and one in its slot.

## Cost

The table adds 278,528 bytes to Bedrock's static data, 12,073,040 →
12,351,568. The room counts them as promised. The boot line still finds
room for 1,924 cells.

A start into a used slot copies the last log, 8.7 KB at most. Six
alternating pairs of 1,000 starts of `tests.panic` through the port, each
boot's median. The spread between boots is larger than any difference.

| | Main | After |
|---|---:|---:|
| `START` to `DONE`, median of six | 284 µs | 291 µs |
| Range | 210–327 µs | 221–323 µs |

## `tests/hello`

Twelve alternating pairs, main first in six. The doorbell path is
unchanged.

| | Main | After |
|---|---:|---:|
| Synchronous, median | 1,215 ns | 1,210.5 ns |
| Range | 1,174–1,421 ns | 1,169–1,359 ns |
| Batched, median | 6 ns | 6 ns |
