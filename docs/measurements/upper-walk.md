# 2026-12-16, repeated parent reads in 7c publication

On merged main (`14c0fea3`), a discard beside a live fork checked
1,541 upper nodes in the publisher. Keeping the last verified
pointer per level cut that to five. Median publisher time fell from
22.19 to 8.50 ms.
The earlier DISCARD call fell from 29.38 to 9.14 ms. Each still
checks its own leaves. The decision, hold transfer, root switch and
v7 format stay the same.

Shared Apple M5 Max, macOS 27.2, 16 KiB host pages, Garden Linux
7.3.3, 4 KiB guest pages, EL0 without nesting, four vCPUs. Fresh
incognito boots, alternating order. Builds ran concurrently and host
load varied substantially. Times in ms unless marked. Parentheses
show the observed range. Other values are medians except where noted.
Hold and wait are maxima over boots. Hold measures the saver's
longest mutex interval through publication including entry.
Wait includes acquisitions overlapping
the save, clipped at entry. Wall times include descheduling.

## Discard before and during COMMIT

Use two cells and a 2 GiB guest. Fill blocks 1 through 1,023 with
one word per block (sparse) or per page (whole). Commit, pin block
17, discard the range and save with one coordination edit in block
zero. Check all tags and the old pin through SYNC. For the fork
variants a probe clones the committed tree and the writer changes
block zero in a separate commit before the discard. The peer keeps
a snapshot and publishes changes to its own Space until REVISION.

The first probe left the temporary clone unheld. The deletion
walk had already passed part of it. These rows are labelled
reclaiming. The missing 374 upper reads and one leaf read match
a deletion cursor past 187 blocks, including block zero. In a
separate series on the quieter host, keep a READ capability to
the clone and read its block 17 after SYNC. These rows are labelled
held. They check 1,025 leaf copies with and without reuse, including
the relative's old block zero. Compare within each series.

Admission measures the locked range check through recording the
discards. It precedes the timed COMMIT. Upper counts checked upper
copies during COMMIT. Publisher covers plan entry through cleanup
and notification. SYNC runs from commit admission through durability.
One edit gives no preparation break. No peer published during
preparation and the older flush could not finish there.

