# 2026-12-13, G Channel placement, round trips and resource cost

Experimental baseline on `d575165b`. [Reproduction and fixtures](../../tools/channel-study/README.md) · [Design investigation](../../tools/channel-study/design.md). No change to the contract or production image.

Apple M1 Max, MacBookPro18,4, 10 logical CPUs, macOS 27.0, 16 KiB host pages. Virtualization.framework, Garden Linux 7.3.3, 4 KiB guest pages, four vCPUs, 2,048 MiB, EL0 process cells without nesting. Headless memory display, disposable store, no service roles. Built locally with the stock Makefile and warnings as errors, then copied only the runner, images, benchmark programs and test driver to an isolated directory on the quiet Mac. No M5 Max timings mixed in.

## Verified exchanges

Each number is the median of six boot means with the minimum and maximum in parentheses, in **nanoseconds per request and matching echo**. Runs used all six permutations of local, forced and cross in one sitting, 18 fresh boots. Two one-second idle samples before each boot were 86–97%. All completed. Each worker received 32 untimed iterations before timing. Local ran 200,000 small or 20,000 large record round trips per case. Each Bedrock path ran 4,000. Each record has a sequence number. The fixed arrays also check the last word. The worker echoes the full fixed record. Draining to close rejects extra replies.

| Operation | Two coroutines, local | Two coroutines, forced Bedrock | Two cells |
|---|---:|---:|---:|
| 8 B rendezvous | 42.9 (41.9–43.2) | 6,811 (6,717–6,900) | 3,715 (3,655–3,791) |
| 8 B depth 8, burst | 55.9 (55.3–55.9) | 3,471 (3,426–3,481) | 7,077 (6,824–7,253) |
| 8 B blocking select | 48.4 (48.2–48.9) | 3,513 (3,472–3,525) | 17,235 (16,926–17,443) |
| 4,000 B rendezvous | 440 (435–443) | 7,441 (7,399–7,535) | 4,325 (4,184–4,394) |
| 4,000 B depth 8, burst | 535 (529–537) | 4,241 (4,218–4,302) | 8,463 (8,433–8,491) |
| 4,096 B logical, two successive 2,048 B rendezvous echoes | 457 (455–474) | 14,075 (13,981–14,451) | 7,963 (7,774–8,053) |

