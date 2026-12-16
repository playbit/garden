# 2026-12-15, explicit Mailbox demand, round trips and startup

[M5 Max Garden VM](README.md#november-2026-mac-setups), macOS 27.2,
16 KiB host pages, Linux 7.3.3 with 4 KiB pages, four vCPUs, 2 GiB,
EL0 processes without nesting. Disposable stores. The host was shared.
Each pair ran serially in both orders on alternate passes. I kept
the first pair and all outliers. Times are medians with ranges.
The last column compares medians.

A used d1d564e2 and C used the receive changes on bcbac493. Both
included the #321 entry fixes. For both link comparisons A also used
the merged #339 replay implementation. The subsequent integration
of volume admission and the native fixture updates came after timing.

## Fresh VMs

Eight pairs for Hello and ping-pong, four pairs for the remaining rows.
Hello times one million NOPs each way. C and G time 1,000 cross-cell
round trips. Local G times one million. The batched C phase combines
send and WAIT. A accepted automatically and C requested ten at a
time. Both requested one per round in the separate-doorbell phase.

| Quantity | A | C | Change |
| --- | ---: | ---: | ---: |
| Hello sync ns | 1,185.50 (1,136.00–1,245.00) | 1,174.00 (1,136.00–1,218.00) | -1.0% |
| Hello batch ns | 5.50 (5.00–7.00) | 5.50 (5.00–6.00) | +0.0% |
| C batched ns | 2,634.50 (2,421.00–2,810.00) | 2,583.50 (2,430.00–2,731.00) | -1.9% |
| C one credit ns | 21,531.50 (18,797.00–29,381.00) | 22,724.00 (20,234.00–26,825.00) | +5.5% |
| C ping exits | 5,038.50 (5,037.00–5,040.00) | 5,039.50 (5,036.00–5,040.00) | +0.0% |
| G cross ns | 2,863.00 (2,772.00–3,034.00) | 2,925.00 (2,650.00–3,163.00) | +2.2% |
| G local ns | 20.66 (19.40–23.22) | 20.17 (19.36–21.16) | -2.4% |
| quiet us/start | 317.63 (256.78–460.48) | 286.83 (250.13–378.77) | -9.7% |
| quiet parent exits | 205.00 (194.00–208.00) | 197.00 (186.00–204.00) | -3.9% |
| reader us/start | 338.56 (287.18–386.88) | 320.67 (247.63–398.58) | -5.3% |
| reader parent exits | 299.00 (290.00–307.00) | 265.00 (262.00–268.00) | -11.4% |
| mixed us/start | 336.06 (274.55–387.17) | 293.81 (274.60–362.48) | -12.6% |
| mixed parent exits | 697.00 (675.00–707.00) | 530.00 (518.00–562.00) | -24.0% |
| prefill us/start | 300.25 (288.05–362.81) | 339.93 (314.09–416.06) | +13.2% |
| prefill parent exits | 832.00 (829.00–841.00) | 834.00 (834.00–834.00) | +0.2% |
| grants host ms | 293.40 (269.10–306.20) | 290.70 (276.00–352.50) | -0.9% |
| grants G exits | 201.50 (201.00–202.00) | 179.00 (179.00–179.00) | -11.2% |
| prefilled link ms | 31.89 (31.11–33.27) | 33.98 (30.12–37.35) | +6.6% |
| Seed 17 trips/s | 1,156.25 (1,075.65–1,209.10) | 1,131.63 (937.33–1,220.29) | -2.1% |
| central to shown ms | 305.54 (267.54–733.09) | 292.17 (273.53–312.72) | -4.4% |
| worker to shown ms | 256.31 (255.44–283.30) | 276.19 (262.16–461.60) | +7.8% |
| in_program to shown ms | 259.88 (253.14–317.74) | 277.65 (263.01–292.68) | +6.8% |

Each G run made 1,000 hand-offs. The two cells took 1,024 and 1,014
exits on A, 1,022 and 1,014 on C. A fresh pair has no alias. Deferring
its identity query until the first exported reader clone saves the two
exits at creation. Imported readers still query. Each C run made
1,001 or 1,002 hand-offs. A separate pull does not need its own doorbell.

The startup rows use [entry-bench](../../tests/entry-bench.py) mode C,
one warmup followed by 32 sequential program starts and joins. The
prefill variant sends 0 through 15 on a depth-16 integer Channel,
drops the writer and passes the reader. The child verifies FIFO and
closure. It takes 23 exits on C and 8 on A. The first receive no
longer finds a whole batch on the CQ. Each blocking receive requests
one integer. Automatically pulling more could consume values intended
for a later holder. An idle reader costs seven child exits on both.

The grants rows use `tests.mail_grants.main` and its C peer, including
the reader inside a queued message. Elapsed time includes VM startup.
The later SEND-only reader regression starts an extra cell. Its
expanded fixture took 190 parent exits in a separate smoke run.
The link rows time `prefilled` and `roundtrips 17` inside `tests.link`.
C fills Channel 0 before spawning the near cell. Central requested eight
captured frames. The three modes reported the same first frame hash prefix
`890ebf77995f5b34`. The host timed launch to `scene_modes: shown`.

## Matched longer runs

Eight more alternating pairs ran 20,000 trips per phase. Both images
used the migrated C callers, including the same ten-message windows,
and the same G checks. The scratch fixtures read the tick counter on
each trip to capture the longest delay. This adds work on both sides.

| Phase | A ns/trip | C ns/trip | Change | Worst single trip A / C, ms |
| --- | ---: | ---: | ---: | ---: |
| C window, separate WAIT | 16,977 (16,242–18,608) | 17,062 (16,462–21,113) | +0.5% | 2.25 / 3.94 |
| C window, batched WAIT | 3,155.5 (3,059–3,395) | 3,168.5 (3,062–3,439) | +0.4% | 0.67 / 3.75 |
| C single, separate WAIT | 17,254.5 (16,304–21,510) | 16,737.5 (16,447–19,524) | −3.0% | 2.43 / 4.11 |
| G cross-cell | 3,336 (3,145–3,521) | 3,387.5 (3,262–3,705) | +1.5% | 0.88 / 1.23 |

The ranges overlap. The large slowdown seen in early short samples did
not recur consistently. These runs leave a small cost possible. The
worst delays were higher on C. G again saved two parent exits over the
whole run and kept one hand-off per trip.

## Two instances

Two local guests used the direct-link fixture with a TCP relay over
loopback. Each run timed 100 round trips, then verified numbered
4,000-byte payloads. Four pairs ran in A C C A C A A C order per
size. The short runs used eight-second idle samples. The repeat used
two seconds of idle sampling and eight times the data. RSS sums the
runner and its helper per guest at the end of the idle interval.

| Payload | A MiB/s | C MiB/s | Median RTT A / C, µs | Median RSS A / C, KiB |
| --- | ---: | ---: | ---: | ---: |
| 512 messages | 20.27 (7.37–25.67) | 16.09 (13.21–19.87) | 773 / 589.5 | 64,872 / 65,080 |
| 4,096 messages | 24.87 (23.97–27.49) | 26.57 (25.18–28.90) | 374 / 369.5 | 62,800 / 62,808 |

Both peers reported success and exited zero. In six guest logs init
ended the run before the last worker exited. The host also ran other
work, including a build during the short series. Throughput moved
in opposite directions in the two series. The data give no reliable
speedup or host RSS saving.

## Retained storage

The AArch64 compiler reports 794,712 and 152,064 bytes for the same
generated link State in the link test, down 642,648 bytes. This is
one value's layout. Stack copies, replay records, guest memory and
host process RSS are distinct. Source keeps one 4,000-byte deferred
packet where it kept 64,032 bytes. G needs no page for an unsolicited
Mailbox message. A full CQ can still require one saved event and an
explicit byte prefetch can reserve its full window.

Each capability slot remains 64 bytes and each receiver 48. Removing
five extra receiver records saves 240 bytes before rounding the table
span. The boot producer uses eleven 24-byte descriptors plus two
32-bit counters in Bedrock. A separate one-way Channel would reserve
two 168-byte objects, sixteen 336-byte message rows, sixteen 4,000-byte
payload slots and two bitmap bytes, before side tables or page rounding.
Reservation differs from residency. It would also add a reader to WORDS,
a producer close and a second drain. The chosen producer uses the
existing boot queue. Its pending Memory holds transfer in order as slots
open or release when the queue is discarded. Source boots have no
pending binaries.
