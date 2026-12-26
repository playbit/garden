# 2026-12-25, Ten filesystem sessions

[Garden VM on the M5 Max](README.md#november-2026-mac-setups), 2 GiB and
four vCPUs, EL0 cells. The Mac also ran other builds, at a load of 14 to
22. Main is 64a0c495d and the branch is b546e3cd4, with the same compiler,
runtime and kernel, apart from the table of channel records measured below.

**The service's calls need 37 data stacks, down from 45.** The compiler's
report for `sys.fs.main`, of the 64 in a cell:

| | Main, 8 sessions | Branch, 10 sessions |
|---|---:|---:|
| Calls | 45 | 37 |
| Browser reader and transfer worker | 10 | 10 |
| Sessions | 8 | 10 |
| Total | 63 | 57 |

`sys.fs.peer.main` needs one more in each column.

**A cell has 80 channel records, up from 68.** By count of the source, ten
sessions hold at most 78. `tests.fs_records` brings most of that at once:
every session waits for a held transfer, then a fault arrives for each
installed inbox and an attachment on both roots. An instrumented build
reached 74, and a variant with a transfer's reply timed into the burst 77.
With 68 records the service ended in 17 of 20 boots, and with 80 in none
of 20. By the same count main's eight sessions could need 72. A lighter
form of the load reached 66 there and it lived.

**The larger table costs 1,440 bytes and no time that shows.** The bytes are
static data of each G program with coroutines. Round trips over 39
alternating boots of each, same source, at a load of 120 to 195:

| | 68 records, lowest and median | 80 records, lowest and median |
|---|---:|---:|
| `tests.ping_pong`, in one cell | 27.6 and 31.4 ns | 27.2 and 30.6 ns |
| `tests.ping`, two cells | 3,455 and 4,121 ns | 3,426 and 4,159 ns |

**A merge takes a little over half the time.** The last merge of
`fs_resolver`'s generated history, eight boots of each build, turn about:

| Conflicts | Main, median (range) | Branch, median (range) |
|---|---:|---:|
| Same digest | 44.6 µs (43.4 to 50.8) | 24.7 µs (23.8 to 25.7) |
| Distinct digests | 47.6 µs (44.7 to 53.1) | 26.0 µs (24.8 to 34.3) |

**A close is no slower.** Blocks of 64 saves of one small file on an
unencrypted mount, without `SYNC`, four boots of each build, turn about.
Median of 24 blocks, leaving out the first of each boot:

| | Main | Branch |
|---|---:|---:|
| No session waiting | 13.3 ms | 12.8 ms |
| Seven sessions asleep on another file | 13.0 ms | 12.6 ms |

The boots of one build differ by up to 2.3 ms, so this shows no gain.
With nine asleep, one boot of the branch gave 13.2 ms.

**A woken reader is as quick.** Its answer came 27 to 38 µs after the
writer's on main and 23 to 38 µs on the branch, medians of each boot with
seven waits. With nine it was 40 µs in one boot.

**Memory is unchanged.** The service's static data grew by 176 bytes to
23.1 MB, before the larger table, and its binary shrank by 11 KB.

`hello` on the branch: 1,306 ns a synchronous round trip and 7 ns a
batched operation. The ring is untouched.

`python3 -B tests/fs-wait.py --measure` repeats the close and wake times.
