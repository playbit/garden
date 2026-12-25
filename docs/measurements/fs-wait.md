# 2026-12-25, Waiting for a file revision, close and wake times

Garden VM with 2 GiB and four vCPUs on a Mac mini, Apple M4 Pro, macOS
27.0.1, [EL0 cells](README.md#november-2026-mac-setups). The Mac also ran
other builds. All closes here are without `SYNC`, on an unencrypted
mount. An encrypted mount also checks membership with the vault for each
woken session. That cost is not measured here.

**A close with nobody waiting costs what it did.** 256 saves of one small
file per boot, four boots of each build, turn about, on a fresh disk.
Median of each boot:

| Build | Boot 1 | Boot 2 | Boot 3 | Boot 4 |
|---|---:|---:|---:|---:|
| f314189d0, before | 7,973 µs | 7,725 µs | 7,842 µs | 7,458 µs |
| 7004f530b, with `std.fs.wait` | 7,786 µs | 8,023 µs | 7,890 µs | 7,370 µs |

**Seven sleeping waits add nothing visible to a close.** Blocks of 64
saves alternate between no wait and seven waits on another file, which
each save wakes to compare. A close costs more in the second block of a
pair as the store fills, so compare like with like. Medians after the first two
pairs, from one boot:

| Position in the pair | No wait | Seven waits |
|---|---|---|
| First | 10,619, 11,010, 11,543 µs | 10,955, 11,045 µs |
| Second | 12,920, 13,385 µs | 12,755, 13,351, 13,321 µs |

**A woken reader has its answer 25 µs after the writer.** From the
writer's reply to the reply of each of seven waits, over seven saves in
each of two boots: medians 25 and 28 µs, 90th percentiles 42 and 44 µs.

**A sleeping wait does no work.** With seven waits asleep Bedrock ended
the instance as deadlocked. It does so only when every cell waits and
neither a message nor a timer is due.

**Capacity is unchanged.** A session needs one data stack, idle or
waiting. By the compiler's count the peak stays at 63 of 64 with all eight sessions
open. One wait holds one of the eight.

`python3 -B tests/fs-wait.py --measure` repeats the results for seven
waits, the woken reader and the sleeping wait.
