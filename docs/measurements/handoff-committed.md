# 2026-12-11, handoff commit-event timing

The 50 ms COMMITTED check measures the time from a returned asynchronous commit
to the lender reading its completion. The flush is due after 10 ms. Its
device writes and syncs must finish before the supervisor can publish the
event and the lender can resume. In the 100 pairs with timestamps, four
boots on each build exceeded 50 ms. Seven of those eight had already spent
50 ms before the flush write returned. The eighth spent 49.05 ms up to that
point on the PR and read its event at 50.86 ms. [Handoff fixture](../../tests/handoff.c) · [Flush thread](../../bedrock/main.c)

## Unmodified fixture

Each pair ran `./run.sh incognito=1 _build/tests/handoff.bin` in two fresh
VMs, one at a time, alternating main-first and PR-first pairs. The host was
an Apple M5 Max on macOS 27.2 (26B123) with 16 KiB pages. Each EL0 guest
ran Garden Linux 7.3.3 with 4 KiB pages, four vCPUs, 2 GiB RAM, an
in-memory display and a disposable store. The runner and kernel matched
within each comparison.

The original main (`3f70a315`) and PR (`58664780`) each passed all 40
boots. Median COMMITTED latency was 19 ms on both. The current comparison
used main `8bb9de29` and the merged PR `b4a6b7cc`. It comprised 80 pairs
before the timing builds and a separate 80 pairs afterwards. The fixture
prints whole milliseconds on success and only the failure message for a miss.
A miss therefore counts as at least 50 ms in the stock distribution.

| Image | Boots | COMMITTED checks reached | COMMITTED misses | Median (ms) | 95th percentile (ms) | Other fixture failures |
|---|---:|---:|---:|---:|---:|---:|
| Main | 160 | 160 | 4 | 19 | 37 | 0 |
| PR | 160 | 159 | 7 | 19 | 48 | 1 |

On one PR boot, the lender reported the borrower's answer (A) before the
parent received COMMITTED (C). The fixture exited before comparing elapsed
time. Of the 159 pairs that reached the numeric assertion on both sides,
two missed on both, two missed only on main, and five missed only on the PR.
All remaining boots passed the full fixture with 3,008 handoffs. Outcomes
come from the guest's output and init's exit record because the VM process
can exit successfully after a guest test fails.

## Where the time went

A separate diagnostic build of each image recorded the guest virtual counter
at entry to and return from `store_flush_write`, then immediately after
`flush_ended` published generation 2. The lender retained the start and
elapsed time of its existing measurement. The fixture printed these values
after capturing the result, and the supervisor printed its counters at
shutdown. The 50 ms assertion, storage operations and event-recall mechanism
were the same. There was no injected delay.

| 100 boots per build | Main median / p95 (ms) | PR median / p95 (ms) |
|---|---:|---:|
| From the lender's start to the flush write | 10.077 / 11.773 | 10.077 / 13.879 |
| Inside the flush write, including time waiting | 9.058 / 28.618 | 9.080 / 24.274 |
| From the flush write's return through event publication | 0.018 / 0.035 | 0.019 / 0.046 |
| From publication completing to the lender observing COMMITTED | 0.043 / 0.757 | 0.046 / 1.532 |
| End to end | 19.182 / 40.687 | 19.233 / 38.439 |

The slowest main observation took 91.95 ms, including 76.10 ms inside the
flush write. The slowest PR observation took 79.07 ms, including 53.85 ms
inside that write. All eight COMMITTED misses recorded the two expected
event recalls. In all eight, the parent accepted the commit note as the next
message after the borrower started its 100 ms spin. Two additional main boots passed COMMITTED and missed
the later, independent WAIT-deadline assertion.

To check the ordering failure separately, a diagnostic control held the
flush thread for 120 ms outside the supervisor lock immediately before
the generation-2 write. The borrower spins for 100 ms. The parent then
received A first in all three boots per build, matching the stock
failure's message and single event recall. This establishes that delayed
flush completion is sufficient to produce that outcome on either branch.
The uninstrumented ordering failure has no flush timestamps.

The measurements support keeping the current handoff implementation and
50 ms threshold. They identify flush timing as the largest part of the
observed tail. These counts do not rule out small differences in rare-event rates. The
original missed boot had no stage timestamps, so its individual cause remains
unknown.

## Hello on the merged images

Five pairs on the same machine ran one million synchronous NOPs followed by
one million NOPs batched 1,000 per doorbell. Median sync cost was 1,645 ns
on main and 1,649 ns on the PR. Median batch cost was 8 ns on both. The
kernel SHA-256 prefix was `bb03cd07e0da`, the runner was `7168681d471c`
and the two initramfs images were `5bd8713da55e` and `a9ff47de4dbe`.

| Pair | Main sync (ns/op) | PR sync (ns/op) | Main batched (ns/op) | PR batched (ns/op) |
|---|---:|---:|---:|---:|
| 1 | 2,279 | 2,597 | 14 | 13 |
| 2 | 2,036 | 2,060 | 9 | 11 |
| 3 | 1,645 | 1,649 | 8 | 8 |
| 4 | 1,553 | 1,573 | 8 | 8 |
| 5 | 1,543 | 1,518 | 8 | 7 |
