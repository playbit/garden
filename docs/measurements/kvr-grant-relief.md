# 2026-12-16, K4 direct grant relief and idle work

[Design](../kvr.md#release-a-conflicting-grant) · [Catalog regression](../../tests/kvrcatalog.c)

Shared Apple M5 Max, macOS 27.2, 16 KiB host pages, Garden Linux 7.3.3
with 4 KiB pages, four vCPUs, 2 GiB, EL0 processes without nesting.
Disposable stores. Compare `92533812` including explicit receive demand
with the grant change.

## Last release to progress

A local first cell drove the production G replicator over a Channel.
The peer held READ and SNAPSHOT on a committed one-row tree. It
answered OPEN with HAVE and verified refusal and OVER, dropped READ,
then opened and closed a different visible Space 32 times. No cell
exited. The first cell sent nothing more until the replicator spoke.

Timing began just before dropping the final grant, or dropping RECV
to discard the queued grant. For delayed delivery the receiver first
took the queued attachment and held it, then dropped it. The first
frame was OPEN on a leader or CHANGED on a follower. The peer served a
second row, waited for OVER and checked both committed rows by snapshot.

| Final grant | Leader, µs to OPEN | Follower, µs to CHANGED |
|---|---|---|
| Held by the live app | 126, 128, 130 | 231, 148, 128 |
| Discarded in the queue | 203, 94, 133 | 99, 141, 105 |
| Delivered and held | 116, 98, 243 | 109, 161, 105 |

Across 18 fresh boots the median was 128 µs (94–243) to first frame
and 1,116.5 µs (785–3,887) through OVER. The raw cell recorded zero
additional vCPU exits during unrelated churn and during separate 300 ms
idle intervals while blocked and after convergence. In two further boots
a grant reacquired while the reader was paused kept the pull blocked.
Releasing it again led to OPEN in 104 µs and CHANGED in 105 µs.
On the unchanged image a live leader and a follower with a queued grant
still had no retry after 1,200 ms at zero holds.

The timing fixture was local. The maintained catalog test exercises
the queued follower, including reacquisition and an unrelated release.
Run after building with

```sh
./run.sh incognito=1 first=1 _build/apps/replicator.g.bin _build/tests/kvrcatalog.bin
```

## Memory

| Compiled size in bytes | Before | After |
|---|---:|---:|
| Volatile host state per Space | 144 | 144 |
| G Store | 176 | 176 |
| G main frame | 88,288 | 86,816 |
| G owner reader | 416 | 416 |

The store object's `ostore_host_record_size` gives the first row.
Clang record layouts for the generated replicator C give the other
three. The 32-bit wait tag fits beside two narrowed counters bounded
at four groups and six reserved nodes. There is one 32-bit role
generation and 64 bytes of temporary bits per inspection of up to
512 rows. The on-disk layout is unchanged. Discovery shares the hint
send site for a new root and a released grant.

## Paired checks

Six pairs alternated which image ran first. Each fresh Hello boot ran
one million synchronous NOPs and one million NOPs batched 1,000 at a time.
Each catalog boot used the unchanged catalog driver with its matching
replicator and timed the same 21 commits at each size. The table gives
medians and ranges across boots, using the median within each catalog
boot. Separate initial build checks measured 1,802 / 7 ns before and
2,181 / 8 ns after, outside the pairs.

| Workload | Before | After |
|---|---:|---:|
| Hello synchronous, ns | 1,274 (1,160–1,378) | 1,258.5 (1,185–1,344) |
| Hello batched, ns | 6.5 (5–8) | 6.5 (5–7) |
| Commit to CHANGED, 46 visible Spaces, µs | 230.48 (200.88–286.58) | 235.19 (189.46–256.96) |
| Same with 4,096 private Spaces added, µs | 297.85 (231.63–344.58) | 285.02 (188.75–358.46) |

All pairs completed. The spreads overlap. These checks establish the
cost on a shared machine and do not establish a speedup.
