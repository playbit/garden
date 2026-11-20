# 2026-11-20, batched NOPs on a cool Mac, boot-page and ring-header eviction masks

Three [earlier stock hello pairs](coroutine-stack-ring.md) gave 28 ns per
batched NOP with the masks in the boot page and 45 ns with the masks in
the ring header. The Mac's one-minute load ranged from 14 to 55. This
rerun freezes the two builds from that comparison. A second comparison
changes the stack reuse policy with the masks already in the ring.

The usual M5 Max (Mac17,7, 18 CPUs), macOS 27.2. Every boot used the same
Virtualization.framework runner, Linux 7.3.3 kernel, four vCPUs, 2 GiB, 4
KiB Linux pages, nesting disabled and a fresh store. To start, four
readings over at least 15 seconds had to show nominal thermal pressure,
hottest die sensor at most 50 °C, one-minute load at most 6, and at least
80% CPU idle. Runs sampled macOS load, idle time, thermal pressure and
die sensors before and after each boot, and about every 2 seconds during
longer boots. Each sample had to stay at or below 52 °C and load 6, with
nominal thermal pressure. The batched-window series required at least 75%
idle at every sample. Stock hello used the same 75% idle requirement over
the full boot, measured from Mach CPU tick deltas, and a separate cool
start for each half of the pair. This second protocol followed three
stock pairs rejected when a short sample fell below 75% during the
synchronous prelude. Those three attempts are excluded. A failed gate
during a run discarded the whole pair regardless of its timings. The
order alternated by accepted pair.

Stock `tests/hello` runs a million synchronous NOPs, then times a million
NOPs in 1,000 batches of 1,000. It reports integer ns/op. A second guest
runs the same batched loop in eleven consecutive windows with no
synchronous prelude. The first window warms up. The median of the
remaining ten gives one observation per boot. CNTVCT_EL0 and two
supervisor CLOCK calls independently time each window. Medians of the
per-pair differences keep the two boots in the same round together.

### Moving the masks

The original comparison used `6134da24` (boot page) and `522ccb54` (ring
header). Each stock test used its own production guest. The
batched-window comparison ran one identical diagnostic guest against the
two production supervisors.

| Workload | Pairs | Boot page, median (range) | Ring header, median (range) | Ring minus boot, median paired difference (range) |
|---|---:|---:|---:|---:|
| Stock hello, batched NOP | 4 | 28.5 ns (27–30) | 29 ns (28–29) | +0.5 ns (−1 to +1) |
| Stock hello, synchronous NOP | 4 | 24.27 µs (24.01–24.83) | 24.60 µs (23.82–24.84) | +0.14 µs (−0.20 to +0.39) |
| Batched-only windows | 8 | 30.27 ns (29.32–38.49) | 29.82 ns (29.34–33.27) | +0.009 ns (−8.83 to +2.63) |

In the accepted stock boots the hottest sensor was 45.4–49.5 °C, load was
3.30–5.76, and mean CPU idle across a boot was 80.1–87.2% (the lowest
individual sample was 69.5%). All four new-protocol pairs passed. Stock
hello made 1,001,037 supervisor events in every boot. In the
batched-window series the hottest sensor was 43.8–49.4 °C, load was
2.92–5.70, and individual samples were 77.9–91.9% idle. Five pairs missed
a gate. Every accepted boot took 11,108 events, and the two clocks agreed
within 0.075 ns per op in every window. Four paired differences were
positive and four were negative.

The earlier 17 ns per NOP increase did not recur. These timings and the
code comparison below give no evidence of a NOP penalty from publishing
stack eviction in the ring. The busy runs cannot distinguish the cause of
their variation.

### What moved in the original executables

Moving the two 64-bit masks placed them at offsets 24 and 32 in space
already reserved in the 64-byte ring header. The ring indices kept their
offsets and the first 64-byte slot still starts at byte 64. The single
benchmark cell never retires a coroutine or generates quota pressure.
Neither side writes an eviction mask during the timed loop.

Comparing the original flat hello binaries found twelve changed bytes,
all in stack trim or fault code. The NOP enqueue and flush code and both
timed loops were identical. In the two supervisor executables, the ring
service routine, completion delivery, cell thread, task run path and
global lock/unlock routines had the same bytes at the same addresses. A
NOP takes no path through stack reclamation.

### First-use quota fix with the masks already in the ring

The second comparison used `522ccb54` and `c9879df3`, with each guest
linked against its own cell runtime. The production supervisor binaries
were byte-for-byte identical. This comparison includes the changes in
the guest's hypercall and stack code.

| Workload | Pairs | Previous ring build, median (range) | Quota fix, median (range) | Fixed minus previous, median paired difference (range) |
|---|---:|---:|---:|---:|
| Stock hello, batched NOP | 2 | 28.5 ns (28–29) | 30 ns (29–31) | +1.5 ns (0 to +3) |
| Stock hello, synchronous NOP | 2 | 24.16 µs (24.02–24.30) | 24.47 µs (24.16–24.79) | +0.31 µs (−0.14 to +0.77) |
| Batched-only windows | 6 | 29.75 ns (28.80–30.48) | 29.37 ns (28.64–31.14) | −0.24 ns (−1.16 to +1.38) |

Both stock pairs passed. The hottest sensor was 42.5–48.6 °C, load was
2.26–4.04, and mean CPU idle across a boot was 82.6–86.7%. In the
batched-only series, the hottest sensor was 42.6–48.8 °C, load was
2.90–4.38, and every sample was at least 84.5% idle. Two pairs missed
a gate. Event counts matched the original series on every accepted
boot. The two stock pairs alone cannot resolve differences of a few
nanoseconds per NOP.