Main uses the merged mutex. Offer adds the four-edit handoff from
[#352](https://github.com/playbit/garden/pull/352) at `9ed6f856`.
Pilot was an earlier Offer series with the same lookup and no
explicit nonzero-place guard on a hit. Reuse matches both places,
the physical check and the hash in the current walk only.

| Discard | Boots | Admission | Upper | Publisher | Hold | Wait | SYNC |
|---|---:|---:|---:|---:|---:|---:|---:|
| Main sparse | 4 | 38.95 (35.9–47.05) | 3 | 13.77 (12.48–15.36) | 15.45 | 20.92 | 29.75 (25.07–31.3) |
| Main sparse + reuse | 4 | 11.39 (10.4–13.87) | 3 | 10.76 (8.99–15.26) | 15.32 | 21.1 | 26.16 (23.88–66) |
| Main reclaiming | 4 | 35.3 (33.72–38.93) | 1167 | 23.72 (22.95–26.78) | 26.89 | 26.94 | 51.46 (42.72–54.21) |
| Main reclaiming + reuse | 4 | 11.31 (9.95–12.11) | 5 | 11.86 (11.07–12.24) | 12.31 | 12.53 | 39.25 (36.61–42.28) |
| Offer sparse | 4 | 36.33 (32.06–46.9) | 3 | 10.71 (10.13–12.45) | 12.53 | 12.57 | 28.56 (20.2–31.53) |
| Offer sparse + reuse | 4 | 10.47 (9.99–13.21) | 3 | 10.73 (9.97–12.31) | 12.39 | 14.78 | 23.9 (19.9–38.74) |
| Offer reclaiming | 3 | 47.36 (40.81–49.9) | 1167 | 25.04 (22.46–30.19) | 30.27 | 32.2 | 55.35 (46.18–70.53) |
| Offer reclaiming + reuse | 3 | 15.19 (13.3–15.76) | 5 | 13.19 (13.13–15.11) | 15.2 | 20.54 | 48.36 (36.08–94.37) |
| Pilot sparse | 4 | 58.34 (36.36–86.06) | 3 | 11.96 (9.33–16.13) | 16.24 | 16.29 | 24.68 (22.04–53.32) |
| Pilot sparse + reuse | 4 | 15.48 (11.34–16.2) | 3 | 20.24 (16.42–21.14) | 21.27 | 25.03 | 34.99 (28.67–45.53) |
| Pilot reclaiming | 4 | 39.6 (31–40.74) | 1167 | 48.18 (27.69–58.88) | 58.96 | 59.2 | 73.23 (59.28–107.89) |
| Pilot reclaiming + reuse | 4 | 13.23 (11.59–18.76) | 5 | 18.32 (15.46–22.11) | 22.19 | 29.62 | 51.31 (33.25–62.31) |
| Pilot whole | 3 | 30.23 (29.64–39.04) | 3 | 2.17 (1.82–3.07) | 3.2 | 9.72 | 21.19 (13.74–27.46) |
| Pilot whole + reuse | 3 | 0.84 (0.74–0.9) | 3 | 1.98 (1.93–2.6) | 2.69 | 39.21 | 20.04 (16.39–40.67) |
| Pilot whole + words | 3 | 0.95 (0.88–1.04) | 3 | 0.17 (0.15–0.17) | 0.29 | 36.59 | 14.17 (11.63–15.34) |
| Main held | 4 | 29.38 (28.78–30.11) | 1541 | 22.19 (21.45–23.59) | 23.65 | 23.71 | 32.2 (29.9–34.08) |
| Main held + reuse | 4 | 9.14 (8.93–9.57) | 5 | 8.5 (8.2–9.03) | 9.09 | 9.15 | 18.34 (17.86–18.72) |
| Offer held | 4 | 29.56 (29.39–29.89) | 1541 | 22.28 (21.92–23.39) | 23.44 | 23.5 | 32.27 (31–33) |
| Offer held + reuse | 4 | 9.23 (8.74–9.83) | 5 | 7.92 (7.75–8.08) | 8.12 | 9.14 | 18.44 (17.21–18.75) |

With no fork, COMMIT already streams its upper path once. All
1,024 sparse leaf checks remain for the one-word case. The slower pilot publisher did
not repeat in the Offer series. Expect savings in DISCARD and on
repeated relative walks. Alternating different parents at the same
level can miss every time.

Words adds a separate prototype to reuse. For an unshared whole
extent it proposes retirement in eight bitmap words instead of
512 single pages. It also promotes aligned extents a word at a time.
It saved about 1.8 ms in the whole publisher. Keep it separate
until partial sharing, cancellation, pins and overlapping flushes
are qualified for that ownership change.

## What took time with all edits spilled?

The [handoff experiment](https://github.com/playbit/garden/pull/352)
saw 38% longer through SYNC in two dense pairs. Repeat with time
around whole-extent reads, page and block hashing, and the complete
break through reacquisition. Verify 523,777 payload pages each
time, zero in the publisher. Force the last residents out with a
temporary eviction hook before timing. Request an older flush for
an unrelated grow on entry. All twelve flushes finished before
preparation ended. The bare probe retains waiter registration,
releases and immediately competes. Offer waits for a slow winner
when contended. All break after one edit, then at the stated interval.
These probes use the handoff tree before parent reuse. Gap here is the median of
each save's longest interval through publication.

| Break | Boots | Read | Hash | Time away | Peers | Gap | Hold | Wait | Flush end | SYNC |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Bare 4 | 4 | 1017.77 | 1676.74 | 86.47 (71.74–154.19) | 553 | 876.95 | 144.48 | 905.38 | 926.15 | 2791.9 (2179.72–3513.1) |
| Offer 4 | 4 | 755.32 | 1114.79 | 749.25 (523.56–1156.54) | 4897.5 | 52.17 | 70.97 | 81.89 | 40.39 | 2746.72 (2099.77–3362.13) |
| Offer 16 | 4 | 810.14 | 1297.2 | 364.61 (327.96–473.86) | 2757.5 | 126.9 | 124.03 | 142.41 | 64.62 | 2485.85 (2335.45–2788.2) |

Paired SYNC differences at four were +43%, −7%, −35% and +2%.
In the +43% pair, the saver spent 1,060 ms more in breaks, 87 ms
more reading and 125 ms less hashing. It finished 1,015 ms later.
The peer published 6,662 times against 768. The flush write took
30 ms against 37 ms. In two idle-peer runs total time away with
offers was 0.90 and 1.42 ms. This isolates a real cost of losing
extra turns under load. The original pairs lack these timers, so
they cannot be attributed exactly. Read and hash time varied enough
to reverse the overall result. A sixteen-edit interval more than
doubled the median longest gap. Keep four.

After the local build finished, repeat the four-edit comparison,
then idle the peer after one commit. Run sixteen separately.
Finally compare two four-edit builds with a busy peer. One uses a
single store descriptor as usual. The other opens the same device
again read-only and uses that descriptor for all 512-page reads.
These last two images used the full guest app set. Each row uses
the same forced eviction before timing. Gap here is the maximum
across boots. Early counts older flushes completed in preparation.

| Lighter load | Boots | Read | Hash | Time away | Peers | Early | Flush end | Gap | Hold | Wait | SYNC |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Bare 4 | 4 | 258.04 (244.24–280.49) | 722.92 | 1.49 | 0 (0–0) | 0 | 999.04 | 1000.28 | 12.63 | 1000.55 | 999.05 (982.36–1012.41) |
| Offer 4 | 4 | 500.47 (463.68–747.03) | 729.87 | 33.9 | 176.5 (166–209) | 4 | 34.89 | 35.43 | 26.27 | 35.17 | 1300.86 (1236.16–1523.94) |
| Idle bare | 3 | 242.33 (237.55–276.92) | 720.52 | 1.45 | 0 (0–0) | 0 | 976.53 | 1002.5 | 11.45 | 1002.53 | 976.54 (969.89–1052.95) |
| Idle offer | 3 | 274.69 (172.4–289.29) | 724.59 | 0.99 | 1 (1–1) | 3 | 39.82 | 1016.4 | 29.17 | 44.96 | 1011.38 (919.94–1056.37) |
| Offer 16 | 3 | 376.7 (321.12–399.42) | 725.38 | 10.62 | 37 (33–146) | 3 | 74.76 | 86.61 | 60.63 | 73.51 | 1122.34 (1077.04–1146.68) |
| One open | 4 | 493.06 (475.56–691.36) | 730.47 | 35.12 | 188 (174–328) | 4 | 36.42 | 49.6 | 43.2 | 49.42 | 1276.94 (1254.51–1467.9) |
| Two opens | 4 | 484.72 (474.22–677.02) | 721.63 | 32.87 | 189.5 (178–236) | 4 | 31.81 | 34.94 | 23.43 | 32.75 | 1252.81 (1242.42–1439.77) |

The lighter four-edit run reproduced a 30% slowdown. Median time
in reads rose by 242 ms, time in breaks by 32 ms and hashing by
7 ms. The peer went from zero to 176.5 publications. The older
flush finished during preparation in all four offers and no bare
runs. With the peer idle the read penalty largely disappeared.

Separating the two read streams changed median read time from
493 to 485 ms. It did little to recover the 242 ms. Keep one open.
The remaining cost tracks an active writer. These wall clocks
cannot separate device queueing, cache effects and descheduling
within reads. Neither regime justifies delaying an earlier flush.

## Progress with independent writers

Fill 1,024 positions including block zero, refuse the 1,025th and
check the old snapshot and current tags. Mixed uses 2 GiB with 513
spills, resident 8 GiB with none, spilled the eviction hook with
1,024. Use Offer before and after reuse. Sparse uses the pilot
images. Count actual peer publications during preparation. Early
counts boots where the older flush both started and ended during
preparation. Gaps here are maxima including both margins, first
through preparation and then through publication.

| Save | Boots | Peers | Early | Flush end | Prep gap | Gap | Hold | Wait | Publisher | SYNC |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Sparse mixed | 2 | 1851 (1381–2321) | 2 | 16.31 | 17.89 | 17.89 | 17.08 | 17.64 | 7.21 | 377.45 (324.28–430.61) |
| Sparse mixed + reuse | 2 | 1929 (1920–1938) | 2 | 14.83 | 4.63 | 8.49 | 8.48 | 14.69 | 7.47 | 387.46 (385.92–388.99) |
| Sparse resident | 2 | 3044 (2919–3169) | 2 | 20.99 | 20.52 | 20.52 | 19.92 | 86.74 | 2.19 | 1132.78 (1102.84–1162.72) |
| Sparse resident + reuse | 2 | 2570.5 (2345–2796) | 2 | 35.68 | 15.55 | 15.55 | 6.5 | 18.77 | 1.73 | 1057.69 (1027.95–1087.42) |
| Sparse spilled | 2 | 2655 (2534–2776) | 2 | 101.73 | 7.92 | 11.94 | 11.92 | 51.48 | 11.06 | 477.23 (426.66–527.81) |
| Sparse spilled + reuse | 2 | 1221 (840–1602) | 2 | 72.17 | 3.98 | 11.82 | 11.81 | 13.67 | 11.54 | 233.67 (198.52–268.81) |
| Dense mixed | 2 | 2373.5 (1255–3492) | 2 | 32.34 | 33.37 | 33.37 | 16.77 | 74.83 | 3.08 | 1751.56 (1546.88–1956.24) |
| Dense mixed + reuse | 2 | 1385 (1220–1550) | 2 | 48.39 | 32.97 | 32.97 | 15.84 | 32.44 | 3.04 | 1467.27 (1443.82–1490.71) |
| Dense resident | 2 | 3828.5 (1412–6245) | 2 | 40.5 | 41 | 41 | 19.77 | 54.57 | 3.28 | 2691.61 (2278.6–3104.62) |
| Dense resident + reuse | 2 | 2558.5 (1614–3503) | 2 | 35.14 | 53.55 | 53.55 | 37.58 | 74.6 | 3.75 | 2519.72 (2333.66–2705.78) |
| Dense spilled | 2 | 1787 (1633–1941) | 2 | 50.12 | 52.74 | 52.74 | 36.88 | 52.54 | 2.59 | 1992.65 (1955.33–2029.97) |
| Dense spilled + reuse | 2 | 2262 (2075–2449) | 2 | 42.08 | 80.14 | 85.8 | 85.8 | 85.87 | 4.06 | 2414.06 (2376.16–2451.96) |

The first two spilled dense pairs took 421 ms longer on average with
reuse. Of that, 338 ms was in whole-extent reads. This fresh save
has no family or discard, so neither walk can hit. Repeat in the
opposite starting order. Compare within each series.

On repeat, median SYNC with reuse was 81 ms faster and median
read time 66 ms lower. The direction changed between series.

| Spilled dense | Boots | Read | Hash | Time away | Peers | Early | Flush end | Gap | Hold | Wait | Publisher | SYNC |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| First | 2 | 690.84 (668.44–713.23) | 961.47 | 325.98 | 1787 (1633–1941) | 2 | 50.12 | 52.74 | 36.88 | 52.54 | 2.59 | 1992.65 (1955.33–2029.97) |
| First + reuse | 2 | 1028.8 (944.69–1112.9) | 973.74 | 392.34 | 2262 (2075–2449) | 2 | 42.08 | 85.8 | 85.8 | 85.87 | 4.06 | 2414.06 (2376.16–2451.96) |
| Repeat | 4 | 561.15 (316.85–701.55) | 728.88 | 36.97 | 176 (156–479) | 4 | 37.69 | 42.47 | 30.39 | 38.82 | 2.01 | 1346.09 (1107.54–1475.62) |
| Repeat + reuse | 4 | 494.84 (456.57–535.32) | 723.64 | 29.99 | 167 (143–209) | 4 | 36.64 | 46.59 | 35.24 | 43.11 | 3 | 1264.88 (1219.32–1302.4) |

On main without Offer the two mixed sparse baselines had 0 and 5
peer publications and the two reuse runs 55 and 15. Only one older
flush per build finished early. Parent reuse alone gives no progress
guarantee.

## Continuous writers and Display

Each boot saves 32 times across two or four writers, 64 dense blocks
per save, SYNC on the last round per cell. Measure from the first
admission to the last return. Overlap counts saves with a peer
publication in preparation. Display adds the 1280 × 800 memory
compositor at 60 Hz to the two writers. All 300 frames must be shown.
Lateness measures frame event reads relative to vblank. The first
series uses the pilot. The repeat uses the final check.

| Writers | Boots | Saves/s | Hold | Wait | Overlap | Slowest | Mean late µs | Max late µs |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| two | 2 | 7.38 (6.59–8.16) | 136.73 | 138.64 | 14 (12–16) | 347.06 | — | — |
| two + reuse | 2 | 8.9 (7.87–9.93) | 53.16 | 44.1 | 13 (11–15) | 314.99 | — | — |
| four | 2 | 9.46 (8.84–10.08) | 34.77 | 76.7 | 23 (23–23) | 585.73 | — | — |
| four + reuse | 2 | 8.63 (8.13–9.13) | 39.17 | 114.55 | 21.5 (20–23) | 585.04 | — | — |
| display | 2 | 10.13 (9.95–10.32) | 13.37 | 87.44 | 10.5 (10–11) | 255.5 | 2365.5 (2351–2380) | 11675 |
| display + reuse | 2 | 8.9 (8.46–9.34) | 16.29 | 78.45 | 8 (6–10) | 308.18 | 2706.5 (2693–2720) | 19252 |
| four repeat | 3 | 11.8 (11.42–11.89) | 8.76 | 30.65 | 24 (24–24) | 425.37 | — | — |
| four repeat + reuse | 3 | 11.56 (11.49–11.76) | 10.56 | 27.74 | 24 (24–24) | 438.76 | — | — |
| display repeat | 3 | 14.49 (12.77–14.9) | 7.12 | 94.2 | 9 (1–9) | 177.52 | 1208 (1153–1402) | 7459 |
| display repeat + reuse | 3 | 14.28 (13.52–15) | 7.43 | 133.83 | 10 (5–14) | 183.3 | 1287 (1069–1317) | 6860 |

The repeat reduced the apparent four-writer throughput difference
from 9% to 2%. Median Display lateness was still higher by 79 µs.
The worst acquisition delay in the repeat was 134 ms with reuse.
Neither workload has a discard or a fork. These short shared-host
runs cannot resolve small effects.

## Ordinary lock users and storage

Uninstrumented main and main with reuse. Each cell times one million
synchronous NOPs and one million batched NOPs, 1,000 per doorbell.
For a pair use the mean of both cells per boot.

| Hello | Boots | Sync ns | Batch ns |
|---|---:|---:|---:|
| hello before | 6 | 1292 (1269–1391) | 7 (6–7) |
| hello after | 6 | 1317.5 (1304–1352) | 7 (7–7) |
| pair before | 6 | 1486 (1461.5–1580.5) | 8 (8–17) |
| pair after | 6 | 1510.5 (1455.5–1600) | 8.25 (8–17) |

The paired median change in synchronous cost was +1.67% for one
cell and −0.90% for two. Neither caller executes the new scan.

`llvm-nm -S --radix=d` gives 5,320 bytes for the plan and 664 for
the publisher. Three 56-byte pointers add 168 bytes per plan and
a local walk takes the same amount for its keys. The decoded nodes
already exist. There is no new per-edit or per-Space state.
