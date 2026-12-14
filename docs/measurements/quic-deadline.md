# 2026-12-13, QUIC dispatcher deadlines, verified goodput and idle CPU

[Usual M5 Max Garden VM](README.md#november-2026-mac-setups), macOS 27.2,
16 KiB host pages, Linux 7.3.3 with 4 KiB pages, 2 GiB, four vCPUs, EL0
without nesting, VZ NAT. Same Mac for all guests, peer and relay.
Other builds shared the host. These small samples and overlapping ranges
cannot establish a throughput improvement. No budget changed.

## What changed

The control is merged #248, 27722c44, including the same pacer, PMULL and
2 KiB write interface. The first candidate (b6afe0b0) replaces the device
timer with the existing G wait. The final candidate (055aa75f) also skips the
DNS clock read with an empty queue. Neither changes the stream or Channel
windows. Measurements use the same caller and relay across each pair.
The batch handoff prototypes are excluded.

```mermaid
flowchart LR
    R[Retry, transport and stream deadlines] --> D[Pending DNS work]
    D --> S[Select until earliest deadline]
    S -->|One input| I[Handle packet, route or request]
    I --> R
    S -->|Due| R
    S -->|Nothing due or ready| W[Cell WAIT]
    W -->|Input or deadline| S
```

The old path submitted each changed deadline to Bedrock and got an expiry
through the UDP queue. The new path removes one descriptor, one epoll
registration and the expiry traffic. G checks the time to park a finite
select. Timer removal alone can therefore increase cell exits.

## Matched trials

Run `gmake` and image hello on each revision. Alternate the images with
their matching provider binaries. Each block uses a fresh boot for
`gmake quic-echo QUIC_CASE=upload`, another for `QUIC_CASE=mixed` and
a fresh pair for the [sustained AP fixture](https://github.com/playbit/garden/blob/d2baf4ea0594994fd6e425fd8d6c54eddddf3871/docs/measurements/ap-sustained.md) from #249
with the Go relay at 5ece0831. Use one trial from the harness per pair
and reuse only released fixture NICs. Use new stores and accounts.
The same near-side Python UDP forwarder stays in both arms. For rotation
the lab driver selects the saved initramfs and provider for each block,
builds the same C caller against a fresh peer fixture and selects one
AP trial at a time. The final provider matched the normal build byte for
byte.

Count 32 MiB checked by the native peer once, after 256 KiB warmup,
through its receipt and FIN. Mixed adds 512 single-byte round trips
before the transfer and 512 interleaved at 64 KiB intervals. AP counts
8,192 × 4,000 bytes through the far Channel and final confirmation,
31.25 MiB. The sequential AP latency series precedes that transfer.
Setup is excluded. Both endpoints use local elapsed time, with no
subtraction across clocks. All rates below use uninstrumented images.

The first three pairs ran control, candidate, candidate, control,
control, candidate. Median [minimum–maximum] across three trials per arm.

| Quantity | #248 | G wait alone |
|---|---:|---:|
| Upload MiB/s | 22.66 [21.31–24.54] | 25.24 [15.54–26.04] |
| Provider exits, upload | 190698 [190101–192103] | 224605 [221344–225420] |
| Mixed MiB/s | 20.27 [12.62–22.60] | 21.46 [15.73–26.69] |
| Loaded p99 µs | 442 [348–1968] | 379 [329–993] |
| AP MiB/s | 3.56 [3.38–4.45] | 4.28 [3.56–4.71] |
| Hello synchronous ns | 1204 [1140–1300] | 1141 [1113–1414] |
| Hello batched ns | 6 [5–7] | 5 [5–7] |

The second three pairs ran the final candidate first, reversing the
order of each pair above. A fresh control in the same series matters.
Each latency entry is the median [range] of per-trial percentiles in µs.

| Quantity | #248 | G wait, skip empty DNS queue |
|---|---:|---:|
| Upload MiB/s | 20.01 [12.22–25.56] | 19.57 [18.80–21.24] |
| Provider exits, upload | 190629 [187564–191144] | 195831 [194883–196740] |
| Upload drain µs | 306 [249–379] | 368 [354–461] |
| Mixed MiB/s | 18.75 [14.46–23.61] | 18.69 [16.56–19.08] |
| Idle probe p50 | 276 [207–282] | 258 [249–268] |
| Idle probe p95 | 419 [293–444] | 415 [391–477] |
| Idle probe p99 | 505 [361–674] | 522 [454–617] |
| Loaded probe p50 | 293 [215–354] | 290 [288–312] |
| Loaded probe p95 | 423 [290–647] | 433 [429–659] |
| Loaded probe p99 | 517 [375–1605] | 575 [517–1230] |
| AP MiB/s | 4.01 [3.49–4.93] | 3.60 [3.26–4.05] |
| AP p50 | 1198 [1048–1562] | 1240 [1214–1493] |
| AP p95 | 1505 [1386–2427] | 1915 [1535–4422] |
| AP p99 | 1709 [1660–2706] | 3362 [1671–6621] |
| Hello synchronous ns | 1279 [1216–1356] | 1267 [1249–1285] |
| Hello batched ns | 7 [6–8] | 7 [6–7] |

All 36 transfers across these two series completed without a retry of
setup or a missed deadline in the harness. The second series still had 2.7% more
provider exits per upload than its control. A cell exit counts crossings
into Bedrock, including clock reads. It cannot tell whether a thread
slept. The higher AP p99 in particular warrants more paired boots on
a quiet machine. Keep the simpler ownership model for its smaller
trusted interface. There is no evidence here for weakening pacing or the
four-credit delivery limit.

## Idle cost

A diagnostic caller held just the service grant and waited five seconds
using its own cell WAIT before releasing it. No connections. Match the
provider PID at exit with Linux wait4 resource usage. The diagnostic image
adds that reporting at teardown only. Values cover the provider's entire
lifetime, including startup, route discovery and closing. This excludes
Bedrock and VM CPU.

| Five-second idle trial | #248 | Final provider |
|---|---:|---:|
| Provider user + system µs | 260 [257–521] | 290 [256–294] |
| Provider cell exits | 23 in all three | 20 in all three |
| Whole task peak RSS KiB | 12980 [12980–13012] | 12852 [12852–12980] |

Order was final, control, control, final, final, control. Six clean boots.
Both medians are under 0.006% of one core, including startup and shutdown.
The first version before skipping empty DNS had 23 exits in all three
boots too. The [G scheduler](../../lang/crt.c#L1051-L1068) omits the NEVER deadline
from the parked coroutine. No polling interval or periodic wake is needed.

## Follow-up under varying load

I repeated three pairs of the same final wait and #248. The two arms
were adjacent within a longer series, in control-first, candidate-first,
control-first order. Two experimental batch providers also ran between
pairs. None of their results enters either column. All six ordinary
trials per workload completed. The new series alone measured median
upload at 17.88 vs 13.18 MiB/s, AP at 4.14 vs 3.06 MiB/s and loaded
probe p99 at 1091 vs 1986 µs, control first.

Pooling both final comparisons, each row is a median [range] of six
observations per arm. The first G wait without the DNS guard is excluded.

| Quantity | #248 | Final provider |
|---|---:|---:|
| Upload MiB/s | 18.95 [12.22–28.09] | 17.76 [8.47–21.24] |
| Provider exits, upload | 190706 [187564–192750] | 195245 [192857–196740] |
| Mixed MiB/s | 17.30 [13.03–23.61] | 15.06 [10.37–19.08] |
| Loaded probe p99 µs | 954 [375–2051] | 1435 [517–3656] |
| AP MiB/s | 4.07 [3.32–4.93] | 3.43 [2.43–4.05] |

The final provider used more exits on every upload. Throughput and
latency ranges overlap, but the medians went the wrong way. Treat that as
a regression risk when weighing the smaller Bedrock interface. A useful
next check is to count clock reads, actual parks and ready-input returns
in the G scheduler on a quiet host. Preserve the absolute wake deadline
and the pre-input pumps in any such experiment.

## Lower-load check

After the host's one-minute load average fell, I ran three additional
pairs with no experimental providers, control first, then reversed, then
control first. At the start of each block the load average was between
11.8 and 23.1 on the 18-core Mac. All transfers completed.

| Median [range] | #248 | Final provider |
|---|---:|---:|
| Upload MiB/s | 22.88 [16.37–36.37] | 16.81 [11.81–34.72] |
| Mixed MiB/s | 21.35 [19.99–32.54] | 18.19 [15.89–30.82] |
| Loaded probe p99 µs | 354 [246–484] | 610 [268–1388] |
| AP MiB/s | 5.32 [4.49–5.48] | 3.71 [3.50–5.09] |

The direction of the differences persisted. Across all nine final pairs
the corresponding medians were 20.01 vs 16.81 MiB/s upload, 18.75 vs
16.56 mixed, 517 vs 1230 µs loaded p99 and 4.49 vs 3.60 MiB/s through
the AP. Those are medians of individual trials across different host
loads. None of the prototype handoffs is included.

Separately, three pairs with the same wait4 reporting as the idle check
measured active provider user plus system CPU per verified MiB. Charge the
entire process lifetime, including setup and warmup, to 32 MiB. Order as
above. Control 9.78 ms/MiB [9.52–10.18], final 9.40 [8.82–9.96].
Median peak RSS was 12980 KiB in both. These figures omit the other tasks
and time waiting for work. The full path still falls short of 100 MiB/s.
