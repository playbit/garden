# 2026-12-25, Ten filesystem sessions

[Garden VM on the M5 Max](README.md#november-2026-mac-setups), 2 GiB and
four vCPUs, EL0 cells. The Mac also ran other builds, at a load of 14 to
22. Main is 64a0c495d and the branch is b546e3cd4, with the same compiler,
runtime and kernel.

**The service's calls need 37 data stacks, down from 45.** The compiler's
report for `sys.fs.main`, of the 64 in a cell:

| | Main, 8 sessions | Branch, 10 sessions |
|---|---:|---:|
| Calls | 45 | 37 |
| Browser reader and transfer worker | 10 | 10 |
| Sessions | 8 | 10 |
| Total | 63 | 57 |

`sys.fs.peer.main` needs one more in each column.

**Channel records are now the nearer limit.** By count of the source, ten
sessions hold at most 67 of the cell's 68. An instrumented build of the
encrypted mount, with every session waiting while the vault answered,
reached 43. The worst case needs a transfer, an attachment and every
installed inbox at the same moment, and was not reached.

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
23.1 MB and its binary shrank by 11 KB.

`hello` on the branch: 1,306 ns a synchronous round trip and 7 ns a
batched operation. The ring is untouched.

`python3 -B tests/fs-wait.py --measure` repeats the close and wake times.
