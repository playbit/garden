# 2026-12-18, Mac Quartz input, delivery latency

M5 Max, macOS 27.2, 16 KiB Mac pages, built-in trackpad and 120 Hz display.
Garden Linux 7.3.3, 4 KiB pages, four vCPUs, 2 GiB, EL0 without nesting,
disposable store. Each row describes one physical run. The clock starts at
the macOS event timestamp, excluding device sensing. A temporary runner
recorded handler entry. Bedrock buffered the time it put each record on
the compositor's completion queue. No instrumentation ships in the runner.

## Host dispatch without rendering

A blank window received input through a listen-only Quartz tap on its own
PID and timed AppKit's dispatch of the same events. AppKit coalescing was
off. The app had no Input Monitoring grant. Match by kind and timestamp
within one nanosecond for the floating-point conversion in AppKit.

| Input | Matched events | AppKit median / p95, ms | Quartz median / p95, ms | Median paired lead, ms |
|---|---:|---:|---:|---:|
| Move | 1,228 | 4.810 / 8.620 | 0.431 / 0.539 | 4.392 |
| Scroll | 2,099 | 3.762 / 7.830 | 0.297 / 1.910 | 3.463 |

The dispatch columns use each stream's full set. Quartz saw two more
moves and three more scrolls. Of 2,098 matched scroll intervals, 923 at
AppKit dispatch and 130 at the tap were shorter than 0.1 ms. None were
that close at source.

## Rendered Home

One 30-second run in a 1100 × 260 point window. The completion time for
a two-axis scroll is the later of the two axis deliveries. All 5,136
queue records, including the position at each button transition, matched
their source timestamps with one constant clock offset. The midpoint
estimate has up to about 0.19 ms uncertainty from a 383 µs round trip.

| Input | Samples | Quartz median / p95, ms | Compositor queue median / p95, ms |
|---|---:|---:|---:|
| Move or drag | 1,369 | 0.421 / 0.588 | 0.646 / 0.844 |
| Scroll | 2,115 | 0.330 / 0.506 | 0.571 / 0.865 |
| Button | 12 | 0.761 / 1.139 | 1.076 / 1.387 |

Home filled the short window. A separate 1392 × 600 point run allowed
dragging its title bar. From 3.5 to 15 seconds, 1,291 moves reached the
queue at 0.555 ms median and 0.705 ms p95, with a 257 µs clock handshake.
All samples within the countdown matched. The runner kept receiving
motion during shutdown, including 14 samples after the last guest record.

These runs predate the serial pipe writer and the change to deliver
button transitions in order with AppKit keys. The button row measures
the earlier tap dispatch. These times end before compositing and presentation. Bedrock can still
coalesce unread moves when a holder falls behind. Two earlier windows
timed out without focus and contributed no samples.
