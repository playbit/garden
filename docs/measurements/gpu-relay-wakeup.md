# 2026-12-11, GPU relay wakeups and grant refusal

The relay now retries a close or discarded reply before sleeping, and
the G runtime uses the same receive readiness test for ordinary and
fused waits. The machine was the Apple M5 Max (Mac17,7), macOS 27.2,
16 KiB host pages, Linux 7.3.3, 4 KiB guest pages, four vCPUs and 2 GiB
of RAM. Cells ran at EL0 without nesting. Each benchmark boot used an
incognito disk, the memory display and Dawn 7895 on Metal.

## GPU transfers

The same saved `tests.wgpubench` client ran with the C relay, the initial
G port, the G relay with the bulk-copy fix, and the final G relay. A fifth
configuration also rebuilt the client. In table order, the three rounds
ran 1/2/3/4/5, 5/4/3/2/1 and 1/4/3/2/5. Each cell in the table gives the
median and full range. All nine 16 MiB readbacks per configuration matched.

| Configuration | Write, MiB/s | Mapped readback, MiB/s | Back-to-back empty submit, µs | Empty submit spaced by 200 µs, µs |
|---|---:|---:|---:|---:|
| C | 2,851 (513–3,823) | 614 (119–3,156) | 87.6 (30.0–160.4) | 709.7 (597.1–976.0) |
| Initial G port | 1,214 (138–1,946) | 490 (72–1,471) | 147.0 (34.3–334.3) | 648.4 (453.9–1,258.7) |
| G with bulk-copy fix | 1,607 (130–3,622) | 618 (95–3,141) | 415.0 (31.8–1,617.8) | 1,021.2 (444.2–1,963.4) |
| Final G relay | 2,079 (64–3,094) | 742 (131–2,495) | 104.3 (68.0–134.3) | 738.1 (671.3–1,288.0) |
| Final G relay and rebuilt client | 2,979 (155–3,649) | 1,445 (210–4,187) | 514.8 (101.5–573.6) | 1,100.8 (867.8–1,140.3) |

Transfers include first use. Submit rows summarize three per-boot means
of 1,000 round trips each. All configurations showed wide variation on
the shared Mac. These runs do not resolve a performance difference due
to the wakeup changes. The [bulk-copy profile](gpu-relay-blit.md) times
the four queue operations separately and records the earlier paired series.

## tests/hello

One boot before the wakeup changes and one after ran a million synchronous
and a million batched NOPs each. The synchronous round trip was 1,615 ns
before and 1,190 ns after. A batched NOP took 9 ns before and 5 ns after.