Burst sends eight requests before reading eight replies, normalized by eight. It measures sustained completion with a consumer, not just the enqueue instruction. Select offers a send beside a receive that would indicate an early reply, then selects the actual reply. The worker uses ordinary receive and send. This uses the select implementation on the base commit. It does not time the in-progress syntax change, default polling or a saturated blocking select. No send refusal was recorded in these timed loops. [The wire](../../cell/sys.h#L333) allows exactly 4,000 payload bytes after a 96-byte header, so the last row is two non-atomic transactions. It does not claim a single 4 KiB send.

The timer reads the 24 MHz architectural counter immediately inside two marker NOPs. In a private image [the probe](../../tools/channel-study/probe.h) counts actual VM doorbell exits, excluding the end marker, and successful MSG_SEND operations by origin, payload bytes, refusals and creations under Bedrock's lock. The counter updates are in the measured path. There are no per-message prints or clock calls from the probe. The app and image are generated separately under `_build`.

- Both one-cell variants use the entry coroutine plus a spawned coroutine. The forced constructor calls the existing `g_promote` on an empty record, checks both handles and the flag, then returns. Each measured exchange in that VM had one live cell. The cross case transfers the two ends via `spawn cell` before warmup. No exchange interval created a Channel.
- For each 4,000-echo Bedrock sample, 8,000 successful SENDs carried 64,000 bytes for 8 B, 32,000,000 for 4,000 B, or 16,384,000 for the 2,000 split exchanges. In the two-cell path the child issued exactly 4,000. In the forced path the same cell issued all 8,000. The local runs used zero SENDs and zero doorbells.

| Per table unit | Forced bells | Two-cell bells | Forced Bedrock CPU ns | Two-cell Bedrock CPU ns |
|---|---:|---:|---:|---:|
| Small rendezvous | 4 | 2 | 4,395 | 2,512 |
| Small burst | 2 | 3 | 2,322 | 5,223 |
| Select | 2 | 3 | 2,343 | 9,868 |
| Maximum rendezvous | 4 | 2 | 4,654 | 2,798 |
| Maximum burst | 2 | 3 | 2,684 | 5,841 |
| Split 4 KiB | 8 | 4 | 8,934 | 5,279 |

Doorbell ratios are rounded. Two-cell select took 12,000–12,004 exits for 4,000 rounds. The two-cell plain loop can ride a send, the next receive credit and WAIT together on each side. The [runtime guard](../../lang/crtbedrock/send.c#L69) checks runnable work and the CQ among other conditions. Same-cell plain ping took twice the doorbells. The select case changes batching and scheduling, and reverses the relative order. These are workload-specific observations. The 159× small rendezvous and 17× maximum rendezvous penalties compare same-cell paths.

## Lifetime and charge

Six boot means, nanoseconds per pair, batched 16 at a time, with two warmup batches. Each boot creates and drops 80,000 local or 2,048 forced pairs per depth. Timing split by a counter read, no subtraction for timer overhead. These are warmed allocations. The forced path includes the initial local record, arena setup and empty promotion. A direct constructor could skip some of that work. The two-cell case also allocates at the creator, so the figures exclude spawning, cloning and transfer.

| Pair | Create | Drop both | Combined doorbells | Added share bytes while held |
|---|---:|---:|---:|---:|
| Local rendezvous | 7.70 (7.64–7.73) | 4.86 (4.84–4.87) | 0 | 0 |
| Forced rendezvous | 3,158 (3,152–3,175) | 3,219 (3,206–3,229) | 4 | 140,146 |
| Local int depth 8 | 62.7 (61.9–64.4) | 5.39 (5.37–5.41) | 0 | 0 |
| Forced int depth 8 | 3,203 (3,174–3,209) | 3,220 (3,206–3,246) | 4 | 140,146 |

Held deltas use separate one-pair samples of `share_held`. Churn returned to the same charge. The Bedrock pair costs two 69,632-byte page-rounded queues and 882 bytes of object charges by subtraction. This differs slightly from the rounded figures and older object size in the ABI comment. Creation uses CREATE and counted RECV, teardown two CAP_DROPs. No incremental share charge does not mean no storage. A target layout check gives a 128-byte G record in the preallocated table, plus 128 arena bytes for eight 8-byte integers including entry lengths. A depth-eight 4,000-byte local FIFO takes 32,064 bytes. The storage limit for all ordinary local buffers is 65,536 bytes per cell. Share accounting is distinct from residency and from Bedrock retaining freed pages for reuse.

## Guest CPU cross-check

A second quiet series isolated the 8-byte rendezvous in a smaller program to amortize startup and measure cell CPU. Six permutations again, 18 fresh boots, host idle 85–97% in the pre-boot samples. Each worker had 32 warmups, followed by 5,000,000 timed local echoes or 64,000 for each Bedrock variant. The units are nanoseconds per timed echo, medians of six means with ranges. The different code layout and run length make this a separate series.

| Placement | Wall | Bedrock CPU | Cell CPU | Approximate combined CPU |
|---|---:|---:|---:|---:|
| Local | 32.52 (32.45–32.67) | <0.01 | 32.56 (32.49–32.71) | 32.56 (32.49–32.72) |
| Same-cell Bedrock | 6,691 (6,690–6,741) | 4,335 (4,331–4,365) | 2,360 (2,353–2,379) | 6,694 (6,693–6,744) |
| Two cells | 3,580 (3,556–3,602) | 2,438 (2,416–2,455) | 1,150 (1,141–1,155) | 3,585 (3,561–3,607) |

The probe uses Linux `getrusage` user plus system time. Bedrock is the difference in RUSAGE_SELF at the two markers, including marker overhead. Cell CPU is the final cumulative RUSAGE_CHILDREN after reaping all cell processes in this isolated VM. That includes startup, warmup and teardown. Combined values are calculated per boot before taking medians. They can slightly exceed the wall interval. These are guest process costs, excluding host virtualization work. Doorbells were again 0, 4 and 2 per echo respectively. Neither the counter resolution nor the probe supports interpreting sub-nanosecond Bedrock cost in the local row.

## Controls

On the stock image, C `tests/hello` printed the greeting and exited zero before and after the experiment. The two single boots measured 1,480 and 1,478 ns synchronous and 9 ns batched both times. C `tests/channel` printed `channel: ok` and exited zero. These are sanity checks only. No production path or budget changed. The [fixed placement controls](../../tools/channel-study/design.md#what-the-prototype-demonstrated) also used stock Bedrock.
