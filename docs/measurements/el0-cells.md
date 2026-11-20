# 2026-11-20, EL0 process cells, messaging, commits and unmaps

Garden ran on an Apple M5 Max (Mac17,7, 18 logical CPUs), macOS 27.2,
Virtualization.framework, Linux 7.3.3, 4 KiB Linux pages and four guest
CPUs. PR 248 at `005aafcb` ran nested KVM. The EL0 build ran the same app
under the production supervisor, with nesting disabled. The Mac was under
heavy load during integration. At 00:52 Pacific its one-minute load was
442, CPU idle was 0% over 0.5 s, thermal pressure was fair and 42 PMU die
sensors read 63.2–67.2 °C. Six pairs at 01:20 on the updated kernel had nominal
thermal pressure, one-minute load 6.14–6.88, die temperatures 42.8–47.5 °C
and 78.1–83.4% CPU idle in six valid samples. The median 1 GiB drop
was 56.49 ms on KVM and 5.57 ms on EL0. The median maximum neighbor
gaps were 19.92 ms and 0.85 µs respectively.

The table below repeats the six pairs at 01:30 with the final EL0 runtime
at `7a64247c`. Before the first pair the one-, five- and fifteen-minute
load averages were 7.74, 14.84 and 86.12. Before the run and after each
pair, thermal pressure was nominal, one-minute load was 7.68–10.21,
CPU idle was 63.6–83.6% over 0.5 s, and the 42 die sensors read
48.4–52.2 °C. These samples used the Mac’s PMU die sensors, Foundation
thermal state, Mach host CPU tick counts and getloadavg.

Six pairs of boots ran consecutively, alternating which backend went first.
Each timed boot had 10 GiB RAM and a new sparse 16 GiB disk. The table
gives the median across boots and the full range. Each boot averages 1,000
two-cell exchanges and 32 first writes, one to each 2 MiB block after a
synchronous commit. The drop times include an ordinary CAP_DROP doorbell.
The cell populated one word per 4 KiB page, read them back and kept the
backing alive through another capability. Its peer continuously sampled
the counter during the drop and during a matched interval without a drop.
Each neighbor number is the **largest** gap in one interval.

| Per boot | Nested KVM | EL0 task |
|---|---:|---:|
| Two-cell request/reply, µs | 60.48 (60.11–63.90) | 50.28 (48.46–52.32) |
| First write after commit, µs/block | 209.08 (190.67–210.77) | 82.71 (77.76–86.46) |
| 128 MiB drop, ms | 3.12 (2.98–3.31) | 0.73 (0.71–0.74) |
| 1 GiB drop, ms | 56.99 (56.39–59.54) | 5.61 (5.59–5.64) |
| Neighbor’s largest gap during 1 GiB drop, µs | 21,282 (19,013–21,888) | 1.00 (0.62–4.08) |
| Neighbor’s largest gap in matched control, µs | 61.33 (58.00–86.50) | 9.87 (2.42–11.96) |

All six EL0 and six KVM disks reopened in a fresh boot of the same backend.
Each checked a committed absolute heap pointer and every word of 64 MiB
of data. Each drop also verified the original contents through its retained
capability. The KVM and EL0 apps used their respective heap addresses.

Every KVM drop produced a 19–22 ms gap in the neighboring cell.
On EL0 every measured drop interval had a smaller maximum gap than
its control. The longest observed EL0 gap during a drop was 4.08 µs.
This experiment measures a running neighbor and a target stopped at its
doorbell. The earlier [live
revocation experiment](el0-strict.md) measured a target that kept loading.
Neither experiment establishes a bound on scheduling latency.

A [separate stack measurement](el0-data-stacks.md) records the cost of
the supervisor round trip for every newly touched 4 KiB data-stack page.

The million-operation hello test ran in three further alternating pairs.
The median synchronous round trip was 29.28 µs on KVM (28.94–29.55)
and 23.50 µs on EL0 (23.38–25.08). Batched operations took 31 ns
(31–32) and 27 ns (25–28) respectively. One further boot on the final EL0 head
measured 23.38 µs synchronous and 29 ns batched. Earlier under heavy load,
one pair completed at 58.73 µs and 33.48 µs synchronous, and another
EL0 boot exceeded its 120-second limit.

## Repeating the ordinary app benchmark

After a full build, run `./run.sh incognito=1 mem=10240 _build/tests/cellbench.bin`
for an isolated timed boot. To check a cold reopen as well, use the same
new disk and binary path for two boots. The first boot prints `bench_ok=1`
and the second prints `reopened_ok=1`.

```sh
work=$(mktemp -d)
mkfile -n 16g "$work/store.img"
for boot in 1 2; do
  _build/vzrun _build/linux/Image _build/initramfs.cpio \
    "console=hvc0 driver_async_probe=virtio-pci -- /tests/cellbench.bin" \
    10240 4 "disk=$work/store.img"
done
```
